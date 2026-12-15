import CloudKit
import CryptoKit
import Foundation

enum AccountTrust {
    static func loadKey() async throws -> Data {
        let container = CKContainer.default()
        guard try await container.accountStatus() == .available else {
            throw TrustError.iCloudUnavailable
        }

        let database = container.privateCloudDatabase
        let id = CKRecord.ID(recordName: "local-control-v1")
        do {
            return try key(from: await database.record(for: id))
        } catch let error as CKError where error.code == .unknownItem {
            let record = CKRecord(recordType: "MagicWandTrust", recordID: id)
            record.encryptedValues["secret"] = SymmetricKey(size: .bits256).withUnsafeBytes {
                Data($0)
            }
            do {
                return try key(from: await database.save(record))
            } catch let error as CKError where error.code == .serverRecordChanged {
                // Both apps may enroll at once. Use the record that won creation.
                return try key(from: await database.record(for: id))
            }
        }
    }

    private static func key(from record: CKRecord) throws -> Data {
        guard let data = record.encryptedValues["secret"] as? Data, data.count == 32 else {
            throw TrustError.invalidKey
        }
        return data
    }

    enum TrustError: LocalizedError {
        case iCloudUnavailable
        case invalidKey

        var errorDescription: String? {
            switch self {
            case .iCloudUnavailable: "Sign in to iCloud to connect your devices."
            case .invalidKey: "MagicWand’s iCloud trust record is invalid."
            }
        }
    }
}
