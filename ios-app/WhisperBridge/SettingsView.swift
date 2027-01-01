import SwiftUI
import WhisperBridgeCore

struct SettingsView: View {
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var host = ""
    @State private var port = "9877"
    @State private var token = ""
    @State private var transport = Transport.network
    @ObservedObject private var bluetooth = BluetoothBridge.shared
    @State private var result: BridgeClient.Result?
    @State private var testing = false
    @State private var scan = false
    @AppStorage("trackpad_speed") private var speed = 5
    @AppStorage("tap_to_click") private var tapToClick = false
    @AppStorage("natural_scroll") private var naturalScroll = false
    @AppStorage(VoiceCleanup.preferenceKey) private var voiceCleanup = true
    @Environment(\.dynamicTypeSize) private var type
    @State private var showSample = false
    @State private var sample: VoiceCleanup.Output?

    private var colors: AppPalette { .palette(for: theme.mode) }
    private var isBLE: Bool { transport == .bluetooth }
    private var address: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var secret: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !secret.isEmpty && (isBLE || (!address.isEmpty && (1...65535).contains(Int(port) ?? 0))) }

    var body: some View {
        NavigationStack {
            Form {
                sending
                Section("Pair a computer") {
                    Button("Scan QR", systemImage: "qrcode.viewfinder") { scan = true }
                    Button("Paste pairing link", systemImage: "doc.on.clipboard") {
                        guard let raw = UIPasteboard.general.string, let link = Pairing.parse(raw) else {
                            result = .init(ok: false, message: "Copy a pairing link from Whisper Bridge first.")
                            return
                        }
                        apply(link)
                    }
                }.listRowBackground(colors.card).disabled(testing)
                connection
                appearance
                Section("Trackpad") {
                    LabeledContent("Speed", value: String(speed))
                    Slider(value: Binding(get: { Double(speed) }, set: { speed = Int($0) }), in: 1...10, step: 1)
                        .accessibilityLabel("Trackpad speed")
                    Toggle("Tap to click", isOn: $tapToClick)
                    Toggle("Natural scrolling", isOn: $naturalScroll)
                }.listRowBackground(colors.card)
            }
            .scrollContentBackground(.hidden)
            .background(colors.background)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(testing) }
            }
            .sheet(isPresented: $scan) {
                ScanView { link in
                    scan = false
                    apply(link)
                }
            }
            .onAppear { sync() }
            .transaction { if reduceMotion { $0.animation = nil } }
        }
        .interactiveDismissDisabled(testing)
    }

    private var sendMode: some View {
        Picker("Send mode", selection: $voiceCleanup) {
            Text("Voice Cleanup").tag(true)
            Text("Verbatim").tag(false)
        }
        .accessibilityIdentifier("sendMode")
    }

    private var sending: some View {
        Section {
            if type.isAccessibilitySize {
                sendMode.pickerStyle(.inline)
            } else {
                sendMode.pickerStyle(.segmented)
            }
            if voiceCleanup, VoiceCleanup.unavailableReason == nil {
                DisclosureGroup("Try a sample", isExpanded: $showSample) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(VoiceCleanup.sample).foregroundStyle(colors.textSecondary)
                        if let sample {
                            Text(sample.fallback ?? sample.text)
                                .accessibilityIdentifier("cleanupSample")
                        } else {
                            ProgressView("Cleaning on this device…")
                        }
                    }
                    .font(.callout)
                    .task(id: showSample) {
                        guard showSample, sample == nil else { return }
                        sample = try? await VoiceCleanup.live.prepare(VoiceCleanup.sample)
                    }
                }
            }
        } header: {
            Text("On Send")
        } footer: {
            if !voiceCleanup {
                Text("Send delivers your draft exactly as written.")
            } else if let reason = VoiceCleanup.unavailableReason {
                Text("\(reason). Send uses Verbatim until cleanup is available.")
            } else {
                Text("\(VoiceCleanup.modelName) removes fillers and fixes punctuation on this device. If the edit can’t be verified, Send uses the original. Copy always stays verbatim.")
            }
        }
        .listRowBackground(colors.card)
    }

    private var connection: some View {
        Section {
            Picker("Connection", selection: $transport) {
                Text("Wi-Fi / Tailscale").tag(Transport.network)
                Text("Bluetooth").tag(Transport.bluetooth)
            }
            if isBLE {
                Text("Choose Pair over Bluetooth on your Mac. Keep this app open to send text and keys.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(bluetooth.status).font(.callout)
                DisclosureGroup("Bluetooth diagnostics") {
                    Text(bluetooth.diagnostics.suffix(30).joined(separator: "\n"))
                        .font(.caption.monospaced()).textSelection(.enabled)
                    Button("Copy log") { UIPasteboard.general.string = bluetooth.diagnostics.joined(separator: "\n") }
                    Button("Clear log", role: .destructive) { bluetooth.clearDiagnostics() }
                }
            } else {
                TextField("Host or local IP address", text: $host)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                LabeledContent("Port") {
                    TextField("9877", text: $port).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
            }
            SecureField("Receiver token", text: $token)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if let result {
                Label(result.message, systemImage: result.ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(result.ok ? colors.textPrimary : Color.red)
            }
            HStack {
                Button(testing ? "Testing…" : "Test") { test() }.frame(maxWidth: .infinity, minHeight: 44)
                Divider()
                Button("Save") { save() }.frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(!valid)
        } header: {
            Text(profiles.active?.displayName ?? "Manual connection")
        } footer: {
            if !valid { Text("Scan the receiver’s code to fill in the connection and token.") }
        }
        .listRowBackground(colors.card)
        .disabled(testing)
        .onChange(of: [host, port, token, transport.rawValue]) { if !testing { result = nil } }
    }

    private var appearance: some View {
        Section("Appearance") {
            Picker("Theme", selection: Binding(get: { theme.mode }, set: { theme.setMode($0) })) {
                ForEach(ThemeMode.allCases) { mode in Text(mode.label).tag(mode) }
            }
            ColorPicker("Custom accent", selection: Binding(
                get: { Color(hex: theme.accentHex) }, set: { theme.setAccent($0.hexString) }
            ), supportsOpacity: false)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
                ForEach(Accents.options, id: \.hex) { option in
                    Button { theme.setAccent(option.hex) } label: {
                        Circle().fill(Color(hex: option.hex)).frame(width: 32, height: 32)
                            .overlay {
                                if theme.accentHex == option.hex {
                                    Image(systemName: "checkmark").bold().foregroundStyle(.white).shadow(radius: 2)
                                }
                            }.frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(option.name)
                    .accessibilityAddTraits(theme.accentHex == option.hex ? .isSelected : [])
                }
            }
        }.listRowBackground(colors.card)
    }

    private func sync() {
        host = profiles.active?.host ?? ""
        port = String(profiles.active?.port ?? 9877)
        token = profiles.active?.token ?? ""
        transport = profiles.active?.transport ?? .network
    }

    private func apply(_ link: Pairing.Parsed) {
        profiles.applyPairing(link)
        sync()
        if isBLE { bluetooth.warmUp(token: secret) }
        else { bluetooth.stop() }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func save() {
        guard valid else { return }
        if let active = profiles.active, active.transport == transport {
            profiles.saveConnection(index: profiles.activeIndex, host: isBLE ? "" : address,
                                    port: Int(port) ?? 9877, token: secret, transport: transport)
        } else {
            apply(.init(host: isBLE ? "" : address, port: Int(port) ?? 9877, token: secret,
                        name: profiles.active?.displayName ?? "", transport: transport))
        }
        result = .init(ok: true, message: "Connection saved")
    }

    private func test() {
        guard valid, !testing else { return }
        testing = true
        result = nil
        Task {
            if isBLE { result = await bluetooth.probe(token: secret) }
            else { result = await BridgeClient.live.probe(host: address, port: Int(port) ?? 9877, token: secret) }
            testing = false
        }
    }
}
