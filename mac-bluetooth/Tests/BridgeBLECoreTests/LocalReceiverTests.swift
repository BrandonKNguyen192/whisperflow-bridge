import XCTest
import Darwin
@testable import BridgeBLECore

final class LocalReceiverTests: XCTestCase {
    private func unusedPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ENFILE) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &addr) { ptr in
            try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard Darwin.bind(fd, $0, size) == 0, getsockname(fd, $0, &size) == 0 else {
                    throw POSIXError(.EADDRINUSE)
                }
            }
        }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    func testStartsOnceReusesReceiverAndRejectsWrongCredentials() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("receiver.py")
        let file = dir.appendingPathComponent("token")
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.copyItem(at: repo.appendingPathComponent("common"),
                                         to: dir.appendingPathComponent("common"))
        try "fixture".write(to: file, atomically: true, encoding: .utf8)
        // Bind a disposable copy of the production handler to loopback only.
        try """
        import os, sys
        sys.path.insert(0, os.path.dirname(__file__))
        from common import bridge_server as server
        server.AUTH_TOKEN = "fixture"
        server.ALLOWED_HOSTS = {"127.0.0.1"}
        server.get_lan_ip = lambda: "10.0.0.1"
        server.get_tail_ip = lambda: None
        server.type_text = lambda *a, **kw: False
        server.BridgeServer(("127.0.0.1", int(sys.argv[-1])), server.BridgeHandler).serve_forever()
        """.write(to: script, atomically: true, encoding: .utf8)
        let port = try unusedPort()
        let first = LocalReceiver(port: port, script: script, tokenPath: file.path)
        let second = LocalReceiver(port: port, script: script, tokenPath: file.path)
        defer { first.stop(); second.stop() }

        func verify(_ receiver: LocalReceiver, ready: Bool) {
            let done = expectation(description: "receiver reply")
            receiver.check { state in
                switch state {
                case .starting: return
                case .ready(let status):
                    XCTAssertTrue(ready)
                    XCTAssertEqual(status.lan_ip, "10.0.0.1")
                case .unavailable(let reason):
                    XCTAssertFalse(ready, reason)
                }
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
        }
        verify(first, ready: true)
        XCTAssertTrue(first.ownsReceiver)
        verify(second, ready: true)
        XCTAssertFalse(second.ownsReceiver)
        try "incorrect".write(to: file, atomically: true, encoding: .utf8)
        verify(second, ready: false)
        second.stop()
        XCTAssertTrue(first.ownsReceiver)
        try "fixture".write(to: file, atomically: true, encoding: .utf8)
        verify(first, ready: true)
    }
}
