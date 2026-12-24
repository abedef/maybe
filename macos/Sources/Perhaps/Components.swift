import LedgerCore
import SwiftUI

typealias Category = LedgerCore.Category
typealias Entry = LedgerCore.Entry

extension Color {
    init(hex: String) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x737373
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    static let gain = Color(hex: "#12B76A")
    static let loss = Color(hex: "#F04438")

    var hexText: String {
        let color = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02x%02x%02x", Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()),
                      Int((color.blueComponent * 255).rounded()))
    }
}

/// SF Symbols standing in for the Lucide icons the Rails app stores by name.
enum Icons {
    static let symbols: [String: String] = [
        "bus": "bus", "circle-dollar-sign": "dollarsign.circle", "ambulance": "cross.case", "apple": "carrot", "award": "rosette",
        "baby": "figure.and.child.holdinghands", "battery": "battery.75percent", "lightbulb": "lightbulb", "bed-single": "bed.double", "beer": "mug", "bluetooth": "dot.radiowaves.left.and.right",
        "book": "book", "briefcase": "briefcase", "building": "building.2", "credit-card": "creditcard", "camera": "camera", "utensils": "fork.knife",
        "cooking-pot": "frying.pan", "cookie": "cup.and.saucer", "dices": "dice", "drama": "theatermasks", "dog": "pawprint", "drill": "wrench.and.screwdriver",
        "drum": "music.note", "dumbbell": "dumbbell", "gamepad-2": "gamecontroller", "graduation-cap": "graduationcap", "house": "house",
        "hand-helping": "gift", "ice-cream-cone": "birthday.cake", "phone": "phone", "piggy-bank": "banknote", "pill": "pills", "pizza": "takeoutbag.and.cup.and.straw",
        "plane": "airplane", "printer": "printer", "puzzle": "puzzlepiece", "ribbon": "bookmark", "shopping-cart": "cart", "shield-plus": "shield",
        "ticket": "ticket", "trees": "tree", "shapes": "square.on.circle", "circle-dashed": "circle.dashed",
    ]
    static func symbol(_ name: String) -> String { symbols[name] ?? "tag" }
}

extension AccountKind {
    var symbol: String {
        switch self {
        case .depository: return "building.columns"
        case .investment: return "chart.line.uptrend.xyaxis"
        case .crypto: return "bitcoinsign.circle"
        case .property: return "house"
        case .vehicle: return "car"
        case .otherAsset: return "plus.circle"
        case .creditCard: return "creditcard"
        case .loan: return "percent"
        case .otherLiability: return "minus.circle"
        }
    }
    var color: Color { Color(hex: colorHex) }
}

extension Day {
    var medium: String { date.formatted(.dateTime.month(.abbreviated).day().year()) }
    var heading: String { date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()) }
    var monthName: String { date.formatted(.dateTime.month(.wide).year()) }
}

func money(_ amount: Decimal, _ currency: String) -> String { MoneyFormat.string(amount, currency) }
func unitPrice(_ price: Decimal, _ currency: String) -> String { MoneyFormat.price(price, currency) }

/// A symbol on a tinted disc.
struct Badge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

struct CategoryLabel: View {
    let category: Category
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: Icons.symbol(category.icon)).font(.caption2)
            Text(category.name).lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(Color(hex: category.colorHex))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color(hex: category.colorHex).opacity(0.12), in: Capsule())
    }
}

struct TrendLabel: View {
    let trend: Trend
    let currency: String
    var comparison: String?

    var body: some View {
        HStack(spacing: 4) {
            if trend.direction != .flat { Image(systemName: trend.direction == .up ? "arrow.up" : "arrow.down").font(.caption.weight(.bold)) }
            Text("\(money(trend.value, currency)) (\(trend.percentText))").monospacedDigit()
            if let comparison { Text(comparison).foregroundStyle(.secondary) }
        }
        .font(.callout)
        .foregroundStyle(trend.isGood.map { $0 ? Color.gain : Color.loss } ?? Color.secondary)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
    }
}

/// A section footer. Grouped forms on macOS push plain footer text to the trailing edge.
struct FormNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
    }
}

struct PeriodPicker: View {
    @Binding var period: Period
    var body: some View {
        Picker("Period", selection: $period) {
            ForEach(Period.allCases) { Text($0.label).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// Reports a number on every keystroke, so a default button works while the field still has focus.
struct AmountField: View {
    let title: String
    @Binding var value: Decimal?
    @State private var text = ""

    init(_ title: String, value: Binding<Decimal?>) {
        self.title = title
        _value = value
        _text = State(initialValue: value.wrappedValue.map(AmountField.display) ?? "")
    }

    static func display(_ value: Decimal) -> String { value.plain.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".") }

    static func parse(_ text: String) -> Decimal? {
        let locale = Locale.current
        let cleaned = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: locale.groupingSeparator ?? ",", with: "")
            .replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        return Decimal(plain: cleaned)
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text(verbatim: "0"))
            .monospacedDigit()
            .foregroundStyle(text.isEmpty || value != nil ? Color.primary : Color.loss)
            .onChange(of: text) { value = AmountField.parse(text) }
            .onChange(of: value) { if AmountField.parse(text) != value { text = value.map(AmountField.display) ?? "" } }
    }
}

struct DayPicker: View {
    let title: String
    @Binding var day: Day
    init(_ title: String, day: Binding<Day>) {
        self.title = title
        _day = day
    }
    var body: some View {
        DatePicker(title, selection: Binding(get: { day.date }, set: { day = Day($0) }), displayedComponents: .date)
    }
}

/// Edits a copy and hands it over on Return or when focus leaves, so each edit is one undo step.
struct CommitField: View {
    let title: String
    let value: String
    var axis: Axis = .horizontal
    let commit: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(_ title: String, value: String, axis: Axis = .horizontal, commit: @escaping (String) -> Void) {
        self.title = title
        self.value = value
        self.axis = axis
        self.commit = commit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField(title, text: $text, axis: axis)
            .focused($focused)
            .onSubmit(send)
            .onChange(of: focused) { if !focused { send() } }
            .onChange(of: value) { text = value }
            .onDisappear(perform: send)
    }

    private func send() { if text != value { commit(text) } }
}

struct CategoryPicker: View {
    /// Picking it makes a category instead.
    private static let newCategory = "new"

    let book: Book
    let flow: Category.Flow
    @Binding var selection: String?
    @State private var adding: Category?

    /// `flow` is what a category added from here will be for.
    init(book: Book, flow: Category.Flow, selection: Binding<String?>) {
        self.book = book
        self.flow = flow
        _selection = selection
    }

    var body: some View {
        Picker("Category", selection: Binding(get: { selection }, set: { id in
            if id == CategoryPicker.newCategory { adding = .new(in: book, flow: flow) } else { selection = id }
        })) {
            Text("Uncategorized").tag(String?.none)
            Text("New Category…").tag(Optional(CategoryPicker.newCategory))
            Divider()
            ForEach(book.categoryTree) { category in
                Text((category.parentID == nil ? "" : "    ") + category.name).tag(Optional(category.id))
            }
        }
        .sheet(item: $adding) { category in CategoryForm(book: book, category: category) { selection = category.id } }
    }
}

struct TagMenu: View {
    let book: Book
    @Binding var selection: [String]

    var body: some View {
        LabeledContent("Tags") {
            Menu(selection.isEmpty ? "None" : selection.compactMap { book.tags[$0]?.name }.joined(separator: ", ")) {
                ForEach(book.sortedTags) { tag in
                    Toggle(tag.name, isOn: Binding(get: { selection.contains(tag.id) }, set: { on in
                        selection = selection.filter { $0 != tag.id } + (on ? [tag.id] : [])
                    }))
                }
                if book.tags.isEmpty { Text("Add tags in Settings") }
            }
            .fixedSize()
        }
    }
}

struct CurrencyPicker: View {
    let title: String
    @Binding var code: String
    init(_ title: String = "Currency", code: Binding<String>) {
        self.title = title
        _code = code
    }
    var body: some View {
        Picker(title, selection: $code) {
            ForEach(Currency.all) { Text("\($0.code)  \($0.name)").tag($0.code) }
        }
    }
}

/// The frame every sheet shares: a title, a form, and Cancel next to the default button.
struct SheetFrame<Content: View>: View {
    let title: String
    let action: String
    var canSubmit = true
    var width: CGFloat = 440
    let submit: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title3.weight(.semibold)).padding([.horizontal, .top], 20)
            content
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action, action: submit).keyboardShortcut(.defaultAction).disabled(!canSubmit)
            }
            .padding(20)
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
    }
}
