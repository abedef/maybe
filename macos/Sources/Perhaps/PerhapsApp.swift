import AppKit
import CloudKit
import LedgerCore
import SwiftUI

@main
struct PerhapsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Perhaps", id: "main") {
            RootView()
                .environment(model)
                .onAppear { Appearance.current.apply() }
                .frame(minWidth: 940, minHeight: 600)
        }
        .defaultSize(width: 1240, height: 800)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started with `swift run`, which has no app bundle. The real app must not come
        // forward by itself, because a shortcut can start it in the background.
        if Bundle.main.bundleIdentifier == nil || Screenshots.requestedFolder != nil {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        if let folder = Screenshots.requestedFolder { Screenshots.run(into: folder) }
        else if let question = Ask.question { Ask.run(question) }
    }

    /// Someone opened a link to a shared ledger. The main window asks before anything happens.
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        AppModel.shared.cloud?.invitation = metadata
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Transaction…") { model.sheet = .newTransaction(accountID: model.selectedAccountID) }
                .keyboardShortcut("n")
                .disabled(!model.hasAccounts)
            Button("New Account…") { model.sheet = .newAccount }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(model.snapshot == nil)
            Divider()
            Button("Import File…") { model.sheet = .importFile(accountID: model.selectedAccountID) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(model.snapshot == nil)
            Button("Export Data…") { model.exportData() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model.snapshot == nil)
        }
        CommandGroup(after: .sidebar) {
            Button("Dashboard") { model.section = .dashboard }.keyboardShortcut("1")
            Button("Transactions") { model.section = .transactions }.keyboardShortcut("2")
            Button("Budgets") { model.section = .budgets }.keyboardShortcut("3")
            Button("Rules") { model.section = .rules }.keyboardShortcut("4")
            Button("Ask Claude") { model.section = .chat }.keyboardShortcut("5")
            Divider()
        }
    }
}
