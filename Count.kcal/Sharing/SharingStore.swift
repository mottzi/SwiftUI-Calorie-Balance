import Foundation
import SQLiteData

/// The same build setting supplies this Info.plist value and the signed CloudKit entitlement.
enum SharingEnvironment: String, Sendable {
    case production = "Production"
    case development = "Development"

    static let configured = (Bundle.main.object(forInfoDictionaryKey: "CountSharingCloudEnvironment") as? String)
        .flatMap(SharingEnvironment.init(rawValue:))

    static func root() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("Count/Sharing", isDirectory: true)
    }

    func directory(in root: URL) -> URL {
        root.appendingPathComponent(rawValue, isDirectory: true)
    }

    // Existing physical installations keep their profile, opt-in and publisher identity.
    func key(_ name: String) -> String {
        self == .production ? name : "Development." + name
    }
}

@Table("sharingAccounts")
/// Row that stores one account's local sharing state.
struct StoredSharingAccount: Identifiable, Equatable, Sendable {
    /// Apple Account record name used as the row key.
    let id: String

    /// Encoded local sharing state for this account.
    var payload: String
}

@MainActor
/// A separate database. No HealthKit samples or app settings enter it.
final class SharingStore {

    /// Database writer for sharing state and request alert claims.
    private let database: any DatabaseWriter

    /// Opens the database at the given path, or a temporary database, then runs its migrations.
    init(path: String? = nil, legacyProduction: Bool = false) throws {

        let database = try path.map { try DatabaseQueue(path: $0) } ?? DatabaseQueue()
        var migrator = DatabaseMigrator()
        migrator.registerMigration("Create account-scoped sharing state") { db in
            try db.execute(
                sql: """
                CREATE TABLE sharingAccounts (
                    id TEXT PRIMARY KEY NOT NULL,
                    payload TEXT NOT NULL
                ) STRICT
                """
            )
        }
        migrator.registerMigration("Remember sharing request alerts") { db in
            try db.execute(
                sql: """
                CREATE TABLE sharingRequestAlerts (
                    accountID TEXT NOT NULL,
                    proposalID TEXT NOT NULL,
                    expiresAt REAL NOT NULL,
                    PRIMARY KEY (accountID, proposalID)
                ) STRICT
                """
            )
        }
        if legacyProduction {
            // Old installations could have cached two environments in one row. Rediscover
            // active peers from CloudKit, retaining local decisions and revocation retries.
            migrator.registerMigration("Rebuild unscoped sharing cache") { db in
                for record in try StoredSharingAccount.fetchAll(db) {
                    var state = try Self.decode(record)
                    let pending = Set(state.pendingMutations.map { $0.connection.id })
                        .union(state.pendingRevocations.map(\.connectionID))
                    state.connections.removeAll { !$0.removed && !pending.contains($0.id) }
                    state.snapshots = []
                    state.senderCalendars = [:]
                    state.senderNameColors = [:]
                    state.lastTodayUpdates = [:]
                    state.unverifiedGrants = Set(state.connections.flatMap { connection in
                        connection.grants.map { SharingGrantKey(connection.id, $0) }
                    })
                    state.publisherLease = nil
                    let payload = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
                    try db.execute(sql: "UPDATE sharingAccounts SET payload = ? WHERE id = ?",
                                   arguments: [payload, record.id])
                }
            }
        }
        try migrator.migrate(database)
        self.database = database
    }

    /// Claims a valid incoming proposal before the runtime schedules its notification.
    /// A failed delivery is not retried automatically, and account changes retain claims until expiry.
    func claimRequestAlert(_ proposal: SharingProposal, verifiedAccountID: String, now: Date) throws -> Bool {

        try database.write { db in
            try db.execute(
                sql: "DELETE FROM sharingRequestAlerts WHERE expiresAt <= ?",
                arguments: [now.timeIntervalSince1970]
            )
            guard !verifiedAccountID.isEmpty, proposal.recipientID == verifiedAccountID,
                  proposal.createdAt <= now, proposal.expiresAt > now,
                  proposal.expiresAt <= proposal.createdAt.addingTimeInterval(SharingConsent.requestLifetime) else { return false }
            try db.execute(
                sql: """
                INSERT OR IGNORE INTO sharingRequestAlerts (accountID, proposalID, expiresAt)
                VALUES (?, ?, ?)
                """,
                arguments: [
                    verifiedAccountID,
                    proposal.id.uuidString,
                    proposal.expiresAt.timeIntervalSince1970
                ]
            )
            return db.changesCount == 1
        }
    }

    /// Removes request alert claims whose proposals have expired.
    func expireRequestAlerts(now: Date) throws {

        try database.write { db in
            try db.execute(
                sql: "DELETE FROM sharingRequestAlerts WHERE expiresAt <= ?",
                arguments: [now.timeIntervalSince1970]
            )
        }
    }

    /// Loads one account's local state, or an empty state if no row exists.
    func load(accountID: String) throws -> SharingLocalState {

        let record = try database.read { db in
            try StoredSharingAccount.where { $0.id.eq(accountID) }.fetchOne(db)
        }
        guard let record else { return SharingLocalState() }
        return try Self.decode(record)
    }

    nonisolated private static func decode(_ record: StoredSharingAccount) throws -> SharingLocalState {
        let state = try JSONDecoder().decode(SharingLocalState.self, from: Data(record.payload.utf8))
        guard state.connections.allSatisfy({ $0.peer(of: record.id) != nil }),
              state.pendingMutations.allSatisfy({ $0.actorID == record.id && $0.connection.peer(of: record.id) != nil }),
              state.pendingRevocations.allSatisfy({ $0.accountID == record.id }) else { throw SharingError.wrongAccount }
        return state
    }

    /// Stores the encoded local state for one account.
    func save(_ state: SharingLocalState, accountID: String) throws {

        let payload = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        try database.write { db in
            try StoredSharingAccount.upsert { StoredSharingAccount(id: accountID, payload: payload) }.execute(db)
        }
    }

    /// Keeps only pending access-removal work for other accounts during startup.
    func clearOtherAccounts(keeping accountID: String?) throws {

        try database.write { db in
            for record in try StoredSharingAccount.fetchAll(db) where record.id != accountID {
                // An incompatible payload may still contain outstanding revocations.
                guard let state = try? Self.decode(record) else { continue }
                guard let restrictive = Self.restrictiveState(state, accountID: record.id) else {
                    try StoredSharingAccount.where { $0.id.eq(record.id) }.delete().execute(db)
                    continue
                }
                let payload = String(decoding: try JSONEncoder().encode(restrictive), as: UTF8.self)
                try StoredSharingAccount.upsert { StoredSharingAccount(id: record.id, payload: payload) }.execute(db)
            }
        }
    }

    /// Deletes one account's stored sharing state.
    func clear(accountID: String) throws {

        try database.write { db in
            try StoredSharingAccount.where { $0.id.eq(accountID) }.delete().execute(db)
        }
    }

}

extension SharingStore {

    /// Retains account-bound access-removal work without cards or publisher authority.
    nonisolated private static func restrictiveState(_ state: SharingLocalState, accountID: String) -> SharingLocalState? {

        let mutations = state.pendingMutations.filter { mutation in
            guard mutation.actorID == accountID else { return false }
            switch mutation.action {
            case .reduce, .remove: return true
            case .cancel(let proposalID):
                // A purely local proposal will be discarded along with its cancellation.
                return mutation.connection.inviter.id == accountID && !mutation.connection.hasAcceptedSharing
                    && !state.pendingMutations.contains {
                        guard $0.connection.id == mutation.connection.id, case .propose(let proposal) = $0.action
                        else { return false }
                        return proposal.id == proposalID
                    }
            default: return false
            }
        }
        let revocations = state.pendingRevocations.filter { $0.accountID == accountID }
        guard !mutations.isEmpty || !revocations.isEmpty || !state.invitationWithdrawals.isEmpty else { return nil }
        let connectionIDs = Set(mutations.map { $0.connection.id }).union(revocations.map(\.connectionID))
        var restrictive = SharingLocalState()
        restrictive.pendingRevocations = revocations
        restrictive.invitationWithdrawals = state.invitationWithdrawals
        restrictive.confirmedRevocations = state.confirmedRevocations.filter {
            $0.accountID == accountID && connectionIDs.contains($0.connectionID)
        }
        restrictive.pendingMutations = mutations.map { mutation in
            var mutation = mutation
            mutation.connection = restrictionMetadata(mutation.connection)
            return mutation
        }
        for id in connectionIDs {
            if let connection = state.connections.first(where: { $0.id == id })
                ?? mutations.first(where: { $0.connection.id == id })?.connection {
                restrictive.connections.append(restrictionMetadata(connection))
            }
        }
        return restrictive
    }

    /// Removes private names and active authority while retaining grant IDs for retries.
    nonisolated private static func restrictionMetadata(_ connection: SharingConnection) -> SharingConnection {

        var connection = connection
        connection.inviter.displayName = ""
        connection.invitee.displayName = ""
        connection.proposal = nil
        connection.publisherGenerations = [:]
        // scope and generation IDs let a later Pause revoke the rest of the hierarchy
        // before an earlier reduction is confirmed; readiness does not survive
        connection.grants = connection.grants.map { SharingGrant(scope: $0.scope, generation: $0.generation) }
        return connection
    }

}

extension SharingStore {

    /// Creates the protected sharing database in Application Support.
    static func persistent(environment: SharingEnvironment, root: URL) throws -> SharingStore {
        // Only Production inherits the original SQLite file, including its journal and
        // outstanding consent changes. Neither reader reuses unscoped download tokens.
        let production = environment == .production
        let directory = production ? root : environment.directory(in: root)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        let file = directory.appendingPathComponent("sharing.sqlite")
        let store = try SharingStore(path: file.path, legacyProduction: production)
        let obsolete = root.appendingPathComponent("CloudCache", isDirectory: true)
        if production, FileManager.default.fileExists(atPath: obsolete.path) {
            try FileManager.default.removeItem(at: obsolete)
        }
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: file.path
        )
        return store
    }

}
