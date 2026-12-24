import Foundation

extension Rule.Field {
    public var label: String {
        switch self {
        case .name: return "Name"
        case .amount: return "Amount"
        case .merchant: return "Merchant"
        }
    }

    public var operators: [Rule.Operator] {
        switch self {
        case .name: return [.contains, .equal]
        case .amount: return [.greater, .greaterOrEqual, .less, .lessOrEqual, .equal]
        case .merchant: return [.equal]
        }
    }
}

extension Rule.ActionKind {
    public var label: String {
        switch self {
        case .setCategory: return "Set category"
        case .setTags: return "Set tag"
        case .setMerchant: return "Set merchant"
        case .setName: return "Set name"
        }
    }

    var field: LockableField {
        switch self {
        case .setCategory: return .category
        case .setTags: return .tags
        case .setMerchant: return .merchant
        case .setName: return .name
        }
    }
}

extension Rule.Condition {
    /// Amounts are compared without their sign. Names compare without regard to case for "contains" only.
    func matches(_ entry: Entry, _ info: TransactionInfo) -> Bool {
        switch field {
        case .name:
            return op == .contains ? entry.name.range(of: value, options: .caseInsensitive) != nil : entry.name == value
        case .merchant:
            return info.merchantID == value
        case .amount:
            guard let wanted = Decimal(plain: value) else { return false }
            let amount = abs(entry.amount)
            switch op {
            case .greater: return amount > wanted
            case .greaterOrEqual: return amount >= wanted
            case .less: return amount < wanted
            case .lessOrEqual: return amount <= wanted
            case .equal: return amount == wanted
            case .contains: return false
            }
        }
    }
}

extension Rule {
    func matches(_ entry: Entry) -> Bool {
        guard let info = entry.transaction, effectiveDate.map({ entry.date >= $0 }) ?? true else { return false }
        return groups.allSatisfy { group in
            guard !group.conditions.isEmpty else { return true }
            return group.matchAny
                ? group.conditions.contains { $0.matches(entry, info) }
                : group.conditions.allSatisfy { $0.matches(entry, info) }
        }
    }
}

extension Book {
    public mutating func saveRule(_ rule: Rule) throws {
        guard !rule.actions.isEmpty else { throw LedgerError("A rule needs at least one action.") }
        guard Set(rule.actions.map(\.kind)).count == rule.actions.count else { throw LedgerError("A rule can't have the same action twice.") }
        for action in rule.actions {
            let exists: Bool
            switch action.kind {
            case .setCategory: exists = categories[action.value] != nil
            case .setTags: exists = tags[action.value] != nil
            case .setMerchant: exists = merchants[action.value] != nil
            case .setName: exists = !action.value.trimmingCharacters(in: .whitespaces).isEmpty
            }
            guard exists else { throw LedgerError("Fill in the value for \"\(action.kind.label)\".") }
        }
        for condition in rule.groups.flatMap(\.conditions) {
            guard !condition.value.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw LedgerError("Fill in the value for the \(condition.field.label.lowercased()) condition.")
            }
            guard condition.field != .amount || Decimal(plain: condition.value) != nil else {
                throw LedgerError("\"\(condition.value)\" is not a number.")
            }
        }
        var rule = rule
        rule.groups.removeAll { $0.conditions.isEmpty }
        rules.put(rule)
    }

    public func matchCount(_ rule: Rule) -> Int {
        entries.all.reduce(0) { $0 + (isVisible($1) && rule.matches($1) ? 1 : 0) }
    }

    /// Applies one rule and returns how many transactions changed. Fields the user edited are
    /// left alone unless `overwriteEdits` is set. `only` limits it to some entries.
    @discardableResult
    public mutating func apply(_ rule: Rule, only: Set<String>? = nil, overwriteEdits: Bool = false) -> Int {
        var changed = 0
        for original in Array(entries.all) {
            if let only, !only.contains(original.id) { continue }
            guard isVisible(original), rule.matches(original) else { continue }
            var entry = original
            for action in rule.actions where overwriteEdits || !original.locked.contains(action.kind.field) {
                guard var info = entry.transaction else { continue }
                switch action.kind {
                case .setCategory: if categories[action.value] != nil { info.categoryID = action.value }
                case .setTags: if tags[action.value] != nil { info.tagIDs = [action.value] }
                case .setMerchant: if merchants[action.value] != nil { info.merchantID = action.value }
                case .setName: if !action.value.isEmpty { entry.name = action.value }
                }
                entry.transaction = info
            }
            if entry != original {
                entries.put(entry)
                changed += 1
            }
        }
        return changed
    }

    /// Runs every active rule, oldest first, so later rules win.
    @discardableResult
    public mutating func applyActiveRules(only: Set<String>? = nil) -> Int {
        sortedRules.filter(\.isActive).reduce(0) { $0 + apply($1, only: only) }
    }
}
