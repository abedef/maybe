import AppKit
import CloudKit
import LedgerCore
import Observation

/// Keeps the ledger in step with iCloud, on the owner's Macs and with the people they share it with.
///
/// The ledger file stays the real thing: iCloud holds a copy, one record per row in a single zone, and turning
/// sync off leaves every Mac with a whole ledger. `SyncFile` decides what to send and how changes merge; this
/// class only moves records.
@MainActor @Observable
final class CloudSync: CKSyncEngineDelegate {
    enum Role: String { case owner, guest }

    struct Person: Identifiable {
        let id: String
        let name: String
        let detail: String
    }

    private(set) var role: Role?
    /// Waiting for the first download, which then takes the place of this Mac's ledger.
    private(set) var isJoining = false
    private(set) var canEdit = true
    private(set) var isBusy = false
    private(set) var lastSync: Date?
    private(set) var problem: String?
    private(set) var people: [Person] = []
    /// iCloud already holds a ledger, so the user has to choose which one to keep.
    var mustChoose = false
    var invitation: CKShare.Metadata?

    @ObservationIgnored private let file: SyncFile
    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private var zoneID = CKRecordZone.ID(zoneName: CloudSync.zonePrefix)
    /// Rows that came in could not be stored. The engine's state would skip them from now on, so it is no
    /// longer saved, and the next launch downloads them again.
    @ObservationIgnored private var lostRows = false
    @ObservationIgnored private var check: Task<Void, Error>?
    /// Rows the engine sent or brought in since the current question to iCloud, while `askCloud` runs.
    @ObservationIgnored private var touched: Set<SyncKey>?

    /// Every ledger gets a zone name of its own. When one replaces another, Macs that still have the old
    /// one see their zone go, and stop, instead of mixing the two.
    private static let zonePrefix = "Ledger-"
    private static let recordType = "Row"
    private static let fieldsKey = "fields"

    /// The container this build is signed for. nil in a build without the iCloud entitlement, where
    /// even asking CloudKit for a container would crash.
    static let container: CKContainer? = {
        guard let task = SecTaskCreateFromSelf(nil),
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String], services.contains("CloudKit"),
              let ids = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String],
              let id = ids.first else { return nil }
        return CKContainer(identifier: id)
    }()

    init(file: SyncFile, model: AppModel) {
        self.file = file
        self.model = model
    }

    var isOn: Bool { role != nil }

    var reasonNotToEdit: String? {
        guard isOn else { return nil }
        if isJoining { return "Your ledger is still being downloaded from iCloud. Try again in a moment." }
        return canEdit ? nil : "The owner of this shared ledger lets you view it, not change it."
    }

    private var database: CKDatabase? { role == .guest ? CloudSync.container?.sharedCloudDatabase : CloudSync.container?.privateCloudDatabase }

    // MARK: On and off

    /// Runs something the user asked for, and shows what went wrong.
    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            do { try await work() } catch { model.errorMessage = CloudSync.message(error) }
            isBusy = false
        }
    }

    /// Picks up where the last launch stopped.
    func resume() {
        do {
            guard let role = try file.value("role").flatMap(Role.init(rawValue:)) else { return }
            // An unsigned build can't reach iCloud. Leave everything for the next signed one.
            guard let container = CloudSync.container else {
                problem = "This build isn't signed for iCloud, so changes made in it are sent later."
                return
            }
            guard try file.value("container") == container.containerIdentifier else {
                // The app moved to another developer team, whose iCloud storage starts empty.
                try file.erase()
                problem = "Perhaps now uses a different place in iCloud. Your ledger is still on this Mac. Turn iCloud on again to keep syncing."
                return
            }
            guard let zone = try file.value("zone"), let owner = try file.value("zoneOwner") else { throw LedgerError("The iCloud settings are damaged. Turn iCloud on again.") }
            self.role = role
            zoneID = CKRecordZone.ID(zoneName: zone, ownerName: owner)
            isJoining = try file.value("joining") != nil
            canEdit = try file.value("readOnly") == nil
            start()
            // Offline is fine: the engine or the next launch catches up.
            Task { try? await checkCloud() }
        } catch {
            problem = CloudSync.message(error)
        }
    }

    private func start() {
        guard let database else { return }
        let state = (try? file.value("engine")).flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: Data($0.utf8)) }
        let engine = CKSyncEngine(CKSyncEngine.Configuration(database: database, stateSerialization: state, delegate: self))
        self.engine = engine
        lostRows = false
        queueEverything()
        Task { await loadPeople() }
    }

    private func begin(_ role: Role, zone: CKRecordZone.ID, joining: Bool, readOnly: Bool = false) throws {
        guard let id = CloudSync.container?.containerIdentifier else { return }
        try file.erase()
        try file.set("container", id)
        try file.set("zone", zone.zoneName)
        try file.set("zoneOwner", zone.ownerName)
        try file.set("joining", joining ? "1" : nil)
        try file.set("readOnly", readOnly ? "1" : nil)
        // Joining means the zone is there. Otherwise it is made once, and never again: if it goes missing
        // later, someone removed the ledger from iCloud, and putting an empty zone back would hide that.
        try file.set("zoneMade", joining ? "1" : nil)
        try file.set("role", role.rawValue)
        self.role = role
        zoneID = zone
        isJoining = joining
        canEdit = !readOnly
        problem = nil
        lastSync = nil
        start()
    }

    private func checkAccount() async throws -> CKContainer {
        guard let container = CloudSync.container else { throw LedgerError("This build of Perhaps isn't signed for iCloud.") }
        guard try await container.accountStatus() == .available else {
            throw LedgerError("Sign in to iCloud in System Settings, and allow iCloud Drive, to use this.")
        }
        return container
    }

    /// The user's own ledgers in iCloud. More than one only if two Macs turned iCloud on at the same moment.
    private func ledgersInCloud(_ container: CKContainer) async throws -> [CKRecordZone.ID] {
        try await container.privateCloudDatabase.allRecordZones().map(\.zoneID)
            .filter { $0.zoneName.hasPrefix(CloudSync.zonePrefix) }.sorted { $0.zoneName < $1.zoneName }
    }

    private func upload() async throws {
        try begin(.owner, zone: CKRecordZone.ID(zoneName: CloudSync.zonePrefix + newID()), joining: false)
        try await engine?.sendChanges()
    }

    func turnOn() async throws {
        let container = try await checkAccount()
        if try await ledgersInCloud(container).isEmpty { try await upload() } else { mustChoose = true }
    }

    /// Takes the ledger that is in iCloud. This Mac's own is copied aside first.
    func join() async throws {
        let container = try await checkAccount()
        guard let zone = try await ledgersInCloud(container).first else {
            throw LedgerError("There is no ledger in your iCloud yet. Turn on iCloud on the Mac that has it.")
        }
        try begin(.owner, zone: zone, joining: true)
        try await engine?.fetchChanges()
    }

    /// Puts this Mac's ledger in place of the one in iCloud. Other Macs keep theirs, but stop syncing.
    func replaceCloud() async throws {
        let container = try await checkAccount()
        for zone in try await ledgersInCloud(container) { _ = try await container.privateCloudDatabase.deleteRecordZone(withID: zone) }
        try await upload()
    }

    func acceptInvitation(_ metadata: CKShare.Metadata) async throws {
        let container = try await checkAccount()
        guard metadata.participantRole != .owner else { throw LedgerError("This is your own ledger. Turn on iCloud in Settings to use it on this Mac.") }
        if metadata.participantStatus != .accepted { _ = try await container.accept(metadata) }
        try begin(.guest, zone: metadata.share.recordID.zoneID, joining: true, readOnly: metadata.participantPermission != .readWrite)
        try await engine?.fetchChanges()
    }

    /// Stops syncing here and leaves the ledger as it is, both on this Mac and in iCloud.
    func turnOff(because reason: String? = nil) {
        engine = nil
        role = nil
        isJoining = false
        canEdit = true
        people = []
        problem = reason
        do { try file.erase() } catch { problem = CloudSync.message(error) }
    }

    /// For a guest: gives up access to the shared ledger, keeping a copy.
    func leave() async throws {
        guard role == .guest, let database else { return }
        _ = try await database.deleteRecordZone(withID: zoneID)
        turnOff()
    }

    func syncNow() async throws {
        do {
            try await checkCloud()
            // The engine drops changes that failed for a reason it can't solve, such as full storage.
            queueEverything()
            try await engine?.sendChanges()
        } catch {
            // If syncing stopped along the way, `problem` already says why.
            if isOn { throw error }
        }
    }

    /// Runs one check at a time; Sync Now waits for the one that started at launch.
    private func checkCloud() async throws {
        if let check { return try await check.value }
        let check = Task { try await askCloud() }
        self.check = check
        defer { self.check = nil }
        try await check.value
    }

    /// Asks iCloud what changed. The engine does so only after a push or when the app comes to the front, even
    /// when told to fetch, and pushes can get lost. It does not learn what is found here, and brings the same
    /// rows again later, which changes nothing. The first check on a Mac goes through the whole ledger.
    private func askCloud() async throws {
        guard let engine else { return }
        let zone = zoneID
        var token = try file.value("checked").flatMap { Data(base64Encoded: $0) }.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        // A check from the start does not list deleted rows. They are the ones that don't turn up.
        var missing: Set<SyncKey> = token == nil ? file.keysInCloud : []
        defer { touched = nil }
        var more = true
        while more {
            touched = []
            let changes: (modificationResultsByID: [CKRecord.ID: Result<CKDatabase.RecordZoneChange.Modification, Error>],
                          deletions: [CKDatabase.RecordZoneChange.Deletion], changeToken: CKServerChangeToken, moreComing: Bool)
            do {
                changes = try await engine.database.recordZoneChanges(inZoneWith: zone, since: token)
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                token = nil
                missing = file.keysInCloud
                continue
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
                if engine === self.engine, try file.value("zoneMade") != nil { cloudCopyIsGone() }
                return
            }
            guard engine === self.engine else { return }
            let records = try changes.modificationResultsByID.values.map { try $0.get().record }
            let deleted = changes.deletions.compactMap { SyncKey(name: $0.recordID.recordName) }
            let keys = Set(records.compactMap { SyncKey(name: $0.recordID.recordName) } + deleted)
            // The engine moved one of these rows meanwhile, so this answer may be the older one. Ask again.
            if let touched, !touched.isDisjoint(with: keys) { continue }
            try file.received(saved: records.compactMap(CloudSync.incoming), deleted: deleted)
            missing.subtract(keys)
            token = changes.changeToken
            more = changes.moreComing
        }
        try file.received(deleted: Array(missing))
        try takeIn()
        lastSync = Date()
        try file.set("checked", token.map { try NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true).base64EncodedString() })
    }

    // MARK: Sharing

    private func loadShare() async throws -> CKShare? {
        do {
            return try await database?.record(for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)) as? CKShare
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    /// Opens the system's sharing window, to invite people or to manage those already invited.
    func share() async throws {
        guard role == .owner, let container = CloudSync.container else { return }
        let options = CKAllowedSharingOptions(allowedParticipantPermissionOptions: .any, allowedParticipantAccessOptions: .specifiedRecipientsOnly)
        let provider = NSItemProvider()
        if let share = try await loadShare() {
            provider.registerCKShare(share, container: container, allowedSharingOptions: options)
        } else {
            // The zone has to exist before it can be shared.
            try await engine?.sendChanges()
            let zoneID = zoneID
            provider.registerCKShare(container: container, allowedSharingOptions: options) {
                let share = CKShare(recordZoneID: zoneID)
                share[CKShare.SystemFieldKey.title] = "Perhaps Ledger"
                let (saved, _) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
                guard let result = try saved[share.recordID]?.get() as? CKShare else { throw LedgerError("The ledger could not be shared.") }
                return result
            }
        }
        guard let service = NSSharingService(named: .cloudSharing), service.canPerform(withItems: [provider]) else {
            throw LedgerError("Sharing isn't available on this Mac.")
        }
        service.perform(withItems: [provider])
    }

    func loadPeople() async {
        guard isOn, let share = try? await loadShare() else { people = []; return }
        show(share)
    }

    private func show(_ share: CKShare) {
        people = share.participants.enumerated().map { index, person in
            let identity = person.userIdentity
            let name = identity.nameComponents.map { $0.formatted() } ?? ""
            let detail: String
            if person.role == .owner {
                detail = "Owner"
            } else if person.acceptanceStatus != .accepted {
                detail = "Invited"
            } else {
                detail = person.permission == .readWrite ? "Can edit" : "Can view"
            }
            return Person(id: "\(index)", name: name.isEmpty ? identity.lookupInfo?.emailAddress ?? "Someone" : name, detail: detail)
        }
        if role == .guest, let me = share.currentUserParticipant {
            let couldEdit = canEdit
            canEdit = me.permission == .readWrite
            try? file.set("readOnly", canEdit ? nil : "1")
            if canEdit && !couldEdit { queueEverything() }
        }
    }

    // MARK: Sending

    /// Everything iCloud does not have yet. Adding a change twice does no harm.
    private func queueEverything() {
        guard let engine else { return }
        if role == .owner, !isJoining, (try? file.value("zoneMade")) == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
        if let book = model.snapshot?.book { queue(file.pending(in: book)) }
    }

    func bookChanged(from old: Book, to new: Book) { queue(file.pending(from: old, to: new)) }

    private func queue(_ changes: [(key: SyncKey, change: SyncFile.Change)]) {
        guard let engine, !isJoining, canEdit, !changes.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: changes.map { key, change in
            let id = CKRecord.ID(recordName: key.name, zoneID: zoneID)
            return change == .save ? .saveRecord(id) : .deleteRecord(id)
        })
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine else { return nil }
        let scope = context.options.scope
        var changes = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        // Undo can bring a row back before its deletion was sent.
        if let book = model.snapshot?.book {
            let undone = Set(changes.filter { change in
                guard case .deleteRecord(let id) = change, let key = SyncKey(name: id.recordName) else { return false }
                return file.pending(key, in: book) != .delete
            })
            if !undone.isEmpty {
                syncEngine.state.remove(pendingRecordZoneChanges: Array(undone))
                changes.removeAll { undone.contains($0) }
            }
        }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
            if let record = await self.record(id) { return record }
            // The row was deleted after its change was queued, or iCloud's version has to be merged first,
            // which queues it again.
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
    }

    private func record(_ id: CKRecord.ID) -> CKRecord? {
        guard let book = model.snapshot?.book, let key = SyncKey(name: id.recordName), let row = file.outgoing(key, in: book),
              let json = try? JSONEncoder().encode(row.fields) else { return nil }
        let record = row.system.flatMap(CloudSync.record(system:)) ?? CKRecord(recordType: CloudSync.recordType, recordID: id)
        record.encryptedValues[CloudSync.fieldsKey] = String(decoding: json, as: UTF8.self)
        return record
    }

    private static func record(system: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: system) else { return nil }
        coder.requiresSecureCoding = true
        defer { coder.finishDecoding() }
        return CKRecord(coder: coder)
    }

    private static func incoming(_ record: CKRecord) -> SyncFile.Incoming? {
        guard record.recordType == recordType, let key = SyncKey(name: record.recordID.recordName),
              let json: String = record.encryptedValues[fieldsKey],
              let fields = try? JSONDecoder().decode(SyncFields.self, from: Data(json.utf8)) else { return nil }
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return SyncFile.Incoming(key: key, fields: fields, system: coder.encodedData)
    }

    // MARK: Receiving

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // An engine that was let go can still have events under way.
        guard syncEngine === engine else { return }
        do {
            switch event {
            case .stateUpdate(let update):
                guard !lostRows else { break }
                try file.set("engine", String(decoding: JSONEncoder().encode(update.stateSerialization), as: UTF8.self))
            case .accountChange(let change):
                switch change.changeType {
                // Also comes when an engine starts without state, and clears what was queued before it.
                case .signIn: queueEverything()
                case .signOut, .switchAccounts: turnOff(because: "The iCloud account on this Mac changed, so syncing stopped. Your ledger is still here.")
                @unknown default: break
                }
            case .fetchedDatabaseChanges(let changes):
                if changes.deletions.contains(where: { $0.zoneID == zoneID }) { cloudCopyIsGone() }
            case .fetchedRecordZoneChanges(let changes):
                let records = changes.modifications.map(\.record).filter { $0.recordID.zoneID == zoneID }
                let deleted = changes.deletions.map(\.recordID).filter { $0.zoneID == zoneID }
                touched?.formUnion((records.map(\.recordID) + deleted).compactMap { SyncKey(name: $0.recordName) })
                do {
                    try file.received(saved: records.compactMap(CloudSync.incoming), deleted: deleted.compactMap { SyncKey(name: $0.recordName) })
                } catch {
                    lostRows = true
                    throw error
                }
                if deleted.contains(where: { $0.recordName == CKRecordNameZoneWideShare }) { people = [] }
                if let share = records.lazy.compactMap({ $0 as? CKShare }).first { show(share) }
            case .didFetchRecordZoneChanges(let zone):
                // Before it is made, the zone is missing for a good reason.
                if zone.zoneID == zoneID, let code = zone.error?.code, code == .zoneNotFound || code == .userDeletedZone, try file.value("zoneMade") != nil { cloudCopyIsGone() }
            case .didFetchChanges:
                try takeIn()
                lastSync = Date()
            case .sentRecordZoneChanges(let result):
                try handle(result)
            case .sentDatabaseChanges(let result):
                if result.savedZones.contains(where: { $0.zoneID == zoneID }) { try file.set("zoneMade", "1") }
                if let failure = result.failedZoneSaves.first { problem = CloudSync.message(failure.error) }
            case .didSendChanges:
                lastSync = Date()
            default: break
            }
        } catch {
            problem = CloudSync.message(error)
        }
    }

    private func cloudCopyIsGone() {
        turnOff(because: role == .guest ? "This ledger is no longer shared with you. A copy stays on this Mac."
                                        : "The ledger was removed from iCloud, so syncing stopped. It is still on this Mac.")
    }

    private func handle(_ result: CKSyncEngine.Event.SentRecordZoneChanges) throws {
        let saved = result.savedRecords.compactMap(CloudSync.incoming)
        let deleted = result.deletedRecordIDs.compactMap { SyncKey(name: $0.recordName) }
        try file.sent(saved: saved, deleted: deleted)
        touched?.formUnion(saved.map(\.key) + deleted)
        problem = nil

        var newer: [SyncFile.Incoming] = [], gone: [SyncKey] = [], retry = saved.map(\.key) + deleted
        for failure in result.failedRecordSaves {
            guard let key = SyncKey(name: failure.record.recordID.recordName) else { continue }
            switch failure.error.code {
            case .serverRecordChanged:
                // Someone else changed the row first. Merge theirs in, then send the result.
                if let record = failure.error.serverRecord, let row = CloudSync.incoming(record) { newer.append(row) }
                retry.append(key)
            case .unknownItem:
                gone.append(key)
            case .zoneNotFound, .userDeletedZone:
                cloudCopyIsGone()
                return
            case .permissionFailure:
                canEdit = false
                try file.set("readOnly", "1")
                problem = "The owner of this shared ledger lets you view it, not change it."
            default:
                problem = CloudSync.message(failure.error)
            }
        }
        for (id, error) in result.failedRecordDeletes {
            if error.code == .unknownItem, let key = SyncKey(name: id.recordName) { gone.append(key) } else { problem = CloudSync.message(error) }
        }
        try file.received(saved: newer, deleted: gone)
        try takeIn()
        // Also catches rows that were edited again, or brought back, while they were on their way.
        if let book = model.snapshot?.book { queue(file.pending(retry, in: book)) }
    }

    /// Merges what has come in into the ledger. The ledger is saved before the merge is noted as done,
    /// so quitting in between only repeats it.
    private func takeIn() throws {
        if isJoining {
            var empty = Book()
            empty.rates = model.snapshot?.book.rates ?? empty.rates
            let (book, merged) = file.merge(into: empty)
            guard merged.contains(.currency) else { return }
            try model.keepCopy()
            try model.replaceFromCloud(with: book)
            isJoining = false
            try file.set("joining", nil)
            try file.accept(merged)
            queue(file.pending(in: book))
            model.updateRates()
            return
        }
        guard let old = model.snapshot?.book else { return }
        let (book, merged) = file.merge(into: old)
        guard !merged.isEmpty else { return }
        if book != old { try model.replaceFromCloud(with: book) }
        try file.accept(merged)
        queue(file.pending(merged, in: book) + file.pending(from: old, to: book))
        model.updateRates()
    }

    private static func message(_ error: Error) -> String {
        guard let error = error as? CKError else { return error.localizedDescription }
        switch error.code {
        case .quotaExceeded: return "Your iCloud storage is full, so the latest changes are only on this Mac."
        case .networkFailure, .networkUnavailable: return "iCloud can't be reached right now. Your changes are sent when you're back online."
        case .notAuthenticated: return "Sign in to iCloud in System Settings to sync."
        default: return "iCloud: \(error.localizedDescription)"
        }
    }
}
