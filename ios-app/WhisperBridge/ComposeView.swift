import SwiftUI
import WhisperBridgeCore

struct ComposeView: View {
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var draft: Draft
    @Binding var showSettings: Bool
    @State private var scanning = false
    @State private var wide = false
    @AppStorage(VoiceCleanup.preferenceKey) private var voiceCleanup = true
    @FocusState private var editing: Bool
    @ObservedObject private var link = BluetoothBridge.shared

    private var colors: AppPalette { .palette(for: theme.mode) }
    private var accent: Color { Color(hex: theme.accentHex) }
    private var active: Profile? { profiles.active }
    private var paired: Bool { active?.isConfigured == true }
    private var network: Bool { paired && active?.transport == .network }
    private var twoColumns: Bool { wide && network && !type.isAccessibilitySize }

    var body: some View {
        ScrollView {
            panels
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 730 } action: { wide = $0 }
        .scrollDismissesKeyboard(.interactively)
        .background(AmbientBackground(palette: colors, accent: accent))
        .foregroundStyle(colors.textPrimary)
        .navigationTitle("Whisper Bridge")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if paired { Button("Scan QR", systemImage: "qrcode.viewfinder") { scanning = true }.disabled(draft.busy) }
                Button("Settings", systemImage: "gearshape") { showSettings = true }.disabled(draft.busy)
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editing = false }
            }
        }
        .sheet(isPresented: $scanning) {
            ScanView { link in
                scanning = false
                profiles.applyPairing(link)
            }
        }
        .onChange(of: active, initial: true) {
            draft.result = nil
            syncBluetooth()
        }
        .onChange(of: showSettings) { if !showSettings { syncBluetooth() } }
        .onChange(of: scenePhase) { if scenePhase == .active { syncBluetooth() } }
    }

    private var panels: some View {
        let layout = twoColumns ? AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            : AnyLayout(VStackLayout(spacing: 18))
        return layout {
            VStack(alignment: .leading, spacing: 16) {
                if !paired { setup }
                composer
                if let result = draft.result {
                    Label(result.message, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(result.ok ? colors.textPrimary : Color.red)
                        .accessibilityIdentifier("deliveryResult")
                }
                if active?.transport == .bluetooth {
                    Label("Use Wi-Fi or Tailscale for the trackpad and air mouse.", systemImage: "cursorarrow")
                        .font(.footnote)
                        .foregroundStyle(colors.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if network {
                TrackpadView { message, error in draft.result = .init(ok: !error, message: message) }
                    .id(active?.id)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, twoColumns ? 24 : 16)
        .padding(.vertical, 12)
        .frame(maxWidth: twoColumns ? 1120 : 600)
        .frame(maxWidth: .infinity)
    }

    private func syncBluetooth() {
        if let active, active.transport == .bluetooth, paired { link.warmUp(token: active.token) }
        else { link.stop() }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Pair a computer", systemImage: "desktopcomputer")
                .font(.title2.bold())
            Text("Open Whisper Bridge on your computer and choose Wi-Fi, Tailscale or Bluetooth. Scan its code here.")
                .font(.body).foregroundStyle(colors.textSecondary)
            Button { scanning = true } label: {
                Label("Scan QR", systemImage: "qrcode.viewfinder")
                    .foregroundStyle(accent.readableInk)
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.glassProminent)
            .tint(accent)
            Button("Enter details or paste a link") { showSettings = true }
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(18)
        .bridgeSurface()
    }

    private func routeIcon(_ profile: Profile) -> String {
        if profile.transport == .bluetooth { return "antenna.radiowaves.left.and.right" }
        return Pairing.isTailscale(profile.host) ? "network" : "wifi"
    }

    private func destination(_ profile: Profile) -> some View {
        Menu {
            ForEach(profiles.profiles) { other in
                Button {
                    if let index = profiles.profiles.firstIndex(where: { $0.id == other.id }) {
                        profiles.setActive(index)
                    }
                } label: {
                    Label("\(other.displayName) · \(other.route)",
                          systemImage: profile.id == other.id ? "checkmark" : routeIcon(other))
                    if other.transport == .network { Text(other.host) }
                }
            }
            Divider()
            Button("Scan QR", systemImage: "qrcode.viewfinder") { scanning = true }
            Button("Connection settings", systemImage: "slider.horizontal.3") { showSettings = true }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: routeIcon(profile))
                    .font(.title3.weight(.medium))
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44)
                    .background(accent.opacity(0.15), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.displayName).font(.headline)
                    Text(profile.transport == .network ? "\(profile.route) · \(profile.host)" : "Bluetooth · \(link.status)")
                        .font(.subheadline).foregroundStyle(colors.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(draft.busy)
        .accessibilityHint("Choose a computer or change its connection")
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let active, paired {
                destination(active)
                Divider()
            }
            let header = type > .xLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 10))
            header {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Draft").font(.headline)
                    if !draft.text.isEmpty {
                        Text("\(draft.text.count) characters")
                            .font(.footnote.monospacedDigit()).foregroundStyle(colors.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if voiceCleanup || draft.canRestore {
                    CleanupButton(draft: draft)
                        .layoutPriority(1)
                }
            }
            TextField("Draft", text: $draft.text, prompt: Text("Type or dictate…").foregroundStyle(colors.textSecondary), axis: .vertical)
                .accessibilityLabel("Draft")
                .accessibilityIdentifier("draft")
                .lineLimit(4...10)
                .focused($editing)
                .textFieldStyle(.plain)
                .padding(14)
                .background(colors.input, in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(editing ? accent : colors.border, lineWidth: 1))
            if voiceCleanup, !draft.canRestore {
                if let note = draft.cleanupNote ?? VoiceCleanup.unavailableReason {
                    Text(note)
                        .font(.footnote).foregroundStyle(colors.textSecondary)
                }
            }
            if paired {
                Toggle("Press Enter after sending", isOn: $draft.enterAfter)
                    .font(.subheadline).frame(minHeight: 44).disabled(draft.busy)
                let actions = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
                GlassEffectContainer(spacing: 8) {
                    VStack(spacing: 12) {
                        actions {
                            Button { send("type") } label: {
                                HStack {
                                    if draft.phase == .delivering {
                                        ProgressView().tint(accent.readableInk)
                                        Text("Sending…").foregroundStyle(accent.readableInk)
                                    } else {
                                        Label("Send", systemImage: "arrow.up.circle.fill").foregroundStyle(accent.readableInk)
                                    }
                                }
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.glassProminent)
                            .tint(accent)
                            .keyboardShortcut(.return, modifiers: .command)
                            Button { send("clipboard") } label: {
                                Label("Copy", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                            .accessibilityLabel("Copy to computer clipboard")
                        }
                        .disabled(!draft.hasText)
                        actions {
                            key("Tab", "arrow.right.to.line", "tab")
                            key("Backspace", "delete.left", "backspace")
                            key("Enter", "return", "enter")
                        }
                    }
                    .disabled(draft.busy)
                }
            }
        }
        .padding(18)
        .bridgeSurface()
        .sensoryFeedback(.success, trigger: draft.result?.ok) { _, new in new == true }
    }

    private func key(_ title: String, _ icon: String, _ mode: String) -> some View {
        Button { send(mode) } label: {
            VStack(spacing: 5) {
                Image(systemName: icon)
                Text(title).font(.caption.weight(.medium))
            }.frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .accessibilityLabel(title)
    }

    private func send(_ mode: String) {
        guard let active else { return }
        Task { await draft.send(to: active, mode: mode) }
    }
}

/// Settings uses the same explicit action on an independent example draft.
struct CleanupButton: View {
    @ObservedObject var draft: Draft
    var isSample = false

    var body: some View {
        Group {
            if draft.canRestore {
                Button("Restore Original", systemImage: "arrow.uturn.backward") {
                    draft.restoreOriginal()
                }
                .accessibilityIdentifier(isSample ? "restoreSample" : "restoreOriginal")
                .accessibilityHint("Replaces the edit with your original text.")
            } else {
                Button {
                    Task { await draft.cleanUp() }
                } label: {
                    if draft.phase == .cleaning {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Cleaning…")
                        }
                    } else {
                        Label("Clean Up", systemImage: "sparkles")
                    }
                }
                .disabled(!draft.hasText || VoiceCleanup.unavailableReason != nil)
                .accessibilityIdentifier(isSample ? "cleanUpSample" : "cleanUp")
                .accessibilityHint("Edits the text on this device for review. Nothing is sent.")
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(draft.busy)
        .fixedSize(horizontal: false, vertical: true)
    }
}
