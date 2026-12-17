import SwiftUI
import UniformTypeIdentifiers

/// Settings, from the desk's gear button (2026-12-17: Henge X runs apps only, without macOS). JIT for the apps'
/// processes, the Mac apps on the desk, what iOS gave Henge X, and the log.
struct SettingsView: View {
    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var store = MacAppsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    private var pairing: String {
        guard JITPairingFileStore.exists else { return "None" }
        switch JITPairingFileStore.source {
        case .onDevice?: return "Made on this \(Device.name)"
        default: return "Imported"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("JIT") {
                    LabeledContent("Pairing file", value: pairing)
                    Button("Set up JIT") { jit.showSetup = true }
                    Text("Helium, World of Warcraft and the other Mac apps turn on JIT in their own process with this pairing file, through LocalDevVPN.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("Mac Apps") {
                    ForEach(store.apps.filter { $0.url.pathExtension.lowercased() == "app" }) { app in
                        Text(app.name)
                    }
                    .onDelete { offsets in
                        let shown = store.apps.filter { $0.url.pathExtension.lowercased() == "app" }
                        for i in offsets where i < shown.count { store.delete(shown[i]) }
                    }
                    Button("Add a Mac App…") { picking = true }
                    if let busy = store.busy { Text(busy).font(.footnote).foregroundStyle(.secondary) }
                    if let problem = store.problem { Text(problem).font(.footnote).foregroundStyle(.red) }
                    Text("A .dmg or an .app. It goes in the Dock; swipe it here to remove it.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .listRowBackground(Desk.card)
                Section("Memory") {
                    LabeledContent("Extended addressing", value: Entitlements.extendedAddressing ? "On" : "Off")
                    LabeledContent("Increased memory limit", value: Entitlements.increasedMemory ? "On" : "Off")
                    LabeledContent("Limit", value: ByteText.string(UInt64(Entitlements.memoryLimitAtLaunch)))
                }
                .listRowBackground(Desk.card)
                Section("Log") {
                    ShareLink(item: HengeLog.logFileURL) { Label("Share henge.log", systemImage: "square.and.arrow.up") }
                }
                .listRowBackground(Desk.card)
            }
            .scrollContentBackground(.hidden)
            .background(Desk.page)
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.diskImage, .applicationBundle, .folder]) { result in
                if case .success(let url) = result { store.bring(in: url) }
            }
            .sheet(isPresented: $jit.showSetup) { JITSetupFlow() }
            .onAppear { if store.apps.isEmpty { store.reload() } }
        }
        .preferredColorScheme(.dark)
    }
}
