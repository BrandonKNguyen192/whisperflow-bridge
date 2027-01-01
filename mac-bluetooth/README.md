# Whisper Bridge for Mac

One menu bar app handles Wi-Fi, Tailscale, and Bluetooth LE. It uses the same receiver, profiles, and text actions as the Python server. A separate Bluetooth app is no longer required.

## Build from the repository root

On an Apple silicon Mac with macOS 14 or later, Xcode, and Python 3 available at /usr/bin/python3, run the following commands.

    ./mac-server/build.sh
    open "mac-bluetooth/build/Whisper Bridge.app"

The build is ad hoc by default. Set SIGN_IDENTITY to a stable Apple signing identity to retain macOS permissions across rebuilds. The app keeps the legacy Bluetooth bundle identifier. Quit any old Bluetooth helper before opening the new app. The previous Python login service can keep running. You can choose Open at login in the new menu.

The app checks the protected local receiver at 127.0.0.1 on port 9877. It reuses a matching receiver, or starts its bundled copy if the connection is refused. A port conflict or token mismatch is reported. Stop and Quit only stop a receiver launched by this app. An existing receiver must support the requested key modes. For paste and key events, grant Accessibility and Automation access to the receiver when macOS asks.

## Pair

1. In the menu bar, choose **Pair over Wi-Fi**, **Pair over Tailscale**, or **Pair over Bluetooth**. A network route requires a usable address. Connect Tailscale on both devices for remote use.
2. Tap **Scan QR** in Whisper Bridge on Android or iOS. A link can also be copied and pasted through Settings. Both the QR and link contain a private access token.
3. For Bluetooth, enable Bluetooth on the Mac and grant the phone Bluetooth or Nearby devices access. Keep the phone app open and select the Bluetooth destination. The phone must support LE peripheral mode.
4. Tap **Test** in Settings. Place the cursor in the intended app on the Mac before tapping **Send**.

Bluetooth supports text, clipboard, Enter, Tab and Backspace. The receiver protocol also supports append. Use Wi-Fi or Tailscale for the trackpad and air mouse. There is no automatic transport switch or retry after a missing delivery confirmation.

## Development

The Swift package uses the same BLEFraming and BLESecurity files as iOS. Android implements the same v2 protocol. The phone advertises and the Mac subscribes. The phone checks the Mac's sealed hello before sending. The Mac forwards authenticated messages to the receiver over loopback. The sealed message limit is 64 KiB including JSON and encryption overhead.

Run the Mac tests with the following command from the repository root.

    swift test --package-path mac-bluetooth

The tests include a loopback-only disposable receiver, an Android-generated message and the shared framing logic. Radio behavior requires a physical phone and Mac. The diagnostic log lives at ~/Library/Logs/WhisperBridgeBluetooth.log and contains connection events, sizes and status codes.
