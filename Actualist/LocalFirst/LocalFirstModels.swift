import Foundation

struct LocalFirstSyncStatus: Equatable, Sendable {
    var fileID: String
    var groupID: String?
    var lastSyncedAt: Date?
    var lastAppliedMessageCount: Int = 0
    var lastUploadedMessageCount: Int = 0
    var lastSyncAttemptAt: Date?
    var lastError: String?
    var encryptionKeyID: String?
    var pendingLocalMessageCount: Int = 0
    /// `true` when the most recent successful sync reached the server through
    /// the fallback endpoint. Reflects the last successful sync only; failed
    /// attempts do not change it.
    var lastSyncUsedFallback: Bool = false
    /// Why the server refuses this copy. Only a successful sync clears it: an
    /// unreachable server says nothing about the refusal.
    var syncBlock: BudgetSyncBlock?
}

struct LocalFirstBudgetMetadata: Codable, Equatable, Sendable {
    let localBudgetID: String
    let cloudFileID: String
    let groupID: String?
    let budgetName: String
    let encryptionKeyID: String?
    let nodeID: String

    enum CodingKeys: String, CodingKey {
        case localBudgetID, budgetName, encryptionKeyID, nodeID
        case cloudFileID = "cloudFileId"
        case groupID = "groupId"
    }
}
