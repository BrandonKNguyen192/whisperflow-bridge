import Foundation

/// Turns a reassembled Bluetooth message into the existing receiver's HTTP
/// contract (`POST /send` on 127.0.0.1, same JSON and Bearer token as the
/// Wi-Fi apps) and maps the answer to a `BLEAck`. The helper keeps no secrets:
/// the token is read from the receiver's token file per message, and the
/// phone proves it knows the same token by sealing messages with it.
public struct ReceiverForwarder {
    public var port: Int
    public var timeout: TimeInterval

    public init(port: Int = 9877, timeout: TimeInterval = 10) {
        self.port = port
        self.timeout = timeout
    }

    public enum Decision: Equatable {
        case forward(URLRequest, isProbe: Bool)
        case refuse(String)
    }

    /// Opens a sealed message with the key from the receiver token, checks
    /// freshness and replay, refuses anything that isn't text, and builds the
    /// receiver request (authorised with the receiver's own token).
    public func decide(sealed: Data, token: String, replay: inout BLEReplayGuard, now: Date = Date()) -> Decision {
        guard !token.isEmpty else { return .refuse("Pair this phone with the receiver first") }
        let plain: Data
        do {
            plain = try BLESecurity.open(sealed, key: BLESecurity.key(token: token), direction: .message)
        } catch BLESecurity.Failure.wrongKey {
            return .refuse("Wrong pairing. On the Mac open Pair over Bluetooth… and scan the QR again")
        } catch {
            return .refuse("Unreadable message. Update Whisper Bridge on the phone and the Mac")
        }
        guard let message = try? JSONDecoder().decode(BLETextMessage.self, from: plain) else {
            return .refuse("Unreadable message")
        }
        switch replay.accept(nonce: BLESecurity.nonce(of: sealed) ?? Data(), sentAt: message.sentAt, now: now) {
        case .stale?: return .refuse("Message too old. Check the phone and Mac clocks")
        case .replayed?: return .refuse("Duplicate message ignored")
        default: break
        }
        if let reason = message.rejectionReason { return .refuse(reason) }
        return .forward(request(for: message, token: token), isProbe: message.kind == "probe")
    }

    public func request(for message: BLETextMessage, token: String) -> URLRequest {
        var url = URLComponents()
        url.scheme = "http"
        url.host = "127.0.0.1"
        url.port = port
        url.path = "/send"
        var request = URLRequest(url: url.url!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = message.kind == "probe"
            ? ["text": ""]   // same side-effect-free probe the iOS Test button uses over Wi-Fi
            : ["text": message.text, "mode": message.mode, "source": message.source == "android-bluetooth" ? "android-bluetooth" : "ios-bluetooth",
               "enter_after": message.enterAfter]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Acks are sealed too, so a nearby device can't fake "Sent".
    public static func seal(_ ack: BLEAck, token: String) -> Data? {
        guard !token.isEmpty, let json = try? JSONEncoder().encode(ack) else { return nil }
        return try? BLESecurity.seal(json, key: BLESecurity.key(token: token), direction: .ack)
    }

    /// Maps the receiver's answer to an ack. `isProbe` mirrors BridgeClient.probe:
    /// only the receiver’s expected empty-text rejection proves authentication.
    public static func ack(id: UInt16, isProbe: Bool, status: Int?, body: Data?, error: String?) -> BLEAck {
        guard let status else {
            return BLEAck(id: id, ok: false,
                          message: "Mac receiver not running (\(error ?? "no answer")). Start Whisper Bridge on the Mac")
        }
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if status == 401 { return BLEAck(id: id, ok: false, message: "Receiver rejected the token in ~/.config/whisperbridge/token. Restart Whisper Bridge on the Mac") }
        if isProbe {
            return status == 400 && json?["error"] as? String == "empty text" ? BLEAck(id: id, ok: true, message: "Connected")
                                : BLEAck(id: id, ok: false, message: "HTTP \(status)")
        }
        if (200...299).contains(status), json?["ok"] as? Bool == true {
            if let mode = json?["mode"] as? String, ["enter", "tab", "backspace"].contains(mode) {
                return BLEAck(id: id, ok: true, message: "Pressed \(mode.capitalized) over Bluetooth")
            }
            let chars = json?["chars"] as? Int ?? 0
            return BLEAck(id: id, ok: true, message: "Sent \(chars) chars over Bluetooth")
        }
        if let detail = json?["error"] as? String, !detail.isEmpty {
            return BLEAck(id: id, ok: false, message: "HTTP \(status): \(detail)")
        }
        return BLEAck(id: id, ok: false, message: (200...299).contains(status) ? "Receiver error" : "HTTP \(status)")
    }

}
