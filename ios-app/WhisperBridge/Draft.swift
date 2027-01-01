import Combine
import Foundation
import WhisperBridgeCore

/// A window keeps its unsent text through navigation and folding, in memory only.
@MainActor
final class Draft: ObservableObject {
    enum Phase { case idle, cleaning, delivering }
    typealias Delivery = @MainActor (Profile, String, String, Bool) async -> BridgeClient.Result

    @Published var text: String {
        didSet {
            guard text != oldValue else { return }
            revision &+= 1
            // A new edit must never be overwritten by a late result or an old undo.
            original = nil
            cleanupNote = nil
        }
    }
    @Published var enterAfter = false
    @Published private(set) var phase = Phase.idle
    @Published private(set) var cleanupNote: String?
    @Published var result: BridgeClient.Result?
    var busy: Bool { phase != .idle }
    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canRestore: Bool { original != nil }

    private var revision = 0
    private var original: String?
    private let cleaner: VoiceCleanup
    private let deliver: Delivery

    init(text: String = "", cleaner: VoiceCleanup = .live, deliver: Delivery? = nil) {
        self.text = text
        self.cleaner = cleaner
        self.deliver = deliver ?? Self.deliverPayload
    }

    /// Local editing only. The user reviews the result before a separate Send or Copy.
    func cleanUp() async {
        guard !busy, hasText, !canRestore, !Task.isCancelled else { return }
        let source = text
        let startedAt = revision
        phase = .cleaning
        cleanupNote = nil
        result = nil
        defer { phase = .idle }

        guard let edit = try? await cleaner.prepare(source),
              !Task.isCancelled, startedAt == revision else { return }
        if let reason = edit.fallback {
            cleanupNote = "\(reason). Draft unchanged."
        } else if edit.text == source {
            cleanupNote = "No changes needed."
        } else {
            text = edit.text
            original = source
        }
    }

    func restoreOriginal() {
        guard !busy, let original else { return }
        text = original
        result = nil
    }

    func send(to profile: Profile, mode: String) async {
        let key = BridgeClient.keyNames[mode] != nil
        guard profile.isConfigured, !busy, !Task.isCancelled, key || hasText else { return }
        let startedAt = revision
        phase = .delivering
        result = nil
        defer { phase = .idle }
        let response = await deliver(profile, key ? "" : text, mode, mode == "type" && enterAfter)
        if response.ok, mode == "type", startedAt == revision { text = "" }
        result = .init(ok: response.ok, message: "\(profile.displayName) · \(response.message)")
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
