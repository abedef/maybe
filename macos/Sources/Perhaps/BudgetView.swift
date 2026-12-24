import LedgerCore
import SwiftUI

struct BudgetView: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    @State private var month = Day.today.startOfMonth
    @State private var asksForTotals = false

    private var currency: String { snapshot.book.currency }

    var body: some View {
        let report = snapshot.budgetReport(month: month)
        ScrollView {
            VStack(spacing: 18) {
                RateWarning(snapshot: snapshot)
                if report.isSetUp {
                    summary(report)
                    categories(report)
                } else {
                    ContentUnavailableView {
                        Label("No budget for \(month.monthName)", systemImage: "chart.pie")
                    } description: {
                        Text("You spent \(money(report.actualSpending, currency)) this month. Your usual month is \(money(report.medianSpending, currency)).")
                    } actions: {
                        Button("Set Up Budget…") { asksForTotals = true }.buttonStyle(.borderedProminent)
                        if let last = lastBudget {
                            Button("Copy from \(last.month.monthName)") {
                                model.perform("Copy Budget") { book in
                                    book.budgets.put(Budget(month: month, currency: last.currency, spending: last.spending,
                                                            expectedIncome: last.expectedIncome, allocations: last.allocations))
                                }
                            }
                        }
                    }
                    .padding(.top, 40)
                }
                actuals
            }
            .padding(22)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Budgets")
        .navigationSubtitle(month.monthName)
        .toolbar {
            Button { month = month.adding(months: -1) } label: { Label("Previous Month", systemImage: "chevron.left") }
                .disabled(!snapshot.isValidBudgetMonth(month.adding(months: -1)))
                .help("Previous month")
            Menu(month.monthName) {
                ForEach(years, id: \.self) { year in
                    Section(String(year)) {
                        ForEach(months.filter { $0.year == year }, id: \.self) { choice in Button(choice.monthName) { month = choice } }
                    }
                }
            }
            .help("Go to a month")
            Button("This Month") { month = snapshot.today.startOfMonth }.disabled(month == snapshot.today.startOfMonth)
            Button { month = month.adding(months: 1) } label: { Label("Next Month", systemImage: "chevron.right") }
                .disabled(!snapshot.isValidBudgetMonth(month.adding(months: 1)))
                .help("Next month")
        }
        .sheet(isPresented: $asksForTotals) { BudgetForm(report: report, currency: currency) }
    }

    /// Every month that can have a budget, newest first.
    private var months: [Day] {
        Array(sequence(first: snapshot.today.startOfMonth) { $0.adding(months: -1) }.prefix(while: snapshot.isValidBudgetMonth))
    }

    private var years: [Int] { Array(Set(months.map(\.year))).sorted(by: >) }

    /// The month as it went, with or without a budget.
    @ViewBuilder private var actuals: some View {
        let statement = snapshot.incomeStatement
        let sides = [("Income", Category.Flow.income), ("Spending", .expense)].map { (title: $0.0, flow: $0.1, total: statement.total($0.1, in: .month(of: month))) }
        ForEach(sides.filter { !$0.total.topLevel.isEmpty }, id: \.title) { side in
            Card {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("\(side.title) in \(month.monthName)").font(.headline)
                        Spacer()
                        Text(money(side.total.total, currency)).font(.headline).monospacedDigit()
                    }
                    ForEach(side.total.topLevel) { line in
                        HStack(spacing: 10) {
                            Badge(symbol: Icons.symbol(line.category.icon), color: Color(hex: line.category.colorHex), size: 22)
                            Button(line.category.name) { show(line.category, side.flow) }.buttonStyle(.plain).help("Show these transactions")
                            Spacer()
                            Text(String(format: "%.0f%%", line.weight)).foregroundStyle(.secondary).monospacedDigit()
                            Text(money(line.total, currency)).monospacedDigit().frame(minWidth: 110, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private var lastBudget: Budget? {
        snapshot.book.budgets.all.filter { $0.month < month && $0.spending != nil }.max { $0.month < $1.month }
    }

    private func summary(_ report: BudgetReport) -> some View {
        let spent = report.groups.map(\.parent).filter { $0.actual > 0 } + (report.uncategorized.actual > 0 ? [report.uncategorized] : [])
        var slices = spent.map { (id: $0.id, value: $0.actual.double, color: Color(hex: $0.category.colorHex)) }
        if report.availableToSpend > 0 { slices.append((id: "left", value: report.availableToSpend.double, color: Color.secondary.opacity(0.2))) }
        return Card {
            HStack(spacing: 32) {
                ZStack {
                    DonutChart(slices: slices)
                    VStack(spacing: 2) {
                        Text("Spent").font(.callout).foregroundStyle(.secondary)
                        Text(money(report.actualSpending, currency)).font(.title2.weight(.semibold)).monospacedDigit()
                        Text("of \(money(report.budgeted, currency))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .frame(width: 210, height: 210)
                VStack(alignment: .leading, spacing: 16) {
                    progress(report.availableToSpend >= 0 ? "Left to spend" : "Over budget", abs(report.availableToSpend), report.percentSpent,
                             report.availableToSpend >= 0 ? .gain : .loss)
                    let expected = report.budget.expectedIncome ?? 0
                    progress(report.remainingIncome > 0 ? "Income still expected" : "Income above plan", abs(report.remainingIncome),
                             expected > 0 ? (report.actualIncome / expected * 100).double : 0, .gain)
                    if report.availableToAllocate < 0 {
                        Label("Categories add up to \(money(-report.availableToAllocate, currency)) more than the budget.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.loss)
                    } else {
                        Text("\(money(report.availableToAllocate, currency)) not assigned to a category").foregroundStyle(.secondary)
                    }
                    Button("Edit Totals…") { asksForTotals = true }
                }
            }
        }
    }

    private func progress(_ title: String, _ amount: Decimal, _ percent: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                Text(money(amount, currency)).fontWeight(.medium).monospacedDigit()
            }
            BudgetBar(percent: percent, color: color)
        }
    }

    private func categories(_ report: BudgetReport) -> some View {
        Card {
            VStack(spacing: 0) {
                HStack {
                    Text("Categories").font(.headline)
                    Spacer()
                    Text("Budget").frame(width: 110, alignment: .trailing)
                    Text("Left").frame(width: 110, alignment: .trailing)
                }
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
                ForEach(report.groups) { group in
                    Divider()
                    row(group.parent, isChild: false)
                    ForEach(group.children) { row($0, isChild: true) }
                }
                Divider()
                row(report.uncategorized, isChild: false)
            }
        }
    }

    private func row(_ line: BudgetReport.Line, isChild: Bool) -> some View {
        let color = Color(hex: line.category.colorHex)
        return HStack(spacing: 12) {
            if !isChild { Badge(symbol: Icons.symbol(line.category.icon), color: color) }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Button(line.category.name) { show(line.category) }.buttonStyle(.plain).fontWeight(isChild ? .regular : .medium)
                        .help("Show these transactions")
                    Spacer()
                    Text("\(money(line.actual, currency)) spent, usually \(money(line.median, currency))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .help("\(money(line.average, currency)) a month on average")
                }
                BudgetBar(percent: line.percentSpent, color: line.available < 0 ? .loss : color)
            }
            Group {
                if line.id == Category.uncategorizedID {
                    Text(money(line.budgeted, currency)).monospacedDigit()
                } else {
                    CommitField("Budget", value: AmountField.display(line.budgeted)) { text in
                        guard let amount = text.isEmpty ? 0 : AmountField.parse(text) else {
                            model.errorMessage = "\"\(text)\" is not a number."
                            return
                        }
                        model.perform("Budget \(line.category.name)") { $0.allocate(amount, to: line.id, month: month) }
                    }
                    .id("\(month) \(line.id)")
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                }
            }
            .frame(width: 110, alignment: .trailing)
            Text(money(line.available, currency))
                .monospacedDigit()
                .foregroundStyle(line.available < 0 ? Color.loss : Color.primary)
                .frame(width: 98, alignment: .trailing)
        }
        .padding(.leading, isChild ? 40 : 0)
        .padding(.vertical, 8)
    }

    private func show(_ category: Category, _ flow: Category.Flow = .expense) {
        var filter = TransactionFilter()
        filter.categoryIDs = Set([category.id] + snapshot.book.categories.all.filter { $0.parentID == category.id }.map(\.id))
        // Loan payments are spending here, and transfers in the list.
        filter.types = flow == .income ? [.income] : [.expense, .transfer]
        filter.start = month
        filter.end = month.endOfMonth
        model.filter = filter
        model.section = .transactions
    }
}

private struct BudgetBar: View {
    let percent: Double
    let color: Color
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(color).frame(width: proxy.size.width * min(max(percent, 0), 100) / 100)
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("\(Int(percent.rounded())) percent")
    }
}

private struct BudgetForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let report: BudgetReport
    let currency: String
    @State private var spending: Decimal?
    @State private var income: Decimal?

    init(report: BudgetReport, currency: String) {
        self.report = report
        self.currency = currency
        _spending = State(initialValue: report.budget.spending)
        _income = State(initialValue: report.budget.expectedIncome)
    }

    var body: some View {
        SheetFrame(title: "Budget for \(report.budget.month.monthName)", action: "Save", canSubmit: (spending ?? 0) > 0 && (income ?? 0) >= 0, submit: {
            let saved = model.perform("Edit Budget") { book in
                var budget = report.budget
                budget.spending = spending
                budget.expectedIncome = income
                book.budgets.put(budget)
            }
            if saved { dismiss() }
        }) {
            Form {
                AmountField("Spending (\(currency))", value: $spending)
                AmountField("Expected income (\(currency))", value: $income)
                Button("Use My Usual Month: \(money(report.medianSpending, currency)) out, \(money(report.medianIncome, currency)) in") {
                    spending = report.medianSpending.rounded(0)
                    income = report.medianIncome.rounded(0)
                }
                .disabled(report.medianSpending == 0 && report.medianIncome == 0)
            }
            .formStyle(.grouped)
        }
    }
}
