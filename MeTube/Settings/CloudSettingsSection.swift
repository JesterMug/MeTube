import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Settings › iCloud: whether this device's library is syncing and, when it isn't, why; Repair iCloud
/// Sync; and a sync report to send when devices don't agree.
struct CloudSettingsSection: View {
    @Environment(AppState.self) private var appState
    @State private var repairing = false
    @State private var repairResult: String?
    private var cloud: CloudStatus { .shared }

    /// A word or two for the row that opens this page.
    static var shortState: String {
        let cloud = CloudStatus.shared
        if cloud.needsAttention { return "Not Syncing" }
        if cloud.busy { return "Syncing" }
        return LibraryStore.isSyncing ? "On" : "Off"
    }

    var body: some View {
        Section {
            Label {
                Text(cloud.summary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                if cloud.busy && !cloud.needsAttention {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: cloud.needsAttention ? "exclamationmark.icloud" : "checkmark.icloud")
                        .foregroundStyle(cloud.needsAttention ? Color.orange : Color.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if let lastSend = cloud.lastSend {
                LabeledContent("Last Sent", value: lastSend.formatted(.relative(presentation: .named)))
            }
            if LibraryStore.isSyncing && LibraryStore.hasCloudEntitlement {
                Button("Repair iCloud Sync", systemImage: "arrow.triangle.2.circlepath.icloud") {
                    repairing = true
                    repairResult = nil
                    Task {
                        let said = await LibraryGuard.repair()
                        repairing = false
                        withAnimation(.smooth) { repairResult = said }
                    }
                }
                .disabled(repairing)
                if repairing {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Repairing…").foregroundStyle(.muted)
                    }
                } else if let repairResult {
                    Text(repairResult).font(.callout).foregroundStyle(.muted)
                }
            }
            let behind = DeviceVersions.behind()
            if !behind.isEmpty {
                Label("Update KoTube on your \(behind.formatted(.list(type: .and))) to keep everything in step.", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.callout)
                    .foregroundStyle(.muted)
            }
            #if os(iOS) || os(macOS)
            Button("Copy Sync Report", systemImage: "doc.on.doc") {
                Task {
                    let text = await cloud.report()
                    #if os(iOS)
                    UIPasteboard.general.string = text
                    #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    #endif
                    appState.announce("Sync Report Copied")
                }
            }
            #endif
        } header: {
            SettingsHeading("iCloud")
        } footer: {
            #if os(iOS) || os(macOS)
            Text("The sync report says what iCloud last did on this device, with no names or titles in it. Paste it into a message when your devices don't agree.")
            #endif
        }
        .task { await cloud.checkAccount() }
    }
}
