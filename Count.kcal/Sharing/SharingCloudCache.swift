import CloudKit
import CryptoKit
import Foundation

@MainActor
/// Raw records and their download checkpoint share one atomic, account-scoped file.
/// This cache is never a source of consent or publisher authority by itself.
final class SharingCloudCache {
    private struct Archive: Codable {
        var accountID: String
        var records: [Data]
        var checkpoint: Data?
        // Optional for existing installations. Late delta pages may replay deleted cards.
        var retired: Set<SharingRetiredDownload>?
    }

    static func directory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("Count/Sharing/CloudCache", isDirectory: true)
    }

    static func filename(accountID: String, scope: CKDatabase.Scope) -> String {
        let key = SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(key)-\(scope.rawValue).json"
    }

    /// Only the two current reader archives belong in this dedicated directory.
    static func purge(in directory: URL, keeping accountID: String?) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: directory.path) {
            guard accountID != nil else { return }
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let retained = accountID.map { id in
            [filename(accountID: id, scope: .private), filename(accountID: id, scope: .shared)]
        } ?? []
        for file in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if retained.contains(file.lastPathComponent) {
                try excludeFromBackup(file)
            } else {
                try manager.removeItem(at: file)
            }
        }
        try excludeFromBackup(directory)
    }

    private static func excludeFromBackup(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private var retired = Set<SharingRetiredDownload>()
    private var retirementNeedsWrite = false

    let file: URL
    let accountID: String
    private(set) var records: [CKRecord.ID: CKRecord] = [:]
    private(set) var checkpoint: Data?

    init(file: URL, accountID: String) throws {
        self.file = file
        self.accountID = accountID
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let data = try Data(contentsOf: file)
        do {
            let archive = try JSONDecoder().decode(Archive.self, from: data)
            guard archive.accountID == accountID else { throw SharingError.wrongAccount }
            retired = archive.retired ?? []
            for data in archive.records {
                guard let record = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKRecord.self, from: data)
                    else { throw SharingError.unavailable }
                if !isRetired(record) { records[record.recordID] = record }
            }
            checkpoint = archive.checkpoint
        } catch SharingError.wrongAccount {
            throw SharingError.wrongAccount
        } catch {
            // The reader must restart from a nil token whenever any record fails to decode.
            try clear()
        }
    }

    func apply(saving: [CKRecord] = [], deleting: [CKRecord.ID] = [], deletedZones: [CKRecordZone.ID] = []) {
        for zone in deletedZones { records = records.filter { $0.key.zoneID != zone } }
        for id in deleting { records[id] = nil }
        for record in saving where !isRetired(record) { records[record.recordID] = record }
    }

    /// Record names include the complete permission version even if the parent has vanished.
    /// A missing root by itself is never proof of revocation.
    private func isRetired(_ record: CKRecord) -> Bool {
        guard !retired.isEmpty, record.recordID.zoneID.zoneName == "CalorieSharing",
              record.recordType == "CountSharingCard" || record.recordType == "CountSharingScope" else { return false }
        let id = record.recordID
        return retired.contains { entry in
            guard entry.peerID == id.zoneID.ownerName else { return false }
            let key = entry.grant
            let suffix = "\(key.connectionID)-\(key.scope.rawValue)-\(key.generation)"
            if record.recordType == "CountSharingScope" { return id.recordName == "scope-" + suffix }
            return id.recordName.hasPrefix("card-" + suffix + "-")
        }
    }

    func retireDownloads(_ entries: Set<SharingRetiredDownload>) throws {
        if !entries.isSubset(of: retired) {
            retired.formUnion(entries)
            records = records.filter { !isRetired($0.value) }
            retirementNeedsWrite = true
        }
        if retirementNeedsWrite { try persist(checkpoint: checkpoint) }
    }

    /// A failed write never advances the durable checkpoint past its durable records.
    func persist(checkpoint proposedState: Data?) throws {
        let archive = Archive(
            accountID: accountID,
            records: try records.values.map { try NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) },
            checkpoint: proposedState,
            retired: retired.isEmpty ? nil : retired
        )
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(archive).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try Self.excludeFromBackup(file)
        checkpoint = proposedState
        retirementNeedsWrite = false
    }

    func clear() throws {
        records = [:]
        retired = []
        retirementNeedsWrite = false
        checkpoint = nil
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
