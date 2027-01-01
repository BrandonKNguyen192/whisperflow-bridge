import SwiftUI
import WhisperBridgeCore

struct ContentView: View {
    @EnvironmentObject private var profiles: ProfileStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false
    @State private var compactColumn: NavigationSplitViewColumn = .detail
    @StateObject private var draft = Draft()

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            SidebarView(showSettings: $showSettings)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
                .disabled(draft.sending)
        } detail: {
            ComposeView(draft: draft, showSettings: $showSettings)
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .onChange(of: profiles.active?.id) { compactColumn = .detail }
        .transaction { if reduceMotion { $0.animation = nil } }
        .onAppear {
            #if DEBUG
            showSettings = ProcessInfo.processInfo.environment["WB_SHOW_SETTINGS"] == "1"
            #endif
        }
    }
}
