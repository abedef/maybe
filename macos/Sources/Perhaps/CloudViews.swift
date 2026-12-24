import CloudKit
import LedgerCore
import SwiftUI

struct CloudSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let cloud = model.cloud, CloudSync.container != nil {
            CloudForm(cloud: cloud)
        } else {
            ContentUnavailableView("iCloud is not available", systemImage: "icloud.slash",
                                   description: Text("This copy of Perhaps isn't signed for iCloud. Your ledger is only on this Mac."))
        }
    }
}

private struct CloudForm: View {
    let cloud: CloudSync
    @State private var confirmsLeaving = false

    var body: some View {
        Form {
            Section {
                if cloud.isOn {
                    LabeledContent("iCloud") { status }
                    HStack {
                        Button("Sync Now") { cloud.run { try await cloud.syncNow() } }
                        if cloud.role == .owner {
                            Button("Turn Off on This Mac") { cloud.turnOff() }
                        } else {
                            Button("Leave Shared Ledger…") { confirmsLeaving = true }
                        }
                    }
                    .disabled(cloud.isBusy)
                } else {
                    Button("Turn On iCloud") { cloud.run { try await cloud.turnOn() } }.disabled(cloud.isBusy)
                }
                if let problem = cloud.problem { Text(problem).foregroundStyle(Color.loss) }
            } footer: {
                FormNote("Keeps your ledger the same on all your Macs. Amounts, names and notes are stored encrypted in your own iCloud. Turning it off leaves the ledger on this Mac.")
            }
            if cloud.isOn {
                Section {
                    ForEach(cloud.people) { LabeledContent($0.name, value: $0.detail) }
                    if cloud.role == .owner {
                        Button(cloud.people.isEmpty ? "Share Ledger…" : "Manage Sharing…") { cloud.run { try await cloud.share() } }
                            .disabled(cloud.isBusy || cloud.isJoining)
                    }
                } header: {
                    Text("People")
                } footer: {
                    FormNote("People you invite see the whole ledger, in Perhaps on their own Mac. You choose whether they can change it.")
                }
            }
        }
        .formStyle(.grouped)
        .task { await cloud.loadPeople() }
        .confirmationDialog("Leave this shared ledger?", isPresented: $confirmsLeaving) {
            Button("Leave", role: .destructive) { cloud.run { try await cloud.leave() } }
        } message: {
            Text("You keep a copy on this Mac, but it no longer changes with the others.")
        }
    }

    @ViewBuilder private var status: some View {
        if cloud.isBusy || cloud.isJoining {
            ProgressView().controlSize(.small)
        } else if let date = cloud.lastSync {
            Text("Synced \(date.formatted(date: .omitted, time: .shortened))")
        } else {
            Text("On")
        }
    }
}

/// The two questions iCloud can raise, asked in the main window because either can come up on the welcome screen.
struct CloudAlerts: ViewModifier {
    let cloud: CloudSync?

    func body(content: Content) -> some View {
        if let cloud {
            content
                .alert("There is already a ledger in your iCloud", isPresented: Binding(get: { cloud.mustChoose }, set: { cloud.mustChoose = $0 })) {
                    Button("Use the One in iCloud") { cloud.run { try await cloud.join() } }
                    Button("Replace It with This Mac's", role: .destructive) { cloud.run { try await cloud.replaceCloud() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("If you use the one in iCloud, this Mac's ledger is copied aside first. If you replace it, your other Macs and anyone you share with stop syncing.")
                }
                .alert("Open the ledger shared with you?", isPresented: Binding(get: { cloud.invitation != nil }, set: { if !$0 { cloud.invitation = nil } }),
                       presenting: cloud.invitation) { invitation in
                    Button("Open") { cloud.run { try await cloud.acceptInvitation(invitation) } }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("It takes the place of the ledger on this Mac, which is copied aside first.")
                }
        } else {
            content
        }
    }
}
