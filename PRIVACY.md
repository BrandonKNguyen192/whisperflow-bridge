# Privacy Policy

Last updated January 1, 2027

Whisper Bridge is an open-source, peer-to-peer utility. The project does not operate a cloud service, user account system, analytics service, advertising network, or telemetry endpoint.

## Data handled

- Dictated or pasted text is sent directly from your phone or tablet (Android or iOS) to the computer address selected by the user.
- On iPhone and iPad, tapping **Clean Up** starts a fresh session with Apple's on-device model. The edit stays on your device for review. The original is held in memory for **Restore Original** until you edit, restore or successfully send the draft. **Send** and **Copy** deliver the visible text to the selected computer without running the model. Voice Cleanup does not record audio, save drafts to disk or use a cloud model.
- Connection profiles contain a computer name, host address, port, and authentication token. They are stored locally in the app's private storage (Android private storage; iOS Keychain for tokens).
- The desktop receiver stores its authentication token locally in the current user's protected configuration directory.
- The receiver keeps a short in-memory status preview for the local console. Dictation content is not written to logs unless the user explicitly starts the receiver with `--log-content`.

## Network transport

Whisper Bridge uses HTTP between devices. Use Tailscale for encrypted remote transport or a trusted private LAN. Do not expose the receiver to the public internet.

## Bluetooth

When you select a Bluetooth profile, the mobile app advertises a Bridge service nearby. The Mac receives encrypted text or key requests and forwards them to its local receiver. The pairing link and QR code contain a credential that grants typing access. Keep them private. A copied link can remain on the system clipboard.

The Mac and iOS apps keep local Bluetooth diagnostics such as connection events, device names, message sizes and status codes. You can clear the iOS diagnostics in Settings. The Mac log is stored under ~/Library/Logs/WhisperBridgeBluetooth.log.

## Third parties

Whisper Bridge does not send data to the project maintainer. The Android app may be used alongside Wispr Flow and Tailscale, which have their own privacy practices and policies.

## Deletion

Uninstalling the mobile app removes its private profile data. Desktop tokens can be removed by deleting the platform-specific Whisper Bridge configuration directory after stopping the receiver.

Questions can be opened in the repository's GitHub Discussions or Issues without including dictated text, tokens, or private network addresses.
