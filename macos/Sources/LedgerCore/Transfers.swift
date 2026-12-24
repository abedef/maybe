import Foundation

extension Book {
    public struct TransferCandidate: Hashable, Sendable {
        public let inflowID: String
        public let outflowID: String
        public let daysApart: Int
    }

    static let transferWindow = 4

    /// Pairs of unlinked transactions in different active accounts, at most four days apart, with opposite
    /// amounts. Amounts in different currencies must agree within 5% at the exchange rate of the outflow's day.
    /// Closest dates come first.
    public func transferCandidates(rates: RateTable, for entryID: String? = nil, includeRejected: Bool = false) -> [TransferCandidate] {
        let linked = Set(transfers.all.flatMap { [$0.inflowID, $0.outflowID] })
        let open = entries.all.filter { $0.transaction != nil && $0.amount != 0 && !linked.contains($0.id) && isVisible($0) }
        let outflows = Dictionary(grouping: open.filter { $0.amount > 0 }, by: \.date)

        var found: [(candidate: TransferCandidate, order: (Int, Double, Double, String))] = []
        for inflow in open where inflow.amount < 0 {
            for offset in -Book.transferWindow...Book.transferWindow {
                for outflow in outflows[inflow.date + offset] ?? [] where outflow.accountID != inflow.accountID {
                    if let entryID, inflow.id != entryID && outflow.id != entryID { continue }
                    guard amountsMatch(inflow: inflow, outflow: outflow, rates: rates) else { continue }
                    let candidate = TransferCandidate(inflowID: inflow.id, outflowID: outflow.id, daysApart: abs(offset))
                    if !includeRejected && rejectedTransfers[RejectedTransfer(inflowID: inflow.id, outflowID: outflow.id).id] != nil { continue }
                    found.append((candidate, (abs(offset), inflow.createdAt, outflow.createdAt, inflow.id + outflow.id)))
                }
            }
        }
        return found.sorted { $0.order < $1.order }.map { $0.candidate }
    }

    private func amountsMatch(inflow: Entry, outflow: Entry, rates: RateTable) -> Bool {
        if inflow.currency == outflow.currency { return inflow.amount == -outflow.amount }
        guard let rate = rates.rate(from: outflow.currency, to: inflow.currency, on: outflow.date) else { return false }
        let expected = outflow.amount * rate
        guard expected != 0 else { return false }
        let ratio = abs(inflow.amount / expected)
        return ratio >= Decimal(95) / 100 && ratio <= Decimal(105) / 100
    }

    /// Links the best candidates, using each transaction once. Returns how many it linked.
    @discardableResult
    public mutating func autoMatchTransfers(rates: RateTable) -> Int {
        var used = Set<String>()
        var count = 0
        for match in transferCandidates(rates: rates) where !used.contains(match.inflowID) && !used.contains(match.outflowID) {
            link(inflowID: match.inflowID, outflowID: match.outflowID, status: .pending)
            used.formUnion([match.inflowID, match.outflowID])
            count += 1
        }
        return count
    }

    private mutating func link(inflowID: String, outflowID: String, status: Transfer.Status, notes: String = "") {
        guard let destination = accounts[entries[inflowID]?.accountID] else { return }
        transfers.put(Transfer(inflowID: inflowID, outflowID: outflowID, status: status, notes: notes))
        setKind(.fundsMovement, entryID: inflowID)
        setKind(.outflow(to: destination), entryID: outflowID)
    }

    private mutating func setKind(_ kind: TransactionKind, entryID: String) {
        entries.update(entryID) { entry in
            guard var info = entry.transaction else { return }
            info.kind = kind
            entry.transaction = info
        }
    }

    func isValidTransfer(inflowID: String, outflowID: String) -> Bool {
        guard let inflow = entries[inflowID], let outflow = entries[outflowID],
              inflow.accountID != outflow.accountID,
              abs(inflow.date - outflow.date) <= Book.transferWindow,
              inflow.amount < 0, outflow.amount > 0 else { return false }
        return inflow.currency != outflow.currency || inflow.amount == -outflow.amount
    }

    /// Links two existing transactions the user picked.
    public mutating func matchTransfer(inflowID: String, outflowID: String) throws {
        guard isValidTransfer(inflowID: inflowID, outflowID: outflowID) else {
            throw LedgerError("A transfer needs opposite amounts in two accounts, at most four days apart.")
        }
        guard transfer(for: inflowID) == nil, transfer(for: outflowID) == nil else {
            throw LedgerError("One of these transactions already belongs to a transfer.")
        }
        rejectedTransfers.remove(RejectedTransfer(inflowID: inflowID, outflowID: outflowID).id)
        link(inflowID: inflowID, outflowID: outflowID, status: .confirmed)
    }

    /// Creates both sides of a new transfer. The receiving side is converted to its account's currency.
    public mutating func addTransfer(from sourceID: String, to destinationID: String, amount: Decimal, date: Day,
                                     notes: String = "", rates: RateTable, today: Day = .today) throws {
        guard let source = accounts[sourceID], let destination = accounts[destinationID] else { throw LedgerError("Choose both accounts.") }
        guard sourceID != destinationID else { throw LedgerError("Choose two different accounts.") }
        guard amount > 0 else { throw LedgerError("Enter an amount above zero.") }
        let word = destination.isAsset ? "Transfer" : "Payment"
        let received = rates.convert(amount, from: source.currency, to: destination.currency, on: date)
        let outflow = Entry(accountID: sourceID, date: date, name: "\(word) to \(destination.name)", amount: amount, currency: source.currency)
        let inflow = Entry(accountID: destinationID, date: date, name: "\(word) from \(source.name)", amount: -received, currency: destination.currency)
        try saveEntry(outflow, today: today)
        try saveEntry(inflow, today: today)
        link(inflowID: inflow.id, outflowID: outflow.id, status: .confirmed, notes: notes)
    }

    /// Makes a lone transaction into a transfer by adding its other side to `accountID`. The new side is
    /// converted to its account's currency, or keeps the transaction's when no rate is known.
    public mutating func addOtherSide(of entryID: String, in accountID: String, rates: RateTable, today: Day = .today) throws {
        guard let entry = entries[entryID], entry.transaction != nil, let own = accounts[entry.accountID] else {
            throw LedgerError("That transaction no longer exists.")
        }
        guard let other = accounts[accountID] else { throw LedgerError("Choose an account.") }
        guard own.id != other.id else { throw LedgerError("Choose two different accounts.") }
        guard entry.amount != 0 else { throw LedgerError("A transfer needs an amount above zero.") }
        guard transfer(for: entryID) == nil else { throw LedgerError("This transaction already belongs to a transfer.") }
        let destination = entry.isInflow ? own : other
        let word = destination.isAsset ? "Transfer" : "Payment"
        let hasRate = rates.rate(from: entry.currency, to: other.currency, on: entry.date) != nil
        let currency = hasRate ? other.currency : entry.currency
        let added = Entry(accountID: other.id, date: entry.date, name: "\(word) \(entry.isInflow ? "to" : "from") \(own.name)",
                          amount: -rates.convert(entry.amount, from: entry.currency, to: currency, on: entry.date), currency: currency)
        try saveEntry(added, today: today)
        link(inflowID: entry.isInflow ? entry.id : added.id, outflowID: entry.isInflow ? added.id : entry.id, status: .confirmed)
    }

    public mutating func confirmTransfer(_ id: String) { transfers.update(id) { $0.status = .confirmed } }

    /// Unlinks the pair and makes sure the matcher does not link it again.
    public mutating func rejectTransfer(_ id: String) {
        guard let transfer = transfers[id] else { return }
        rejectedTransfers.put(RejectedTransfer(inflowID: transfer.inflowID, outflowID: transfer.outflowID))
        unlinkTransfer(id)
    }

    mutating func unlinkTransfer(_ id: String) {
        guard let transfer = transfers[id] else { return }
        setKind(.standard, entryID: transfer.inflowID)
        setKind(.standard, entryID: transfer.outflowID)
        transfers.remove(id)
    }
}
