import LedgerCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var model = model
        Group {
            if let snapshot = model.snapshot {
                NavigationSplitView {
                    Sidebar(snapshot: snapshot)
                        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
                } detail: {
                    detail(snapshot)
                }
            } else {
                WelcomeView()
            }
        }
        .onAppear { model.undoManager = undoManager }
        .onChange(of: undoManager) { model.undoManager = undoManager }
        .sheet(item: $model.sheet) { sheet in
            if let snapshot = model.snapshot { content(sheet, snapshot) }
        }
        .modifier(CloudAlerts(cloud: model.cloud))
        .alert("That didn't work", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder private func detail(_ snapshot: Snapshot) -> some View {
        switch model.section ?? .dashboard {
        case .dashboard: DashboardView(snapshot: snapshot)
        case .transactions: TransactionsView(snapshot: snapshot)
        case .budgets: BudgetView(snapshot: snapshot)
        case .rules: RulesView(snapshot: snapshot)
        case .chat: ChatView()
        case .account(let id):
            if let account = snapshot.book.accounts[id] { AccountView(snapshot: snapshot, account: account).id(id) }
        }
    }

    @ViewBuilder private func content(_ sheet: Sheet, _ snapshot: Snapshot) -> some View {
        switch sheet {
        case .newAccount: AccountForm(snapshot: snapshot, account: nil)
        case .editAccount(let id): AccountForm(snapshot: snapshot, account: snapshot.book.accounts[id])
        case .newTransaction(let accountID): TransactionForm(snapshot: snapshot, accountID: accountID)
        case .newTrade(let accountID): TradeForm(snapshot: snapshot, accountID: accountID)
        case .balance(let accountID, let entryID): BalanceForm(snapshot: snapshot, accountID: accountID, entryID: entryID)
        case .rule(let id): RuleForm(snapshot: snapshot, rule: snapshot.book.rules[id])
        case .importFile(let accountID): ImportView(snapshot: snapshot, accountID: accountID)
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot

    var body: some View {
        @Bindable var model = model
        let sheet = snapshot.balanceSheet
        let inactive = snapshot.book.sortedAccounts.filter { !$0.isActive }
        List(selection: $model.section) {
            Section {
                Label("Dashboard", systemImage: "square.grid.2x2").tag(SidebarItem.dashboard)
                Label("Transactions", systemImage: "list.bullet").tag(SidebarItem.transactions)
                Label("Budgets", systemImage: "chart.pie").tag(SidebarItem.budgets)
                Label("Rules", systemImage: "wand.and.stars").tag(SidebarItem.rules)
                Label("Ask Claude", systemImage: "bubble.left.and.text.bubble.right").badge(model.chat.requests.count).tag(SidebarItem.chat)
            }
            ForEach(sheet.assets.groups + sheet.liabilities.groups) { group in
                Section {
                    ForEach(group.lines) { AccountRow(account: $0.account, balance: $0.balance).tag(SidebarItem.account($0.id)) }
                } header: {
                    HStack {
                        Text(group.kind.groupName)
                        Spacer()
                        Text(MoneyFormat.string(group.total, snapshot.book.currency, precision: 0)).monospacedDigit()
                    }
                    .padding(.trailing, 8)
                }
            }
            if !inactive.isEmpty {
                Section("Inactive") {
                    ForEach(inactive) { AccountRow(account: $0, balance: snapshot.currentBalance($0.id)).opacity(0.6).tag(SidebarItem.account($0.id)) }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { model.sheet = .newAccount } label: { Label("New Account", systemImage: "plus") }
                    .buttonStyle(.borderless)
                Spacer()
                if model.isUpdatingRates { ProgressView().controlSize(.small).help("Updating prices and exchange rates") }
            }
            .padding(10)
        }
    }
}

private struct AccountIcon: View {
    /// Increased while the row has the accent-colored selection behind it.
    @Environment(\.backgroundProminence) private var prominence
    let kind: AccountKind

    var body: some View {
        Image(systemName: kind.symbol).foregroundStyle(prominence == .increased ? Color.white : kind.color)
    }
}

private struct AccountRow: View {
    let account: Account
    let balance: Decimal

    var body: some View {
        HStack {
            Label { Text(account.name).lineLimit(1) } icon: { AccountIcon(kind: account.kind) }
            Spacer(minLength: 6)
            Text(MoneyFormat.string(balance, account.currency, precision: 0))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    @State private var currency = Locale.current.currency.flatMap { Currency.find($0.identifier)?.code } ?? "USD"

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "leaf.circle.fill").font(.system(size: 60)).foregroundStyle(Color.gain)
            Text("Welcome to Perhaps").font(.largeTitle.weight(.semibold))
            Text("Your accounts, spending and net worth, kept in one file on this Mac.").foregroundStyle(.secondary)
            CurrencyPicker("Main currency", code: $currency).frame(width: 320).padding(.vertical, 8)
            VStack(spacing: 10) {
                Button {
                    var book = Book(currency: currency)
                    for category in Category.defaults() { book.categories.put(category) }
                    if model.open(book) { model.sheet = .newAccount }
                } label: { Text("Start Fresh").frame(width: 220) }
                    .buttonStyle(.borderedProminent)
                Button {
                    if let book = model.chooseMaybeExport(currency: currency) { model.open(book) }
                } label: { Text("Bring Data from Maybe…").frame(width: 220) }
                if let cloud = model.cloud, CloudSync.container != nil {
                    Button { cloud.run { try await cloud.join() } } label: { Text("Use My iCloud Ledger").frame(width: 220) }
                        .disabled(cloud.isBusy)
                }
                Button {
                    if let book = try? DemoData.book() { model.open(book) }
                } label: { Text("Look Around with Demo Data").frame(width: 220) }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
