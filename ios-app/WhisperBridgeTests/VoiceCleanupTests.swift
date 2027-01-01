import XCTest
@testable import WhisperBridge
import WhisperBridgeCore

final class VoiceCleanupTests: XCTestCase {
    func testPermittedEdits() {
        XCTAssertTrue(VoiceCleanup.accepts("Can you check Whisper Bridge on the M5 Air?",
                                           for: "um can you can you check Whisper Bridge on the M5 Air"))
        XCTAssertTrue(VoiceCleanup.accepts("Please call at 3:30. Keep $450.", for: "uh please call at 3:30 keep $450"))
        XCTAssertTrue(VoiceCleanup.accepts("Please send this.", for: "please please send this"))
        XCTAssertTrue(VoiceCleanup.accepts("Đừng gửi tin nhắn.", for: "đừng gửi tin nhắn"))
    }

    func testSpellingAndContractionCorrectionsCanBeReviewed() {
        XCTAssertTrue(VoiceCleanup.accepts("This is a test.", for: "thsi is a tset"))
        XCTAssertTrue(VoiceCleanup.accepts("This is a test.", for: "ths is ah tess"))
        XCTAssertTrue(VoiceCleanup.accepts("This is a test.", for: "um thiss is an tes"))
        XCTAssertTrue(VoiceCleanup.accepts("I don’t know.", for: "i dont know"))
        XCTAssertTrue(VoiceCleanup.accepts("Do not cancel the 4:15 call with Sam.",
                                          for: "uh don’t cancel the 4:15 call with Sam"))
        XCTAssertTrue(VoiceCleanup.accepts("Ask Maya if we can move the demo to 3:30 on Friday.",
                                          for: VoiceCleanup.sample))
    }

    func testSpellingToleranceDoesNotAllowSensitiveChanges() {
        XCTAssertFalse(VoiceCleanup.accepts("Ask May.", for: "ask Maya"))
        XCTAssertFalse(VoiceCleanup.accepts("Save to GitLab.", for: "save to GitLap"))
        XCTAssertFalse(VoiceCleanup.accepts("Do cancel.", for: "dont cancel"))
        XCTAssertFalse(VoiceCleanup.accepts("Can we go?", for: "can't we go"))
        XCTAssertFalse(VoiceCleanup.accepts("Leave now.", for: "leave not"))
        XCTAssertFalse(VoiceCleanup.accepts("Do not send $40.", for: "dont send $400"))
        XCTAssertFalse(VoiceCleanup.accepts("Move the demo to 3:31.", for: "move teh demo to 3:30"))
    }

    @MainActor
    func testCorrectedTyposAreReversibleWithoutDelivery() async {
        let original = "um thsi is a tset"
        let draft = Draft(text: original, cleaner: VoiceCleanup { _ in "This is a test." }) { _, _, _, _ in
            XCTFail("A correction must never send text")
            return .init(ok: false, message: "Unexpected")
        }
        await draft.cleanUp()
        XCTAssertEqual(draft.text, "This is a test.")
        XCTAssertNil(draft.cleanupNote)
        draft.restoreOriginal()
        XCTAssertEqual(draft.text, original)
    }

    func testRejectsChangedMeaningOrGeneratedReply() {
        let text = "don't send Maya $450 at 3:30"
        for edit in ["", "Send Maya $450 at 3:30.", "Don't send Mia $450 at 3:30.",
                     "Don't send Maya $45 at 3:30.", "Don't send Maya $450 at 3:03.",
                     "Don't send Maya $450 at 3:30.\nOK", "I'll do that now.", "Don't send $450 to Maya at 3:30."] {
            XCTAssertFalse(VoiceCleanup.accepts(edit, for: text), edit)
        }
        XCTAssertFalse(VoiceCleanup.accepts("Order 4.", for: "order 4 4"))
        XCTAssertFalse(VoiceCleanup.accepts("Set it to 5.", for: "set it to .5"))
        XCTAssertFalse(VoiceCleanup.accepts("Open env.", for: "open .env"))
    }

    func testFormattedAndOversizeDraftsBypassGeneration() async throws {
        let cleaner = VoiceCleanup { _ in XCTFail("Should not run the model"); return "" }
        for text in ["just\nwait", "reply to a@example.org", "https://example.org/v2", "123 456",
                     "use " + String(repeating: "x", count: 4096), "$ echo hello", "run `pwd`"] {
            let output = try await cleaner.prepare(text)
            XCTAssertEqual(output.text, text)
            XCTAssertNotNil(output.fallback)
        }
    }

    func testDeadlineKeepsExactOriginal() async throws {
        let cleaner = VoiceCleanup(generate: { _ in try await Task.sleep(for: .seconds(3)); return "Late" },
                                   timeout: .milliseconds(20))
        let output = try await cleaner.prepare(" um please wait ")
        XCTAssertEqual(output.text, " um please wait ")
        XCTAssertEqual(output.fallback, "Cleanup timed out")
    }

    @MainActor
    func testCleanUpOnlyEditsUntilSeparateSend() async throws {
        let server = try MockReceiver()
        defer { server.stop() }
        let profile = Profile(name: "Test", host: "127.0.0.1", port: server.port)
        let draft = Draft(cleaner: VoiceCleanup { _ in "Call Maya at 3:30." })
        draft.text = "um call Maya at 3:30"
        draft.enterAfter = true
        XCTAssertEqual(draft.text, "um call Maya at 3:30")
        XCTAssertFalse(draft.canRestore)
        await draft.cleanUp()
        XCTAssertEqual(draft.text, "Call Maya at 3:30.")
        XCTAssertTrue(draft.canRestore)
        XCTAssertNil(draft.result)
        XCTAssertEqual(server.requestCount, 0)

        await draft.send(to: profile, mode: "type")
        XCTAssertEqual(server.requestCount, 1)
        let raw = try XCTUnwrap(server.lastRequest.components(separatedBy: "\r\n\r\n").last)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(body["text"] as? String, "Call Maya at 3:30.")
        XCTAssertEqual(body["enter_after"] as? Bool, true)
        XCTAssertEqual(draft.text, "")
        XCTAssertFalse(draft.canRestore)
        XCTAssertEqual(draft.result?.ok, true)
        XCTAssertEqual(draft.phase, .idle)
    }

    @MainActor
    func testRestorePreservesWhitespaceAndCopyUsesVisibleVersion() async {
        let profile = Profile(name: "Test", host: "localhost")
        let source = "  um hello  "
        var delivered: [String] = []
        let draft = Draft(text: source, cleaner: VoiceCleanup { _ in "Hello." }) { _, text, _, _ in
            delivered.append(text)
            return .init(ok: true, message: "OK")
        }
        await draft.cleanUp()
        await draft.send(to: profile, mode: "clipboard")
        XCTAssertEqual(draft.text, "Hello.")
        XCTAssertTrue(draft.canRestore)
        draft.restoreOriginal()
        XCTAssertEqual(draft.text, source)
        XCTAssertFalse(draft.canRestore)
        XCTAssertEqual(delivered, ["Hello."])
        await draft.send(to: profile, mode: "type")
        XCTAssertEqual(delivered, ["Hello.", source])
    }

    @MainActor
    func testManualEditsAfterCleanupAreSentExactlyAsReviewed() async {
        let profile = Profile(name: "Test", host: "localhost")
        var delivered: [String] = []
        let draft = Draft(text: "um hello", cleaner: VoiceCleanup { _ in "Hello." }) { _, text, _, _ in
            delivered.append(text)
            return .init(ok: true, message: "OK")
        }
        await draft.cleanUp()
        draft.text = "Hello, world!"
        XCTAssertFalse(draft.canRestore)
        draft.restoreOriginal()
        await draft.send(to: profile, mode: "type")
        XCTAssertEqual(delivered, ["Hello, world!"])
    }

    @MainActor
    func testBluetoothFailureKeepsReviewedDraftAndUndo() async {
        let profile = Profile(name: "Test", token: "fixture", transport: .bluetooth)
        let draft = Draft(cleaner: VoiceCleanup { _ in "Open the notes." }) { route, text, mode, enter in
            XCTAssertEqual(route, profile)
            XCTAssertEqual(text, "Open the notes.")
            XCTAssertEqual(mode, "type")
            XCTAssertFalse(enter)
            return .init(ok: false, message: "No reply")
        }
        draft.text = "um open the notes"
        await draft.cleanUp()
        await draft.send(to: profile, mode: "type")
        XCTAssertEqual(draft.text, "Open the notes.")
        XCTAssertEqual(draft.result?.ok, false)
        XCTAssertFalse(draft.busy)
        draft.restoreOriginal()
        XCTAssertEqual(draft.text, "um open the notes")
    }

    @MainActor
    func testEditingSendClipboardAndKeysNeverStartCleanup() async {
        let profile = Profile(name: "Test", host: "localhost")
        let source = "  um keep this Text!  "
        var delivered: [String] = []
        let draft = Draft(cleaner: VoiceCleanup { _ in XCTFail("Unexpected generation"); return "" }) { _, text, mode, enter in
            XCTAssertEqual(text, ["clipboard", "type"].contains(mode) ? source : "")
            XCTAssertEqual(enter, mode == "type")
            delivered.append(mode)
            return .init(ok: true, message: "OK")
        }
        draft.text = "  "
        await draft.cleanUp()
        draft.text = source
        draft.enterAfter = true
        let actions = ["clipboard", "tab", "enter", "backspace", "type"]
        for action in actions {
            await draft.send(to: profile, mode: action)
            XCTAssertEqual(draft.text, action == "type" ? "" : source)
        }
        XCTAssertEqual(delivered, actions)
    }

    @MainActor
    func testUnsafeFailedAndUnchangedEditsKeepOriginalWithoutSending() async {
        let cases = [VoiceCleanup { _ in throw URLError(.cannotLoadFromNetwork) },
                     VoiceCleanup { _ in "Yes, I will do that." }, VoiceCleanup { _ in "  " },
                     VoiceCleanup { $0 }]
        for cleaner in cases {
            let draft = Draft(text: "um don't cancel", cleaner: cleaner) { _, _, _, _ in
                XCTFail("Cleanup must not deliver")
                return .init(ok: false, message: "Unexpected")
            }
            await draft.cleanUp()
            XCTAssertEqual(draft.text, "um don't cancel")
            XCTAssertFalse(draft.canRestore)
            XCTAssertNotNil(draft.cleanupNote)
            XCTAssertNil(draft.result)
            draft.text = "next message"
            XCTAssertNil(draft.cleanupNote)
        }
    }

    @MainActor
    func testNewTypingAndDoubleTapDuringCleanup() async {
        let profile = Profile(name: "Test", host: "localhost")
        let gate = GenerationGate()
        let draft = Draft(cleaner: VoiceCleanup { _ in await gate.wait(); return "Call Maya." }) { _, _, _, _ in
            XCTFail("Send must wait for a separate tap after review")
            return .init(ok: false, message: "Unexpected")
        }
        draft.text = "um call Maya"
        let job = Task { await draft.cleanUp() }
        await gate.started()
        XCTAssertEqual(draft.phase, .cleaning)
        XCTAssertEqual(draft.text, "um call Maya")
        await draft.cleanUp()
        await draft.send(to: profile, mode: "type")
        draft.text = "next message"
        await gate.release()
        await job.value
        XCTAssertEqual(draft.text, "next message")
        XCTAssertFalse(draft.canRestore)
        XCTAssertFalse(draft.busy)
    }

    @MainActor
    func testLateCleanupCannotReplaceRetypedIdenticalText() async {
        let gate = GenerationGate()
        let draft = Draft(text: "um hello", cleaner: VoiceCleanup { _ in await gate.wait(); return "Hello." })
        let job = Task { await draft.cleanUp() }
        await gate.started()
        draft.text = ""
        draft.text = "um hello"
        await gate.release()
        await job.value
        XCTAssertEqual(draft.text, "um hello")
        XCTAssertFalse(draft.canRestore)
    }

    @MainActor
    func testNewTypingAndDuplicateSendDuringDelivery() async {
        let gate = GenerationGate()
        let profile = Profile(name: "Test", host: "localhost")
        var deliveries = 0
        let draft = Draft(text: "first", cleaner: VoiceCleanup { _ in XCTFail("Busy"); return "" }) { _, text, _, _ in
            deliveries += 1
            XCTAssertEqual(text, "first")
            await gate.wait()
            return .init(ok: true, message: "OK")
        }
        let job = Task { await draft.send(to: profile, mode: "type") }
        await gate.started()
        XCTAssertEqual(draft.phase, .delivering)
        draft.text = "next message"
        await draft.cleanUp()
        await draft.send(to: profile, mode: "type")
        await gate.release()
        await job.value
        XCTAssertEqual(draft.text, "next message")
        XCTAssertEqual(deliveries, 1)
    }

    @MainActor
    func testCancellationNeverReplacesDraftOrSends() async {
        let gate = GenerationGate()
        let draft = Draft(cleaner: VoiceCleanup { _ in await gate.wait(); return "Hello." }) { _, _, _, _ in
            XCTFail("Cancelled cleanup reached delivery")
            return .init(ok: false, message: "Unexpected")
        }
        draft.text = "um hello"
        let job = Task { await draft.cleanUp() }
        await gate.started()
        job.cancel()
        await gate.release()
        await job.value
        XCTAssertFalse(draft.busy)
        XCTAssertFalse(draft.canRestore)
        XCTAssertEqual(draft.text, "um hello")
    }
}

private actor GenerationGate {
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { waiter = $0 } }
    func started() async { while waiter == nil { await Task.yield() } }
    func release() { waiter?.resume(); waiter = nil }
}
