import Foundation

/// An invented household with two years of history, the same every time for a given day.
public enum DemoData {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func cents(_ range: ClosedRange<Int>) -> Decimal { Decimal(Int.random(in: range, using: &self)) / 100 }
        mutating func chance(_ percent: Int) -> Bool { Int.random(in: 1...100, using: &self) <= percent }
    }

    public static func book(today: Day = .today) throws -> Book {
        var random = Random(state: 42)
        var book = Book(currency: "USD")
        for category in Category.defaults() { book.categories.put(category) }
        func id(_ name: String) -> String { book.categories.all.first { $0.name == name }!.id }
        for (name, icon) in [("Groceries", "shopping-cart"), ("Restaurants", "utensils"), ("Coffee", "cookie")] {
            try book.saveCategory(Category(name: name, icon: icon, parentID: id("Food & Drink")))
        }
        let start = today.adding(years: -2).startOfMonth
        func account(_ name: String, _ kind: AccountKind, _ subtype: String? = nil, _ balance: Decimal, currency: String = "USD",
                     details: [DetailField: String] = [:]) throws -> Account {
            var account = Account(name: name, kind: kind, subtype: subtype, currency: currency)
            for (field, value) in details { account[field] = value }
            return try book.addAccount(account, openingBalance: balance, openingDate: start - 1, today: today)
        }
        let checking = try account("Everyday Checking", .depository, "checking", 6200)
        let savings = try account("Emergency Fund", .depository, "savings", 14500)
        let euro = try account("Lisbon Account", .depository, "checking", 4200, currency: "EUR")
        let card = try account("Travel Card", .creditCard, "credit_card", 640, details: [.apr: "21.9", .availableCredit: "9000"])
        let broker = try account("Index Portfolio", .investment, "brokerage", 9000)
        let crypto = try account("Cold Wallet", .crypto, nil, 2500)
        let house = try account("Maple Street House", .property, "single_family_home", 412_000, details: [.yearBuilt: "1987", .area: "1840", .areaUnit: "sqft"])
        let car = try account("Hatchback", .vehicle, nil, 19_500, details: [.make: "Mazda", .model: "3", .year: "2021"])
        let mortgage = try account("Mortgage", .loan, "mortgage", 318_000, details: [.interestRate: "4.25", .rateType: "fixed", .termMonths: "360"])

        for day in Day.days(from: start - 7, through: today) where day.number % 7 != 2 && day.number % 7 != 3 {
            let wave = Decimal(string: String(format: "%.4f", 1.08 + 0.03 * sin(Double(day.number) / 60)))!
            book.rates.put(ExchangeRate(from: "EUR", to: "USD", date: day, rate: wave))
        }

        var clock = 1_000_000.0
        func add(_ account: Account, _ day: Day, _ name: String, _ amount: Decimal, _ category: String? = nil, tags: [String] = []) {
            guard day <= today else { return }
            clock += 1
            book.entries.put(Entry(accountID: account.id, date: day, name: name, amount: amount, currency: account.currency, createdAt: clock,
                                   payload: .transaction(TransactionInfo(categoryID: category.map(id), tagIDs: tags))))
        }
        let vacation = Tag(name: "Vacation", colorHex: "#61c9ea")
        let shared = Tag(name: "Shared", colorHex: "#4da568")
        book.tags.put(vacation)
        book.tags.put(shared)

        let grocers = ["Harvest Market", "Corner Grocer", "Green Basket"]
        let restaurants = ["Noodle House", "Taqueria Sol", "The Brass Fork", "Pizzeria Nove"]
        let shops = ["Paper & Pine", "Northside Outfitters", "Hardware Depot", "Page One Books"]
        let stock = try book.security(ticker: "WRLD"), bonds = try book.security(ticker: "BNDX"), coin = try book.security(ticker: "BTC")
        book.securities.update(stock.id) { $0.name = "World Stock Index" }
        book.securities.update(bonds.id) { $0.name = "Global Bond Index" }
        book.securities.update(coin.id) { $0.name = "Bitcoin" }
        func price(_ base: Double, _ growth: Double, _ swing: Double, _ day: Day) -> Decimal {
            let t = Double(day - start)
            return Decimal(string: String(format: "%.2f", base * (1 + growth * t / 365) * (1 + swing * sin(t / 23) + swing / 2 * sin(t / 7))))!
        }
        for day in Day.days(from: start, through: today) {
            book.prices.put(SecurityPrice(securityID: stock.id, date: day, price: price(98, 0.11, 0.025, day), currency: "USD"))
            book.prices.put(SecurityPrice(securityID: bonds.id, date: day, price: price(49, 0.03, 0.006, day), currency: "USD"))
            book.prices.put(SecurityPrice(securityID: coin.id, date: day, price: price(42_000, 0.35, 0.08, day), currency: "USD"))
        }
        try book.addTrade(accountID: crypto.id, ticker: "BTC", isSale: false, quantity: Decimal(string: "0.045")!, price: price(42_000, 0.35, 0.08, start + 10), date: start + 10, today: today)

        var month = start
        while month <= today {
            add(checking, month, "Bluewater Design payroll", -3150, "Income")
            add(checking, month + 14, "Bluewater Design payroll", -3150, "Income")
            if random.chance(35) { add(checking, month + 19, "Freelance project", -random.cents(30_000...140_000), "Income") }
            add(checking, month + 1, "Mortgage payment", 1564)
            add(mortgage, month + 1, "Mortgage payment", -1564)
            add(checking, month + 4, "City Power & Water", random.cents(9_000...21_000), "Rent & Utilities", tags: [shared.id])
            add(checking, month + 6, "Fiber Internet", 65, "Rent & Utilities", tags: [shared.id])
            add(card, month + 8, "Streamly subscription", Decimal(string: "15.99")!, "Entertainment")
            add(card, month + 9, "Gym membership", 45, "Personal Care")
            for week in 0..<4 {
                let day = month + week * 7
                add(card, day + 2, grocers.randomElement(using: &random)!, random.cents(5_500...16_000), "Groceries")
                if random.chance(80) { add(card, day + 5, restaurants.randomElement(using: &random)!, random.cents(2_200...9_500), "Restaurants") }
                if random.chance(70) { add(card, day + 3, "Third Wave Coffee", random.cents(450...1_400), "Coffee") }
                if random.chance(40) { add(card, day + 6, shops.randomElement(using: &random)!, random.cents(1_800...14_000), "Shopping") }
                if random.chance(50) { add(card, day + 4, "Fuel stop", random.cents(3_200...6_100), "Transportation") }
            }
            if random.chance(30) { add(checking, month + 12, "Riverside Dental", random.cents(6_000...24_000), "Healthcare") }
            if random.chance(25) { add(checking, month + 21, "Home repairs", random.cents(12_000...60_000), "Home Improvement") }
            if [4, 9].contains(month.month) {
                add(card, month + 10, "Flight to Lisbon", random.cents(48_000...72_000), "Travel", tags: [vacation.id])
                add(euro, month + 13, "Hotel Alfama", random.cents(38_000...52_000), "Travel", tags: [vacation.id])
                add(euro, month + 15, "Mercado da Ribeira", random.cents(3_000...7_500), "Restaurants", tags: [vacation.id])
            }
            add(checking, month + 24, "Card payment", 900)
            add(card, month + 25, "Payment received", -900)
            add(checking, month + 16, "To savings", 400)
            add(savings, month + 16, "From checking", -400)
            add(savings, month.endOfMonth, "Interest", -random.cents(3_500...6_500), "Income")
            add(checking, month + 17, "To index portfolio", 700)
            add(broker, month + 17, "Deposit", -700)
            if month + 18 <= today {
                try book.addTrade(accountID: broker.id, ticker: "WRLD", isSale: false, quantity: 5, price: price(98, 0.11, 0.025, month + 18), date: month + 18, today: today)
                if month.month % 3 == 0 {
                    try book.addTrade(accountID: broker.id, ticker: "BNDX", isSale: false, quantity: 6, price: price(49, 0.03, 0.006, month + 18), date: month + 18, today: today)
                }
            }
            month = month.adding(months: 1)
        }
        try book.reconcile(accountID: house.id, balance: 428_000, date: today.adding(months: -14))
        try book.reconcile(accountID: house.id, balance: 441_500, date: today.adding(months: -3))
        try book.reconcile(accountID: car.id, balance: 16_200, date: today.adding(months: -8))

        try book.saveRule(Rule(name: "Loan payments", groups: [.init(conditions: [.init(field: .name, op: .contains, value: "mortgage payment"),
                                                                                    .init(field: .amount, op: .greater, value: "1000")])],
                               actions: [.init(kind: .setCategory, value: id("Loan Payments"))]))
        book.applyActiveRules()
        book.autoMatchTransfers(rates: RateTable(book.rates.all))

        for offset in 0...2 {
            var budget = Budget(month: today.adding(months: -offset), currency: "USD", spending: 4600, expectedIncome: 6800)
            budget.allocations = [id("Loan Payments"): 1564, id("Food & Drink"): 900, id("Groceries"): 480, id("Restaurants"): 300, id("Coffee"): 40,
                                  id("Rent & Utilities"): 260, id("Shopping"): 250, id("Transportation"): 180, id("Entertainment"): 60,
                                  id("Personal Care"): 80, id("Healthcare"): 150, id("Travel"): 400]
            book.budgets.put(budget)
        }
        return book
    }
}
