import Foundation

/// Only the fields needed to pair. Never retain activity (which can contain drafts).
public struct ReceiverStatus: Decodable, Equatable {
    public let lan_ip: String?
    public let tail_ip: String?
    private let ok: Bool
    private let token_set: Bool
    private let port: Int
    private let target_name: String

    public static func read(_ data: Data, port: Int) -> Self? {
        guard let state = try? JSONDecoder().decode(Self.self, from: data),
              state.ok, state.token_set, state.port == port, state.target_name == "Mac" else { return nil }
        return state
    }
}

/// Use the existing receiver if installed. Start our own only on connection
/// refusal, never after an auth error, timeout or unexpected HTTP response.
public final class LocalReceiver {
    public enum State {
        case ready(ReceiverStatus), starting, unavailable(String)
    }

    private final class LoopbackOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: LoopbackOnly(), delegateQueue: nil)
    }()
    private let port: Int
    private let script: URL?
    private let tokenPath: String
    private var child: Process?
    public var ownsReceiver: Bool { child?.isRunning == true }
    private var checking = false
    private var stopped = false

    public init(port: Int, script: URL?, tokenPath: String = PairingLink.tokenPath) {
        self.tokenPath = tokenPath
        self.port = port
        self.script = script
    }

    public func check(_ result: @escaping (State) -> Void) {
        guard !checking, !stopped else { return }
        checking = true
        let url = URL(string: "http://127.0.0.1:\(port)/status")!
        // Verify the local service expects the bridge's authentication contract
        // before presenting our credential. Do not follow redirects.
        Self.session.dataTask(with: URLRequest(url: url, timeoutInterval: 4)) { data, response, error in
            DispatchQueue.main.async {
                guard !self.stopped else { return }
                if (error as? URLError)?.code == .cannotConnectToHost {
                    self.checking = false
                    self.start(result)
                    return
                }
                let token = PairingLink.readToken(path: self.tokenPath)
                guard !token.isEmpty, (response as? HTTPURLResponse)?.statusCode == 401,
                      let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      json["error"] as? String == "unauthorized" else {
                    self.checking = false
                    result(.unavailable("Check receiver and port \(self.port)"))
                    return
                }
                var req = URLRequest(url: url, timeoutInterval: 5)
                req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                Self.session.dataTask(with: req) { data, response, _ in
                    DispatchQueue.main.async {
                        self.checking = false
                        guard !self.stopped else { return }
                        guard (response as? HTTPURLResponse)?.statusCode == 200, let data,
                              let status = ReceiverStatus.read(data, port: self.port) else {
                            result(.unavailable("Check receiver token and port \(self.port)"))
                            return
                        }
                        result(.ready(status))
                    }
                }.resume()
            }
        }.resume()
    }

    private func start(_ result: @escaping (State) -> Void) {
        guard !stopped else { return }
        if child?.isRunning == true {
            result(.starting)
            return
        }
        guard let script, FileManager.default.fileExists(atPath: script.path) else {
            result(.unavailable("Start the receiver or use the packaged app"))
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", script.path, "--port", String(port)]
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            child = process
            result(.starting)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, !self.stopped else { return }
                if process.isRunning { self.check(result) }
                else { result(.unavailable("Check Python 3 and port \(self.port)")) }
            }
        } catch {
            result(.unavailable("Python 3 is required"))
        }
    }

    public func stop() {
        stopped = true
        if let child, child.isRunning { child.terminate() }
    }
}
