import AppKit
import LedgerCore
import SwiftUI

/// Draws the app's own windows, filled with demo data, into PNG files and quits. Set
/// PERHAPS_SCREENSHOTS to a folder to use it. It needs no screen recording permission.
@MainActor
enum Screenshots {
    static let requestedFolder: URL? = ProcessInfo.processInfo.environment["PERHAPS_SCREENSHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    static var model: AppModel?

    static func run(into folder: URL) {
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await capture(folder)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Screenshots failed: \(error)\n".utf8))
                exit(1)
            }
        }
    }

    private static func capture(_ folder: URL) async throws {
        try await settle()
        guard let model, let book = model.snapshot?.book, let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else {
            throw LedgerError("The main window did not open.")
        }
        // Keeps a resting pointer from adding chart tooltips to the pictures.
        window.ignoresMouseEvents = true
        window.setContentSize(NSSize(width: 1240, height: 820))
        func accountID(_ kind: AccountKind) -> String? { book.sortedAccounts.first { $0.kind == kind }?.id }
        func snap(_ name: String, _ target: NSWindow? = nil) async throws {
            try await settle()
            try save(target ?? window.attachedSheet ?? window, folder.appending(path: name + ".png"))
        }

        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for (name, section) in [("dashboard", SidebarItem.dashboard), ("transactions", .transactions), ("budgets", .budgets), ("rules", .rules)] {
                model.section = section
                try await snap(name + suffix)
            }
            for kind in [AccountKind.depository, .investment, .loan] {
                guard let id = accountID(kind) else { continue }
                model.section = .account(id)
                try await snap("account-\(kind.rawValue.lowercased())" + suffix)
            }
        }
        NSApp.appearance = NSAppearance(named: .aqua)
        let sheets: [(String, Sheet)] = [("new-account", .newAccount), ("new-transaction", .newTransaction(accountID: nil)),
                                         ("edit-rule", .rule(book.sortedRules.first?.id)), ("import", .importFile)]
        for (name, sheet) in sheets {
            model.sheet = sheet
            try await snap(name)
            model.sheet = nil
            try await settle()
        }
        for (name, tab) in [("settings-general", SettingsView.Tab.general), ("settings-categories", .categories), ("settings-rates", .rates), ("settings-icloud", .cloud), ("settings-data", .data)] {
            // The real Settings scene shows these tabs in the toolbar; a plain window needs room above them.
            let settings = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(tab: tab).environment(model).padding(.top, 12)))
            settings.title = "Settings"
            settings.isReleasedWhenClosed = false
            settings.orderFront(nil)
            try await snap(name, settings)
            settings.close()
        }
        let welcome = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView().environment(model).frame(width: 900, height: 600)))
        welcome.title = "Perhaps"
        welcome.isReleasedWhenClosed = false
        welcome.orderFront(nil)
        try await snap("welcome", welcome)
    }

    private static func settle() async throws { try await Task.sleep(for: .milliseconds(1200)) }

    private static func save(_ window: NSWindow, _ url: URL) throws {
        // The frame view includes the title bar and toolbar.
        guard let view = window.contentView?.superview ?? window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw LedgerError("Could not draw \(url.lastPathComponent).")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw LedgerError("Could not write \(url.lastPathComponent).") }
        try png.write(to: url)
    }
}
