import LedgerCore
import SwiftUI

struct AccountView: View {
    private enum Tab: String, CaseIterable { case activity = "Activity", holdings = "Holdings", details = "Details" }

    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    let account: Account
    @AppStorage("accountPeriod") private var period = Period.last90Days
    @State private var tab = Tab.activity
    @State private var view = Snapshot.BalanceView.total
    @State private var selection: Set<String> = []
    @State private var showsInspector = false
    @State private var asksToDelete = false
    @State private var search = ""

    private var isInvestment: Bool { account.kind.balanceType == .investment }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch tab {
            case .activity: activity
            case .holdings: HoldingsList(snapshot: snapshot, account: account, showEntry: show)
            case .details: details
            }
        }
        .searchable(text: $search, prompt: isInvestment ? "Name, note or ticker" : "Name, note or merchant")
        .onChange(of: search) {
            if !search.isEmpty { tab = .activity }
            // Otherwise the bulk editor could change entries that are no longer shown.
            selection.formIntersection(snapshot.entries(accountID: account.id, matching: search).map(\.id))
        }
        .navigationTitle(account.name)
        .navigationSubtitle(account.kind.subtypeLabel(account.subtype) ?? account.kind.singularName)
        .inspector(isPresented: $showsInspector) {
            SelectionInspector(snapshot: snapshot, ids: selection).inspectorColumnWidth(min: 270, ideal: 310, max: 420)
        }
        .onChange(of: selection) { if !selection.isEmpty { showsInspector = true } }
        .onChange(of: snapshot.book.entries.count) { selection = selection.filter { snapshot.book.entries[$0] != nil } }
        .toolbar {
            Menu {
                Button("New Transaction…") { model.sheet = .newTransaction(accountID: account.id) }
                if isInvestment { Button("New Trade…") { model.sheet = .newTrade(accountID: account.id) } }
                Button("Update Balance…") { model.sheet = .balance(accountID: account.id, entryID: nil) }
                Button("Import File…") { model.sheet = .importFile(accountID: account.id) }
            } label: { Label("Add", systemImage: "plus") }
                .help("Add to this account")
            Menu {
                Button("Edit Account…") { model.sheet = .editAccount(account.id) }
                Button(account.isActive ? "Deactivate" : "Reactivate") {
                    model.perform(account.isActive ? "Deactivate Account" : "Reactivate Account") { $0.accounts.update(account.id) { $0.isActive.toggle() } }
                }
                Divider()
                Button("Delete Account…", role: .destructive) { asksToDelete = true }
            } label: { Label("Account", systemImage: "ellipsis.circle") }
            Button { showsInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }.help("Show or hide details")
        }
        .confirmationDialog("Delete \(account.name) and its \(snapshot.entries[account.id]?.count ?? 0) entries?", isPresented: $asksToDelete) {
            Button("Delete Account", role: .destructive) { model.perform("Delete Account") { $0.deleteAccount(account.id) } }
        } message: {
            Text("Deactivate it instead to keep its history out of your totals.")
        }
    }

    private var header: some View {
        let points = snapshot.accountSeries(account, span: period.span(today: snapshot.today), view: view)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.isAsset ? "Balance" : "Owed").foregroundStyle(.secondary)
                    Text(money(points.last?.value ?? 0, account.currency)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                    TrendLabel(trend: Trend(current: points.last?.value ?? 0, previous: points.first?.value ?? 0, upIsGood: account.isAsset),
                               currency: account.currency, comparison: period.comparisonLabel)
                }
                Spacer()
                if isInvestment {
                    Picker("Show", selection: $view) {
                        Text("Total").tag(Snapshot.BalanceView.total)
                        Text("Holdings").tag(Snapshot.BalanceView.holdings)
                        Text("Cash").tag(Snapshot.BalanceView.cash)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                PeriodPicker(period: $period)
            }
            ValueChart(points: points, currency: account.currency, upIsGood: account.isAsset).frame(height: 170)
            Picker("Section", selection: $tab) {
                ForEach(Tab.allCases.filter { $0 != .holdings || isInvestment }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .padding(20)
    }

    private func show(_ entryID: String) {
        search = ""
        tab = .activity
        selection = [entryID]
    }

    private var activity: some View {
        let entries = snapshot.entries(accountID: account.id, matching: search)
        return List(selection: $selection) {
            ForEach(DayGroup.make(entries)) { group in
                Section {
                    ForEach(group.entries) { EntryRow(entry: $0, snapshot: snapshot, showsAccount: false).tag($0.id) }
                } header: {
                    HStack {
                        Text(group.day.heading)
                        Spacer()
                        if let balance = snapshot.balance(accountID: account.id, on: group.day) {
                            DayBalance(balance: balance, account: account)
                        }
                    }
                }
            }
        }
        .overlay { if entries.isEmpty && !search.isEmpty { ContentUnavailableView.search(text: search) } }
        .contextMenu(forSelectionType: String.self) { ids in EntryMenu(snapshot: snapshot, ids: ids) }
        .onDeleteCommand {
            let ids = selection.filter { snapshot.book.entries[$0]?.valuation != .openingAnchor }
            guard !ids.isEmpty else { return }
            model.perform("Delete Entries") { $0.deleteEntries(Array(ids)) }
        }
    }

    private var details: some View {
        Form {
            LabeledContent("Type", value: account.kind.subtypeLabel(account.subtype) ?? account.kind.singularName)
            LabeledContent("Currency", value: account.currency)
            if let opening = snapshot.book.openingEntry(accountID: account.id) {
                LabeledContent(opening.name, value: "\(money(opening.amount, account.currency)) on \(opening.date.medium)")
                if account.kind == .loan {
                    LabeledContent("Remaining principal", value: money(snapshot.currentBalance(account.id), account.currency))
                }
                if account.kind == .loan, let payment = monthlyPayment(principal: opening.amount) {
                    LabeledContent("Monthly payment", value: money(payment, account.currency))
                }
            }
            if account.kind == .property || account.kind == .vehicle, let change = snapshot.changeSincePurchase(account) {
                LabeledContent("Value now", value: money(change.current, account.currency))
                LabeledContent("Since purchase") { TrendLabel(trend: change, currency: account.currency) }
            }
            ForEach(account.kind.detailFields.filter { !account[$0].isEmpty }, id: \.self) { LabeledContent($0.label, value: detail($0)) }
            Button("Edit Account…") { model.sheet = .editAccount(account.id) }
        }
        .formStyle(.grouped)
    }

    private func detail(_ field: DetailField) -> String {
        let text = account[field]
        switch field {
        case .availableCredit, .minimumPayment, .annualFee: return Decimal(plain: text).map { money($0, account.currency) } ?? text
        case .rateType: return text.capitalized
        default: return text
        }
    }

    /// The usual annuity formula; only fixed-rate loans have one payment for the whole term.
    private func monthlyPayment(principal: Decimal) -> Decimal? {
        guard account[.rateType].lowercased() == "fixed", let rate = Double(account[.interestRate]), let months = Double(account[.termMonths]), months > 0 else { return nil }
        let monthly = rate / 1200
        let payment = monthly == 0 ? principal.double / months : principal.double * monthly * pow(1 + monthly, months) / (pow(1 + monthly, months) - 1)
        return Decimal(payment).rounded(2)
    }
}

/// The balance at the end of a day, and on a click what it is made of.
private struct DayBalance: View {
    let balance: DailyBalance
    let account: Account
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            HStack(spacing: 4) {
                Text(money(balance.end, account.currency)).monospacedDigit()
                Image(systemName: "chevron.down").font(.caption2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Balance at the end of the day. Click to see what changed it.")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { DayBalanceDetail(balance: balance, account: account) }
    }
}

struct DayBalanceDetail: View {
    let balance: DailyBalance
    let account: Account

    var body: some View {
        let steps = balance.steps(account.kind)
        Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 7) {
            line("Start of day", money(balance.start, account.currency))
            ForEach(steps) { step in
                line(step.label, (step.amount > 0 ? "+" : "") + money(step.amount, account.currency)).foregroundStyle(.secondary)
            }
            if steps.isEmpty { Text("Nothing changed it").foregroundStyle(.secondary) }
            Divider()
            line("End of day", money(balance.end, account.currency)).fontWeight(.semibold)
        }
        .padding(16)
        .frame(minWidth: 250)
    }

    private func line(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
            Text(value).monospacedDigit().gridColumnAlignment(.trailing)
        }
    }
}

private struct HoldingsList: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    let account: Account
    let showEntry: (String) -> Void
    @State private var pricing: Security?
    @State private var showing: Security?

    private struct Line: Identifiable {
        let id: String
        let name: String
        let detail: String
        let weight: Double
        let value: Decimal
        let cost: Decimal?
        let price: Decimal
        let quantity: Decimal
    }

    private var lines: [Line] {
        let total = snapshot.currentBalance(account.id)
        return snapshot.currentHoldings(account.id).map { holding in
            let security = snapshot.book.securities[holding.securityID]
            return Line(id: holding.securityID, name: security?.displayName ?? "", detail: security?.ticker ?? "",
                        weight: total == 0 ? 0 : (holding.amount / total * 100).double, value: holding.amount,
                        cost: snapshot.averageCost(accountID: account.id, securityID: holding.securityID), price: holding.price, quantity: holding.quantity)
        }
    }

    var body: some View {
        Table(lines) {
            TableColumn("Holding") { line in
                VStack(alignment: .leading) {
                    Button(line.name) { showing = snapshot.book.securities[line.id] }
                        .buttonStyle(.link).multilineTextAlignment(.leading).help("Show its trades")
                    Text(line.detail).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
            }
            .width(min: 140, ideal: 200)
            TableColumn("Weight") { Text(String(format: "%.1f%%", $0.weight)).monospacedDigit() }.width(60)
            TableColumn("Shares") { Text(AmountField.display($0.quantity)).monospacedDigit() }.width(min: 60, ideal: 80)
            TableColumn("Price") { Text(unitPrice($0.price, account.currency)).monospacedDigit() }.width(min: 80, ideal: 100)
            TableColumn("Avg. cost") { Text($0.cost.map { unitPrice($0, account.currency) } ?? "").monospacedDigit() }.width(min: 80, ideal: 100)
            TableColumn("Value") { Text(money($0.value, account.currency)).monospacedDigit() }.width(min: 90, ideal: 110)
            TableColumn("Return") { line in
                if let cost = line.cost { TrendLabel(trend: Trend(current: line.value, previous: cost * line.quantity), currency: account.currency) }
            }
            .width(min: 140, ideal: 170)
            TableColumn("") { line in
                Button("Set Price…") { pricing = snapshot.book.securities[line.id] }.controlSize(.small)
            }
            .width(90)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                let cash = snapshot.currentCash(account.id), total = snapshot.currentBalance(account.id)
                Text("Cash \(money(cash, account.currency))" + (total == 0 ? "" : String(format: " (%.1f%%)", (cash / total * 100).double))).monospacedDigit()
                Spacer()
                Button("New Trade…") { model.sheet = .newTrade(accountID: account.id) }
            }
            .padding(10)
            .background(.bar)
        }
        .sheet(item: $pricing) { PriceForm(security: $0, currency: account.currency) }
        .sheet(item: $showing) { HoldingTrades(snapshot: snapshot, account: account, security: $0, showEntry: showEntry) }
    }
}

/// Every trade behind one holding.
struct HoldingTrades: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    let account: Account
    let security: Security
    let showEntry: (String) -> Void
    @State private var asksToDelete = false

    var body: some View {
        let trades = snapshot.trades(accountID: account.id, securityID: security.id)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(security.displayName).font(.title3.weight(.semibold))
                Text("\(trades.count) \(trades.count == 1 ? "trade" : "trades") in \(account.name)").foregroundStyle(.secondary)
            }
            .padding(20)
            Table(trades) {
                TableColumn("Date") { Text($0.date.medium) }.width(min: 90, ideal: 100)
                TableColumn("Type") { Text($0.isSale ? "Sell" : "Buy") }.width(45)
                TableColumn("Shares") { Text(AmountField.display(abs($0.trade?.quantity ?? 0))).monospacedDigit() }.width(min: 60, ideal: 80)
                TableColumn("Price") { Text(unitPrice($0.trade?.price ?? 0, $0.currency)).monospacedDigit() }.width(min: 80, ideal: 90)
                TableColumn("Total") { Text(money(abs($0.amount), $0.currency)).monospacedDigit() }.width(min: 90, ideal: 100)
                TableColumn("") { entry in
                    Button("Edit…") {
                        dismiss()
                        showEntry(entry.id)
                    }
                    .controlSize(.small)
                }
                .width(60)
            }
            .frame(height: 300)
            HStack {
                Button("Delete Holding…", role: .destructive) { asksToDelete = true }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 600)
        .confirmationDialog("Delete \(security.displayName) and its \(trades.count) \(trades.count == 1 ? "trade" : "trades")?", isPresented: $asksToDelete) {
            Button("Delete Holding", role: .destructive) {
                if model.perform("Delete Holding", { $0.deleteEntries(trades.map(\.id)) }) { dismiss() }
            }
        } message: {
            Text("This also takes back the cash the trades spent and received.")
        }
    }
}

private extension Entry {
    var isSale: Bool { (trade?.quantity ?? 0) < 0 }
}

private struct PriceForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let security: Security
    let currency: String
    @State private var name = ""
    @State private var price: Decimal?
    @State private var date = Day.today

    var body: some View {
        SheetFrame(title: security.ticker, action: "Save", canSubmit: price != nil || name != security.name, submit: {
            let saved = model.perform("Set Price") { book in
                book.securities.update(security.id) { $0.name = name }
                if let price { book.prices.put(SecurityPrice(securityID: security.id, date: date, price: price, currency: currency)) }
            }
            if saved { dismiss() }
        }) {
            Form {
                TextField("Name", text: $name)
                AmountField("Price (\(currency))", value: $price)
                DayPicker("On", day: $date)
            }
            .formStyle(.grouped)
        }
        .onAppear { name = security.name }
    }
}

struct AccountForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let snapshot: Snapshot
    let isNew: Bool
    @State private var account: Account
    @State private var balance: Decimal?
    @State private var openingDate: Day

    init(snapshot: Snapshot, account: Account?) {
        self.snapshot = snapshot
        isNew = account == nil
        _account = State(initialValue: account ?? Account(name: "", kind: .depository, subtype: "checking", currency: snapshot.book.currency))
        let opening = account.flatMap { snapshot.book.openingEntry(accountID: $0.id) }
        _balance = State(initialValue: opening?.amount ?? (account == nil ? nil : 0))
        _openingDate = State(initialValue: opening?.date ?? Day.today.adding(years: -2))
    }

    var body: some View {
        SheetFrame(title: isNew ? "New Account" : "Edit Account", action: isNew ? "Add" : "Save",
                   canSubmit: !account.name.trimmingCharacters(in: .whitespaces).isEmpty && balance != nil, submit: save) {
            Form {
                Section {
                    Picker("Type", selection: $account.kind) {
                        ForEach(AccountKind.allCases) { Label($0.singularName, systemImage: $0.symbol).tag($0) }
                    }
                    .disabled(!isNew)
                    if !account.kind.subtypes.isEmpty {
                        Picker("Subtype", selection: $account.subtype) {
                            Text("None").tag(String?.none)
                            ForEach(account.kind.subtypes, id: \.key) { Text($0.label).tag(Optional($0.key)) }
                        }
                    }
                    TextField("Name", text: $account.name)
                    CurrencyPicker(code: $account.currency)
                }
                Section {
                    AmountField(account.kind.valuationName(.openingAnchor), value: $balance)
                    DayPicker("As of", day: $openingDate)
                } footer: {
                    FormNote(account.isAsset ? "Transactions after this day build on it." : "Enter what you owe as a positive amount.")
                }
                if !account.kind.detailFields.isEmpty {
                    Section("Details") {
                        ForEach(account.kind.detailFields, id: \.self) { field in
                            if field == .rateType {
                                Picker(field.label, selection: $account[field]) {
                                    Text("Unknown").tag("")
                                    Text("Fixed").tag("fixed")
                                    Text("Variable").tag("variable")
                                    Text("Adjustable").tag("adjustable")
                                }
                            } else {
                                TextField(field.label, text: $account[field])
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .onChange(of: account.kind) { account.subtype = account.kind.subtypes.first?.key }
    }

    private func save() {
        guard let balance else { return }
        let saved = model.perform(isNew ? "Add Account" : "Edit Account") { book in
            if isNew {
                try book.addAccount(account, openingBalance: balance, openingDate: openingDate)
            } else {
                try book.updateAccount(account)
                try book.setOpeningBalance(accountID: account.id, balance: balance, date: openingDate)
            }
        }
        if saved {
            dismiss()
            if isNew { model.section = .account(account.id) }
            model.updateRates()
        }
    }
}
