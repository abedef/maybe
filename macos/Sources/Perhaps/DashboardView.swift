import LedgerCore
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    @AppStorage("dashboardPeriod") private var period = Period.last30Days
    @AppStorage("cashFlowPeriod") private var flowPeriod = Period.last30Days

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if model.hasAccounts {
                    RateWarning(snapshot: snapshot)
                    netWorth
                    let sheet = snapshot.balanceSheet
                    BalanceSheetCard(title: "Assets", side: sheet.assets, currency: snapshot.book.currency)
                    if !sheet.liabilities.groups.isEmpty {
                        BalanceSheetCard(title: "Debts", side: sheet.liabilities, currency: snapshot.book.currency)
                    }
                    cashFlow
                } else {
                    ContentUnavailableView {
                        Label("No accounts yet", systemImage: "building.columns")
                    } description: {
                        Text("Add an account by hand, or import one or more from a CSV file.")
                    } actions: {
                        Button("New Account…") { model.sheet = .newAccount }.buttonStyle(.borderedProminent)
                        Button("Import File…") { model.sheet = .importFile(accountID: nil) }
                    }
                    .padding(.top, 120)
                }
            }
            .padding(22)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Dashboard")
        .toolbar { NewTransactionButton(accountID: nil) }
    }

    private var netWorth: some View {
        let points = snapshot.netWorthSeries(period.span(today: snapshot.today))
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Net Worth").foregroundStyle(.secondary)
                        Text(money(points.last?.value ?? 0, snapshot.book.currency)).font(.system(size: 32, weight: .semibold)).monospacedDigit()
                        TrendLabel(trend: Trend(current: points.last?.value ?? 0, previous: points.first?.value ?? 0),
                                   currency: snapshot.book.currency, comparison: period.comparisonLabel)
                    }
                    Spacer()
                    PeriodPicker(period: $period)
                }
                ValueChart(points: points, currency: snapshot.book.currency).frame(height: 220)
            }
        }
    }

    private var cashFlow: some View {
        let chart = CashFlowChart(snapshot: snapshot, span: flowPeriod.span(today: snapshot.today))
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Cash Flow").font(.headline)
                    Spacer()
                    PeriodPicker(period: $flowPeriod)
                }
                if chart.isEmpty {
                    Text("No income or spending in this period.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    chart
                }
            }
        }
    }
}

/// Totals are wrong without a rate, so say so instead of quietly counting 1:1.
struct RateWarning: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot

    var body: some View {
        let missing = snapshot.missingRates
        if !missing.isEmpty && !model.isUpdatingRates {
            Card(padding: 12) {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("No exchange rate for \(missing.map { "\($0.from) to \($0.to)" }.joined(separator: ", ")). Those amounts are counted 1:1.")
                    Spacer()
                    Button("Get Rates") { model.updateRates() }
                    SettingsLink { Text("Enter by Hand…") }
                }
            }
        }
    }
}

struct NewTransactionButton: View {
    @Environment(AppModel.self) private var model
    let accountID: String?
    var body: some View {
        Button { model.sheet = .newTransaction(accountID: accountID) } label: { Label("New Transaction", systemImage: "plus") }
            .disabled(!model.hasAccounts)
            .help("New transaction")
    }
}

private struct BalanceSheetCard: View {
    @Environment(AppModel.self) private var model
    let title: String
    let side: BalanceSheet.Side
    let currency: String

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Text(money(side.total, currency)).font(.headline).monospacedDigit()
                }
                GeometryReader { proxy in
                    HStack(spacing: 3) {
                        ForEach(side.groups) { group in
                            RoundedRectangle(cornerRadius: 3).fill(group.kind.color)
                                .frame(width: max((proxy.size.width - CGFloat(side.groups.count - 1) * 3) * max(group.weight, 0) / 100, 2))
                        }
                    }
                }
                .frame(height: 8)
                .clipped()
                VStack(spacing: 0) {
                    ForEach(side.groups) { group in
                        DisclosureGroup {
                            ForEach(group.lines) { line in
                                Button { model.section = .account(line.id) } label: {
                                    HStack {
                                        Text(line.account.name)
                                        if line.account.currency != currency {
                                            Text(money(line.balance, line.account.currency)).foregroundStyle(.secondary).font(.callout)
                                        }
                                        Spacer()
                                        Text(money(line.converted, currency)).monospacedDigit()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.leading, 38)
                                .padding(.vertical, 6)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Badge(symbol: group.kind.symbol, color: group.kind.color)
                                Text(group.kind.groupName).fontWeight(.medium)
                                Spacer()
                                Text(String(format: "%.1f%%", group.weight)).foregroundStyle(.secondary).monospacedDigit()
                                Text(money(group.total, currency)).monospacedDigit().frame(minWidth: 120, alignment: .trailing)
                            }
                            .padding(.vertical, 5)
                        }
                    }
                }
            }
        }
    }
}
