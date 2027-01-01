# Whisper Bridge — iOS / iPadOS app

Native SwiftUI companion for the Whisper Bridge desktop receiver, targeting
iOS 26+ so it can use Liquid Glass materials. Speaks the exact same HTTP
contract as the Android app. For Bluetooth, use the [combined Mac app](../mac-bluetooth/README.md).

## Voice Cleanup

**Send** cleans up typed, pasted and dictated drafts by default. Use the switch beside **Draft** or choose **Settings → On Send → Verbatim** to send the exact text. Both controls share the same saved preference. **Copy**, keyboard shortcuts for individual keys and connection tests bypass cleanup.

Apple's on-device language model handles punctuation, capitalization, filler words and immediate repetitions. Settings shows the active model or why it is unavailable. **Try a sample** runs a fixed example locally without contacting the receiver. The system chooses the model variant, including AFM 3 Core Advanced on eligible devices.

If the model is unavailable, takes too long or returns an edit that fails the checks, Send uses the original once and labels the result **Verbatim**. Multiline text, links with a URL scheme, email addresses and drafts over 4,096 UTF-8 bytes also keep their original formatting. Use Verbatim for code, commands and text that needs exact punctuation.

## Requirements

- Xcode 26+ (built with Xcode 27)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build

```bash
cd ios-app
xcodegen generate
xcodebuild -scheme WhisperBridge -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' build
```

## Test

```bash
xcodebuild -scheme WhisperBridge -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' test
```

## Pair With A Receiver

1. Run the receiver on your computer (`mac-server/launch.py`) and open
   `http://localhost:9877`.
2. In the app: Settings → paste the pairing link from the console's "Copy
   link" button, or scan the QR with a physical device. Simulators have no
   camera, so paste is the simulator path.
3. Tap **Save**, then **Test** to verify host and token.

The receiver console's pairing link looks like:
`whisperbridge://pair?host=H&port=P&token=T&name=N`.

## Layout

| Path | Purpose |
|---|---|
| `WhisperBridgeCore/` | Shared framework: `BridgeClient` (HTTP), `Pairing` (QR/deep link parser), `ProfileStore` (Keychain tokens), `ThemeStore` |
| `WhisperBridge/` | SwiftUI app: split view, compose, trackpad, settings, QR scan |
| `WhisperBridgeTests/` | Unit tests for pairing parsing and Bluetooth interoperability and HTTP behavior over loopback |

The `.xcodeproj` and `Info.plist` are generated from `project.yml` and are
gitignored — edit `project.yml`, then rerun `xcodegen generate`.

## Status

- [x] Core protocol parity (send / control / health / probe, bearer auth)
- [x] Pairing parser parity + QR scan + paste-link fallback
- [x] Profiles with Keychain-backed tokens, sidebar and destination menu
- [x] Compose: Send, Copy, Tab, Backspace, Enter and optional Enter after sending
- [x] Trackpad: move, tap-click, hold-drag, scroll, right/double click
- [x] Air mouse: hold-to-activate CoreMotion gyro steering + sensitivity controls
- [x] Themes: Genie / Light / Earth / Dark OLED / System + accent picker
- [ ] Share extension (voice input from any app / Wispr Flow)
- [ ] In-app dictation (`SFSpeechRecognizer`)
- [ ] TestFlight / App Store signing
