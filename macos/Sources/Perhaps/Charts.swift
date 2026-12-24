import Charts
import LedgerCore
import SwiftUI

/// Value over time, with the value under the pointer shown.
struct ValueChart: View {
    let points: [Snapshot.Point]
    let currency: String
    var upIsGood = true
    @State private var hovered: Date?

    var body: some View {
        let values = points.map(\.value.double)
        let low = values.min() ?? 0, high = values.max() ?? 0
        let room = max((high - low) * 0.12, max(abs(high), 1) * 0.005)
        let trend = Trend(current: points.last?.value ?? 0, previous: points.first?.value ?? 0, upIsGood: upIsGood)
        let color = trend.isGood.map { $0 ? Color.gain : Color.loss } ?? Color.gray
        let selected = hovered.flatMap { date in points.min { abs($0.day.date.timeIntervalSince(date)) < abs($1.day.date.timeIntervalSince(date)) } }

        Chart {
            ForEach(points) { point in
                AreaMark(x: .value("Date", point.day.date), yStart: .value("Base", low - room), yEnd: .value("Value", point.value.double))
                    .foregroundStyle(.linearGradient(colors: [color.opacity(0.22), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Date", point.day.date), y: .value("Value", point.value.double))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let selected {
                RuleMark(x: .value("Date", selected.day.date))
                    .foregroundStyle(.secondary.opacity(0.4))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selected.day.medium).font(.caption).foregroundStyle(.secondary)
                            Text(money(selected.value, currency)).font(.callout.weight(.semibold)).monospacedDigit()
                        }
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                PointMark(x: .value("Date", selected.day.date), y: .value("Value", selected.value.double)).foregroundStyle(color)
            }
        }
        .chartYScale(domain: (low - room)...(high + room))
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(.separator.opacity(0.5))
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(ValueChart.short(number, currency)) }
                }
            }
        }
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { _ in AxisValueLabel(format: labelFormat) } }
        .chartXSelection(value: $hovered)
        .accessibilityLabel("Chart from \(money(points.first?.value ?? 0, currency)) to \(money(points.last?.value ?? 0, currency))")
    }

    private var labelFormat: Date.FormatStyle {
        guard let first = points.first?.day, let last = points.last?.day, last - first > 366 else { return .dateTime.month(.abbreviated).day() }
        return .dateTime.month(.abbreviated).year()
    }

    static func short(_ value: Double, _ code: String) -> String {
        let symbol = Currency.find(code)?.displaySymbol ?? ""
        return (value < 0 ? "-" : "") + symbol + abs(value).formatted(.number.notation(.compactName).precision(.significantDigits(1...4)))
    }
}

/// Where the period's money came from and where it went.
struct CashFlowChart: View {
    struct Node: Identifiable {
        let id: String
        let name: String
        let value: Double
        let label: String
        let color: Color
    }

    let income: [Node]
    let spending: [Node]
    let totalLabel: String

    init(snapshot: Snapshot, span: DaySpan) {
        let statement = snapshot.incomeStatement
        let currency = snapshot.book.currency
        let into = statement.total(.income, in: span), out = statement.total(.expense, in: span)
        func nodes(_ total: IncomeStatement.PeriodTotal, _ prefix: String) -> [Node] {
            total.topLevel.map {
                Node(id: prefix + $0.id, name: $0.category.name, value: $0.total.double,
                     label: "\(MoneyFormat.string($0.total, currency, precision: 0)) · \(String(format: "%.0f%%", $0.weight))", color: Color(hex: $0.category.colorHex))
            }
        }
        var left = nodes(into, "in-"), right = nodes(out, "out-")
        let surplus = into.total - out.total
        if surplus > 0 {
            right.append(Node(id: "surplus", name: "Surplus", value: surplus.double, label: MoneyFormat.string(surplus, currency, precision: 0), color: .gain))
        } else if surplus < 0 {
            left.append(Node(id: "shortfall", name: "From savings", value: -surplus.double, label: MoneyFormat.string(-surplus, currency, precision: 0), color: .loss))
        }
        income = left
        spending = right
        totalLabel = MoneyFormat.string(max(into.total, out.total), currency, precision: 0)
    }

    var isEmpty: Bool { income.isEmpty && spending.isEmpty }

    /// Tall enough for a two-line label beside every node.
    var height: CGFloat { max(260, CGFloat(max(income.count, spending.count)) * 38 + 20) }

    var body: some View {
        Canvas { context, size in
            let bar: CGFloat = 10, gap: CGFloat = 14, labelWidth: CGFloat = 160
            let total = income.reduce(0) { $0 + $1.value }
            guard total > 0 else { return }
            let slots = CGFloat(max(income.count, spending.count))
            let scale = max(size.height - gap * (slots - 1) - slots * 18, 40) / total

            func place(_ nodes: [Node]) -> [(node: Node, y: CGFloat, height: CGFloat, slot: CGFloat)] {
                let slotsNeeded = nodes.map { max($0.value * scale, 24) }
                let used = slotsNeeded.reduce(0, +)
                let space = nodes.count > 1 ? min((size.height - used) / CGFloat(nodes.count - 1), 40) : 0
                var y = (size.height - used - space * CGFloat(nodes.count - 1)) / 2
                return zip(nodes, slotsNeeded).map { node, slot in
                    defer { y += slot + space }
                    let height = max(node.value * scale, 2)
                    return (node, y + (slot - height) / 2, height, slot)
                }
            }

            let leftX = labelWidth, rightX = size.width - labelWidth - bar, middleX = (size.width - bar) / 2
            let middleHeight = total * scale, middleY = (size.height - middleHeight) / 2

            func ribbon(from: (x: CGFloat, y: CGFloat), to: (x: CGFloat, y: CGFloat), height: CGFloat, colors: [Color]) {
                let bend = (from.x + to.x) / 2
                var path = Path()
                path.move(to: CGPoint(x: from.x, y: from.y))
                path.addCurve(to: CGPoint(x: to.x, y: to.y), control1: CGPoint(x: bend, y: from.y), control2: CGPoint(x: bend, y: to.y))
                path.addLine(to: CGPoint(x: to.x, y: to.y + height))
                path.addCurve(to: CGPoint(x: from.x, y: from.y + height), control1: CGPoint(x: bend, y: to.y + height), control2: CGPoint(x: bend, y: from.y + height))
                path.closeSubpath()
                context.fill(path, with: .linearGradient(Gradient(colors: colors.map { $0.opacity(0.28) }), startPoint: CGPoint(x: from.x, y: 0), endPoint: CGPoint(x: to.x, y: 0)))
            }
            func block(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, _ color: Color) {
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: bar, height: height), cornerRadius: min(3, height / 2)), with: .color(color))
            }
            func label(_ node: Node, _ point: CGPoint, _ anchor: UnitPoint) {
                let text = Text(node.name).font(.callout.weight(.medium)) + Text("\n" + node.label).font(.caption).foregroundStyle(.secondary)
                let resolved = context.resolve(text)
                let measured = resolved.measure(in: CGSize(width: labelWidth - 12, height: 40))
                let x = anchor == .trailing ? point.x - measured.width : point.x
                context.draw(resolved, in: CGRect(x: x, y: point.y - measured.height / 2, width: measured.width, height: measured.height))
            }

            var y = middleY
            for item in place(income) {
                ribbon(from: (leftX + bar, item.y), to: (middleX, y), height: item.height, colors: [item.node.color, .gain])
                block(leftX, item.y, item.height, item.node.color)
                label(item.node, CGPoint(x: leftX - 8, y: item.y + item.height / 2), .trailing)
                y += item.node.value * scale
            }
            y = middleY
            for item in place(spending) {
                ribbon(from: (middleX + bar, y), to: (rightX, item.y), height: item.height, colors: [.gain, item.node.color])
                block(rightX, item.y, item.height, item.node.color)
                label(item.node, CGPoint(x: rightX + bar + 8, y: item.y + item.height / 2), .leading)
                y += item.node.value * scale
            }
            block(middleX, middleY, middleHeight, .gain)
            context.draw(Text("Cash Flow  \(totalLabel)").font(.callout.weight(.semibold)), at: CGPoint(x: middleX + bar / 2, y: max(middleY - 10, 8)))
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel((income + spending).map { "\($0.name) \($0.label)" }.joined(separator: ", "))
    }
}

struct DonutChart: View {
    let slices: [(id: String, value: Double, color: Color)]
    var body: some View {
        Chart(slices, id: \.id) { slice in
            SectorMark(angle: .value("Amount", slice.value), innerRadius: .ratio(0.82), angularInset: 1.5)
                .cornerRadius(3)
                .foregroundStyle(slice.color)
        }
        .chartLegend(.hidden)
    }
}
