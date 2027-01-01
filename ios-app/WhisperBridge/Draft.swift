import Combine
import Foundation
import WhisperBridgeCore

/// A window keeps its unsent text through navigation and folding, in memory only.
@MainActor
final class Draft: ObservableObject {
    enum Phase { case idle, cleaning, delivering }
    typealias Delivery = @MainActor (Profile, String, String, Bool) async -> BridgeClient.Result

    @Published var text = ""
    @Published var enterAfter = false
    @Published private(set) var phase = Phase.idle
    @Published var result: BridgeClient.Result?
    var sending: Bool { phase != .idle }

    private let cleaner: VoiceCleanup
    private let deliver: Delivery

    init(cleaner: VoiceCleanup = .live, deliver: Delivery? = nil) {
        self.cleaner = cleaner
        self.deliver = deliver ?? Self.deliverPayload
    }

    func send(to profile: Profile, mode: String, voiceCleanup: Bool) async {
        let key = BridgeClient.keyNames[mode] != nil
        let original = key ? "" : text
        guard profile.isConfigured, !sending, !Task.isCancelled,
              key || !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let enter = mode == "type" && enterAfter
        let clean = mode == "type" && voiceCleanup
        phase = clean ? .cleaning : .delivering
        result = nil
        defer { phase = .idle }

        var payload = original
        var detail = ""
        if clean {
            do {
                let output = try await cleaner.prepare(original)
                payload = output.text
                detail = output.fallback.map { " · Verbatim · \($0)" } ?? " · Voice Cleanup"
            } catch {
                // Cancellation before delivery must never trigger a fallback send.
                return
            }
        }
        guard !Task.isCancelled else { return }
        phase = .delivering
        let response = await deliver(profile, payload, mode, enter)
        // The model may have edited the payload. Compare to the original draft.
        if response.ok, mode == "type", text == original { text = "" }
        result = .init(ok: response.ok, message: "\(profile.displayName) · \(response.message)\(response.ok ? detail : "")")
    }

    private static func deliverPayload(_ profile: Profile, _ text: String, _ mode: String, _ enter: Bool) async -> BridgeClient.Result {
        if profile.transport == .bluetooth {
            return await BluetoothBridge.shared.send(
                text: text, mode: mode, enterAfter: enter, token: profile.token)
        }
        return await BridgeClient.live.sendText(
            host: profile.host, port: profile.port, text: text, mode: mode,
            token: profile.token, enterAfter: enter)
    }
}
