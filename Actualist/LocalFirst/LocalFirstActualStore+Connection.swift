import Foundation

struct StagedLocalFirstConnection {
    let token: String
    let budgets: [ActualBudget]
    let remoteFilesByFileID: [String: ActualSyncRemoteFile]
}

extension LocalFirstActualStore {
    func loginMethods(serverURLString: String) async throws -> ActualLoginMethodsResponse {
        try await withConnectionFailover(serverURLString: serverURLString) { client in
            try await client.loginMethods()
        }
    }

    func stageConnection(
        serverURLString: String,
        password: String,
        selectedFileID: String?
    ) async throws -> StagedLocalFirstConnection {
        guard !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalFirstError.missingPassword
        }

        return try await withConnectionFailover(serverURLString: serverURLString) { client in
            _ = try await client.loginMethods()
            let response = try await client.loginWithPassword(password: password)
            return try await self.stageAuthenticatedConnection(
                client: client,
                token: response.token,
                selectedFileID: selectedFileID
            )
        }
    }

    func stageOpenIDConnection(
        serverURLString: String,
        selectedFileID: String?,
        browserSession: @escaping ActualOpenIDBrowserSession
    ) async throws -> StagedLocalFirstConnection {
        return try await withConnectionFailover(serverURLString: serverURLString) { client in
            let methods = try await client.loginMethods()
            guard methods.availableLoginMethods.contains(where: { $0.authenticationMethod == .openID }) else {
                throw ActualAPIError.unsupportedAuthenticationMethod
            }

            let token = try await self.openIDAuthenticationCoordinator.authenticate(
                client: client,
                browserSession: browserSession
            )
            return try await self.stageAuthenticatedConnection(
                client: client,
                token: token,
                selectedFileID: selectedFileID
            )
        }
    }

    private func stageAuthenticatedConnection(
        client: any ActualServerConnectionTransport,
        token: String,
        selectedFileID: String?
    ) async throws -> StagedLocalFirstConnection {
        guard !token.isEmpty else {
            throw LocalFirstError.missingSyncToken
        }

        let files = try await client.listUserFiles(token: token).filter { !DemoBudget.isReservedFileID($0.fileID) }
        let budgets = files.map(\.actualBudget)
        // An authenticated account with no files is a successful connection:
        // it routes to the picker's empty state (Create / Import). A stale
        // selection is only an error when other budgets exist to choose from,
        // so it cannot mask the empty case. The file ID identifies it: a sync
        // reset changes the group ID.
        if let selectedFileID,
           !budgets.isEmpty,
           !budgets.contains(where: { $0.localFirstFileID == selectedFileID }) {
            throw LocalFirstError.selectedBudgetUnavailable
        }

        return StagedLocalFirstConnection(
            token: token,
            budgets: budgets,
            remoteFilesByFileID: files.reduce(into: [:]) { cache, file in
                cache[file.fileID] = file
            }
        )
    }

    func commitConnection(_ staged: StagedLocalFirstConnection) throws {
        try keychain.saveActualSyncToken(staged.token)
        // A quiet list refresh still loading is older than this list.
        budgetDiscoveryGeneration &+= 1
        remoteFilesByFileID = staged.remoteFilesByFileID
        cachedBudgets = staged.budgets
    }

    /// `supersedesDiscovery: false` is a quiet refresh of the list: it leaves a
    /// discovery in flight alone, and drops its own result when a discovery,
    /// sign-in or session change starts or finishes meanwhile.
    func loadBudgets(serverURLString: String, supersedesDiscovery: Bool = true) async throws -> [ActualBudget] {
        if supersedesDiscovery { budgetDiscoveryGeneration &+= 1 }
        let identity = budgetDiscoveryGeneration
        let token = try keychain.readActualSyncToken()
        guard let token else {
            throw LocalFirstError.missingSyncToken
        }

        let files = try await withConnectionFailover(serverURLString: serverURLString) { client in
            try await client.listUserFiles(token: token).filter { !DemoBudget.isReservedFileID($0.fileID) }
        }
        try Task.checkCancellation()
        guard identity == budgetDiscoveryGeneration else { throw CancellationError() }
        if supersedesDiscovery { budgetDiscoveryGeneration &+= 1 }
        remoteFilesByFileID = files.reduce(into: [:]) { cache, file in
            cache[file.fileID] = file
        }
        cachedBudgets = files.map(\.actualBudget)
        return cachedBudgets
    }

    func requiresEncryptionPasswordToOpen(_ budget: ActualBudget) throws -> Bool {
        guard let fileID = budget.localFirstFileID else {
            return false
        }
        if DemoBudget.isReservedFileID(fileID) { return false }
        if openedBudgetID == budget.syncID, isOpenBudgetEncrypted {
            return false
        }

        let isDownloaded = fileManager.importedDatabaseExists(fileID: fileID)
        let metadata = try? fileManager.loadMetadata(fileID: fileID)
        let remoteKeyID = remoteFilesByFileID[fileID].flatMap { remote in
            remote.requiresEncryptionPassword ? remote.syncEncryptionKeyID : nil
        }
        // A downloaded copy opens with its own key, whatever key the server has now.
        let keyID = isDownloaded && metadata != nil
            ? metadata?.encryptionKeyID
            : remoteKeyID ?? metadata?.encryptionKeyID
        guard let keyID else {
            return false
        }
        return try keychain.readLocalFirstEncryptionKey(fileID: fileID, keyID: keyID) == nil
    }

    /// Opens `budget` and binds it to the server. A budget already open
    /// refreshes before this returns. Any other budget opens from the copy
    /// on this device, or downloads first, and returns without waiting for
    /// a sync: the app pulls it once presented (`LaunchWarmupCoordinator`),
    /// so being offline or a refused sync never fails the open. The open
    /// budget is replaced only once the new copy is open.
    @discardableResult
    func openBudget(
        _ budget: ActualBudget,
        serverURLString: String,
        encryptionPassword: String? = nil
    ) async throws -> ActualBudget {
        let originalGeneration = budgetSessionGeneration
        guard let fileID = budget.localFirstFileID else {
            throw LocalFirstError.missingBudgetFileID
        }

        guard !DemoBudget.isReservedFileID(fileID) else { throw LocalFirstError.selectedBudgetUnavailable }

        // Reopening would discard the current database actor and caches.
        if isOpen(budgetID: budget.syncID) {
            openedServerURLString = serverURLString
            do {
                try await refresh(budgetID: budget.syncID, serverURLString: serverURLString)
            } catch where BudgetSyncBlock(error) != nil {
                // The copy stays usable; `syncStatus` carries the block.
            }
            return budget
        }

        if fileManager.importedDatabaseExists(fileID: fileID),
           let metadata = try fileManager.loadMetadata(fileID: fileID) {
            fileManager.sweepStaleDownloadStaging(fileID: fileID)
            do {
                try await openImportedBudget(
                    fileID: fileID, metadata: metadata, expectedGeneration: originalGeneration
                )
            } catch LocalFirstError.encryptedBudgetRequiresPassword {
                guard let encryptionPassword,
                      !encryptionPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw LocalFirstError.encryptedBudgetRequiresPassword
                }
                let token = try keychain.readActualSyncToken()
                guard let token else {
                    throw LocalFirstError.missingSyncToken
                }
                let context = try await withConnectionFailover(
                    serverURLString: serverURLString
                ) { client in
                    try await self.encryptionContext(
                        metadata: metadata,
                        client: client,
                        token: token,
                        password: encryptionPassword,
                        expectedGeneration: originalGeneration
                    )
                }
                try await openImportedBudget(
                    fileID: fileID, metadata: metadata,
                    encryptionContext: context, expectedGeneration: originalGeneration
                )
            }
            openedServerURLString = serverURLString
            return budget
        }

        let token = try keychain.readActualSyncToken()
        guard let token else {
            throw LocalFirstError.missingSyncToken
        }

        let fallbackRemote = ActualSyncRemoteFile(
            fileID: fileID,
            groupID: budget.groupId,
            name: budget.name,
            deleted: false,
            encryptKeyID: nil,
            requiresEncryptionPassword: false
        )
        let cachedRemote = remoteFilesByFileID[fileID]
        let stagedArchiveURL = try fileManager.prepareDownloadStaging(fileID: fileID)
        defer { fileManager.cleanupDownloadStaging(at: stagedArchiveURL) }
        let (remote, encryptionContext) = try await withConnectionFailover(
            serverURLString: serverURLString
        ) { client in
            let fileInfo: ActualSyncRemoteFile?
            do {
                fileInfo = try await client.userFileInfo(fileID: fileID, token: token)
            } catch {
                // Transport / gateway / local-network errors propagate so the
                // failover wrapper retries them against the fallback. Other
                // server/app errors stay tolerated as "file info unavailable".
                if LocalFirstActualStore.isFailoverEligible(error) { throw error }
                fileInfo = nil
            }
            let remote = fileInfo ?? cachedRemote ?? fallbackRemote
            guard remote.fileID == fileID else { throw LocalFirstError.invalidDownloadedBudget }
            let encryptionContext = try await self.encryptionContext(
                remote: remote,
                client: client,
                token: token,
                password: encryptionPassword,
                expectedGeneration: originalGeneration
            )
            try await client.downloadUserFile(fileID: fileID, token: token, to: stagedArchiveURL)
            return (remote, encryptionContext)
        }
        try Task.checkCancellation()
        guard originalGeneration == budgetSessionGeneration else { throw CancellationError() }
        BudgetOpenProgress.current?.tick()
        try fileManager.validateStagedDownload(at: stagedArchiveURL)
        if let encryptMeta = remote.encryptMeta {
            guard let encryptionContext else {
                throw LocalFirstError.encryptedBudgetRequiresPassword
            }
            try await fileManager.decryptStagedDownload(
                at: stagedArchiveURL,
                encryptMeta: encryptMeta,
                keyData: encryptionContext.keyData
            )
            try Task.checkCancellation()
            guard originalGeneration == budgetSessionGeneration else { throw CancellationError() }
        }
        let metadata = LocalFirstBudgetMetadata(
            localBudgetID: fileID,
            cloudFileID: fileID,
            groupID: remote.groupID ?? budget.groupId,
            budgetName: remote.name,
            encryptionKeyID: remote.syncEncryptionKeyID,
            nodeID: HybridLogicalClock.makeClientID()
        )
        _ = try await fileManager.importBudgetZip(
            at: stagedArchiveURL,
            remoteFile: remote,
            metadata: metadata
        )
        try Task.checkCancellation()
        guard originalGeneration == budgetSessionGeneration else { throw CancellationError() }
        BudgetOpenProgress.current?.tick()
        try await openImportedBudget(
            fileID: fileID, metadata: metadata,
            encryptionContext: encryptionContext, expectedGeneration: originalGeneration
        )
        BudgetOpenProgress.current?.tick()
        openedServerURLString = serverURLString
        remoteFilesByFileID[fileID] = remote
        return ActualBudget(
            budgetID: fileID, cloudFileId: fileID, groupId: metadata.groupID,
            name: metadata.budgetName, state: budget.state
        )
    }

    func openCachedBudget(_ budget: ActualBudget, expectedGeneration: Int? = nil) async throws -> Bool {
        let expectedGeneration = expectedGeneration ?? budgetSessionGeneration
        guard expectedGeneration == budgetSessionGeneration else { throw CancellationError() }
        guard let fileID = budget.localFirstFileID else {
            throw LocalFirstError.missingBudgetFileID
        }
        guard fileManager.importedDatabaseExists(fileID: fileID) else {
            return false
        }
        let metadata = try LaunchSignpost.measureSync(LaunchStage.budgetMetadataLoad) {
            try fileManager.loadMetadata(fileID: fileID)
        }
        guard let metadata else { return false }

        try await openImportedBudget(fileID: fileID, metadata: metadata, expectedGeneration: expectedGeneration)
        return true
    }

    /// Returns `false` only when this device has no local directory for the
    /// remembered budget. Any present-but-incomplete or invalid cache still
    /// throws so reconnect cannot discard potentially recoverable local data.
    func validateCachedBudgetCanOpen(_ budget: ActualBudget) async throws -> Bool {
        guard let fileID = budget.localFirstFileID else {
            throw LocalFirstError.missingBudgetFileID
        }
        guard try fileManager.cachedBudgetDirectoryExists(fileID: fileID) else {
            return false
        }
        guard fileManager.importedDatabaseExists(fileID: fileID),
              let metadata = try fileManager.loadMetadata(fileID: fileID) else {
            throw LocalFirstError.missingImportedDatabase
        }

        try fileManager.hardenCachedBudget(fileID: fileID)
        _ = try encryptionContext(metadata: metadata)
        let databaseURL = try fileManager.databaseURL(fileID: fileID)
        if let database, database.databaseURL == databaseURL {
            // The store already owns a connection to this exact file; a second
            // write-capable connection would run compatibility writes and can
            // collide with an in-flight write.
            _ = try await AccountSQL.fetchAccountDisplays(in: database)
        } else {
            try BudgetDatabase.validateCachedBudgetReadOnly(at: databaseURL)
        }
        try fileManager.hardenCachedBudget(fileID: fileID)
        return true
    }

    /// `reloadsEverything` is for a sync the user asked for (`pullAndReload`).
    func refresh(budgetID: String, serverURLString: String, reloadsEverything: Bool = false) async throws {
        _ = try requireDatabase(for: budgetID)
        openedServerURLString = serverURLString
        try await walletImport.warmLinksIfNeeded(budgetID: budgetID)
        try await pullAndReload(
            budgetID: budgetID, serverURLString: serverURLString, reloadsEverything: reloadsEverything
        )
    }

    /// Returns the budget as it is open now: after a sync reset its ID is new.
    @discardableResult
    func reimportBudget(
        _ budget: ActualBudget,
        serverURLString: String,
        encryptionPassword: String? = nil
    ) async throws -> ActualBudget {
        if isDemoBudgetActive {
            // Demo mode is local-only; there is no server copy to re-download.
            return budget
        }
        guard let fileID = budget.localFirstFileID else {
            throw LocalFirstError.missingBudgetFileID
        }
        let sourceDatabase = try requireDatabase(for: budget.syncID)
        let sourceGeneration = budgetSessionGeneration
        guard let originalMetadata = try fileManager.loadMetadata(fileID: fileID),
              fileManager.importedDatabaseExists(fileID: fileID) else {
            throw LocalFirstError.missingImportedDatabase
        }
        let token = try keychain.readActualSyncToken()
        guard let token else {
            throw LocalFirstError.missingSyncToken
        }

        let fallbackRemote = ActualSyncRemoteFile(
            fileID: fileID,
            groupID: budget.groupId,
            name: budget.name
        )
        let cachedRemote = remoteFilesByFileID[fileID]
        let workspace = try fileManager.prepareReimportWorkspace(fileID: fileID)
        defer { fileManager.cleanupReimportWorkspace(workspace) }
        let (remote, encryptionContext) = try await withConnectionFailover(
            serverURLString: serverURLString
        ) { client in
            let remote = try await client.userFileInfo(fileID: fileID, token: token)
                ?? cachedRemote
                ?? fallbackRemote
            let encryptionContext = try await self.encryptionContext(
                remote: remote,
                client: client,
                token: token,
                password: encryptionPassword,
                expectedGeneration: sourceGeneration
            )
            try await client.downloadUserFile(fileID: fileID, token: token, to: workspace.archiveURL)
            return (remote, encryptionContext)
        }
        try requireSyncSession(database: sourceDatabase, budgetID: budget.syncID, generation: sourceGeneration)
        try fileManager.reimportCheckpoint(.afterDownload)
        try fileManager.validateStagedDownload(at: workspace.archiveURL)
        try fileManager.reimportCheckpoint(.beforeDecrypt)
        if let encryptMeta = remote.encryptMeta {
            guard let encryptionContext else {
                throw LocalFirstError.encryptedBudgetRequiresPassword
            }
            try await fileManager.decryptStagedDownload(
                at: workspace.archiveURL,
                encryptMeta: encryptMeta,
                keyData: encryptionContext.keyData
            )
            try requireSyncSession(database: sourceDatabase, budgetID: budget.syncID, generation: sourceGeneration)
        }

        let metadata = LocalFirstBudgetMetadata(
            localBudgetID: fileID,
            cloudFileID: fileID,
            groupID: remote.groupID ?? budget.groupId,
            budgetName: remote.name,
            encryptionKeyID: remote.syncEncryptionKeyID,
            nodeID: originalMetadata.nodeID
        )
        _ = try await fileManager.importBudgetZip(
            at: workspace.archiveURL,
            into: workspace,
            metadata: metadata
        )
        try requireSyncSession(database: sourceDatabase, budgetID: budget.syncID, generation: sourceGeneration)
        let validationDatabase = try await BudgetDatabase.open(
            databaseURL: workspace.databaseURL,
            localNodeID: metadata.nodeID
        )
        try await validationDatabase.validateImportedBudget()
        try requireSyncSession(database: sourceDatabase, budgetID: budget.syncID, generation: sourceGeneration)

        // A copy put back after a failed or cancelled reimport is still refused.
        let blockBeforeSwap = syncStatus?.syncBlock
        let closingDatabase = database
        closeOpenBudget()
        let operationID = UUID()
        activeReimportID = operationID
        let commitGeneration = budgetSessionGeneration
        await closingDatabase?.quiesce()
        // A sign-out, server change or other open during the wait owns the files now.
        guard activeReimportID == operationID, commitGeneration == budgetSessionGeneration else {
            throw CancellationError()
        }
        var didSwap = false
        do {
            try Task.checkCancellation()
            try fileManager.commitReimport(workspace, fileID: fileID)
            didSwap = true
            try await openImportedBudget(
                fileID: fileID,
                metadata: metadata,
                encryptionContext: encryptionContext,
                expectedGeneration: commitGeneration
            )
            try Task.checkCancellation()
            guard activeReimportID == operationID, let session else { throw CancellationError() }
            openedServerURLString = serverURLString
            try await pullAndReload(
                budgetID: session.budgetID,
                serverURLString: serverURLString,
                reloadsEverything: true
            )
            try Task.checkCancellation()
            guard activeReimportID == operationID else { throw CancellationError() }
            activeReimportID = nil
            remoteFilesByFileID[fileID] = remote
            return ActualBudget(
                budgetID: fileID, cloudFileId: fileID, groupId: metadata.groupID,
                name: metadata.budgetName, state: nil
            )
        } catch {
            // Only this operation may restore the backup. Logout or a newer
            // session has already taken ownership of the files and selection.
            guard activeReimportID == operationID else { throw error }
            let replacement = database
            closeOpenBudget()
            let rollbackGeneration = budgetSessionGeneration
            // A reset can retire the session without taking the files. An erase
            // or a later swap removes or replaces the live directory itself.
            let liveID = try? fileManager.budgetDirectory(fileID: fileID)
                .resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            #if DEBUG
            testSeams?.reimportRollbackHook?()
            #endif
            await replacement?.quiesce()
            if didSwap {
                guard session?.cloudFileID != fileID, activeReimportID == nil,
                      let liveID, let currentID = try? fileManager.budgetDirectory(fileID: fileID)
                        .resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
                      liveID.isEqual(currentID) else { throw error }
                // A failed rollback keeps the backup; the next open restores it.
                do {
                    try fileManager.rollbackReimport(fileID: fileID)
                } catch {
                    throw LocalFirstError.reimportRollbackFailed
                }
            }
            guard budgetSessionGeneration == rollbackGeneration else { throw error }
            if fileManager.importedDatabaseExists(fileID: fileID) {
                let syncBlock = BudgetSyncBlock(error) ?? blockBeforeSwap
                // An unstructured task is not cancelled with the reimport, so a
                // cancelled one also leaves the old copy open.
                await Task { @MainActor in
                    guard (try? await openImportedBudget(
                        fileID: fileID, metadata: originalMetadata, syncBlock: syncBlock,
                        expectedGeneration: rollbackGeneration
                    )) != nil else { return }
                    openedServerURLString = serverURLString
                    // No sync follows to fill the account lists and the unsynced change count.
                    await budgetLaunch.warmLaunchCaches(budgetID: budget.syncID)
                }.value
            }
            throw error
        }
    }

    func openBudgetForBackgroundDiffIfNeeded(
        _ budget: ActualBudget,
        serverURLString: String
    ) async throws -> Bool {
        if isOpen(budgetID: budget.syncID) {
            return true
        }
        if openedBudgetID != nil {
            reset()
        }
        guard let fileID = budget.localFirstFileID else {
            throw LocalFirstError.missingBudgetFileID
        }
        if fileManager.importedDatabaseExists(fileID: fileID),
           let metadata = try fileManager.loadMetadata(fileID: fileID) {
            try await openImportedBudget(fileID: fileID, metadata: metadata)
            return true
        }

        let opened = try await openBudget(budget, serverURLString: serverURLString)
        // A download becomes the baseline only once synced; otherwise the next
        // run would alert on every change since the server's last upload.
        try await refresh(budgetID: opened.syncID, serverURLString: serverURLString, reloadsEverything: true)
        return false
    }

    func openImportedBudget(
        fileID: String,
        metadata: LocalFirstBudgetMetadata,
        encryptionContext providedEncryptionContext: ActualBudgetEncryptionContext? = nil,
        syncBlock: BudgetSyncBlock? = nil,
        expectedGeneration: Int? = nil
    ) async throws {
        let expectedGeneration = expectedGeneration ?? budgetSessionGeneration
        try Task.checkCancellation()
        guard expectedGeneration == budgetSessionGeneration else { throw CancellationError() }
        try LaunchSignpost.measureSync(LaunchStage.budgetFileHardening) {
            try fileManager.hardenCachedBudget(fileID: fileID)
        }
        let demo = DemoBudget.isReservedFileID(fileID)
        guard demo == DemoBudget.isReservedFileID(metadata.cloudFileID),
              !demo || (metadata.groupID == DemoBudget.groupID && metadata.encryptionKeyID == nil)
        else { throw LocalFirstError.invalidDownloadedBudget }
        let encryptionContext = try providedEncryptionContext ?? encryptionContext(metadata: metadata)
        let launchFiles = try fileManager.launchSnapshotFiles(fileID: fileID)
        let databaseURL = try fileManager.databaseURL(fileID: fileID)
        let database = try await LaunchSignpost.measure(LaunchStage.budgetDatabaseInit) {
            try await BudgetDatabase.open(
                databaseURL: databaseURL,
                localNodeID: metadata.nodeID,
                beforeBudgetDataMutation: {
                    _ = try LaunchSignpost.measureSync(LaunchStage.launchSnapshotRevisionAdvance) {
                        try launchFiles.advanceRevision()
                    }
                }
            )
        }
        guard expectedGeneration == budgetSessionGeneration else { throw CancellationError() }
        // Older builds queued edits to a restored demo. Keep the applied edits.
        if demo { _ = try await database.drainAllPendingLocalSyncMessages() }
        // Opening SQLite creates sidecar files, so the excluded-from-backup and
        // file-protection pass runs again over what the open produced.
        try LaunchSignpost.measureSync(LaunchStage.budgetFileHardening) {
            try fileManager.hardenCachedBudget(fileID: fileID)
        }
        let localClockWallTime = await database.localClockTimestamp.flatMap { SyncTimestamp.parse($0)?.wallTime }
        try Task.checkCancellation()
        guard expectedGeneration == budgetSessionGeneration else { throw CancellationError() }
        let closingDatabase = self.database
        if closingDatabase != nil { closeOpenBudget() }
        budgetSessionGeneration &+= 1
        let opening = BudgetSession(
            database: database,
            generation: budgetSessionGeneration,
            budgetID: metadata.groupID ?? metadata.cloudFileID,
            cloudFileID: metadata.cloudFileID,
            groupID: metadata.groupID,
            nodeID: metadata.nodeID,
            localClockWallTime: localClockWallTime,
            encryptionContext: encryptionContext,
            launchFiles: launchFiles,
            syncBlock: syncBlock
        )
        session = opening
        // The month supplies the first frame's currency. Account balances and
        // groups, payees and diagnostics load later in `warmLaunchCaches`.

        func requireCurrentOpening() throws {
            try requireSyncSession(database: database, budgetID: opening.budgetID, generation: opening.generation)
            guard session === opening else { throw CancellationError() }
        }

        // A commit still running on the replaced copy finishes first, so going
        // straight back to that budget does not wait on its SQLite lock.
        await closingDatabase?.quiesce()
        // A cancelled caller still owes the live opening its sync configuration.
        guard session === opening else { throw CancellationError() }
        await LaunchSignpost.measure(LaunchStage.syncClientConfiguration) {
            await syncClient.configure(
                LocalFirstSyncConfiguration(
                    fileID: metadata.cloudFileID,
                    groupID: metadata.groupID,
                    nodeID: metadata.nodeID,
                    encryptionKeyID: encryptionContext?.keyID,
                    encryptionContext: encryptionContext
                ),
                generation: opening.generation
            )
        }
        try requireCurrentOpening()
        #if DEBUG
        await testSeams?.budgetOpenSuspension?()
        try requireCurrentOpening()
        #endif

        // Seed the first Budget frame before foreground sync begins. A valid
        // materialized projection is authoritative for its unchanged revision;
        // only a miss runs the existing live calculation.
        await LaunchSignpost.measure(LaunchStage.budgetSeedMonth) {
            await budgetLaunch.seedBudgetForLaunch(
                in: opening,
                preferredCalendarMonth: YearMonth(date: Date()).rawValue
            )
        }
        try requireCurrentOpening()
        cacheCoherence.publishOpenedSession(budgetID: opening.budgetID)
    }

    func encryptionContext(metadata: LocalFirstBudgetMetadata) throws -> ActualBudgetEncryptionContext? {
        guard let keyID = metadata.encryptionKeyID else {
            return nil
        }
        guard let keyData = try keychain.readLocalFirstEncryptionKey(
            fileID: metadata.cloudFileID,
            keyID: keyID
        ) else {
            throw LocalFirstError.encryptedBudgetRequiresPassword
        }
        return ActualBudgetEncryptionContext(keyID: keyID, keyData: keyData)
    }

    func encryptionContext(
        metadata: LocalFirstBudgetMetadata,
        client: any ActualServerConnectionTransport,
        token: String,
        password: String,
        expectedGeneration: Int? = nil
    ) async throws -> ActualBudgetEncryptionContext {
        guard let keyID = metadata.encryptionKeyID else {
            throw LocalFirstError.invalidEncryptionKey
        }
        let keyResponse = try await client.userKey(fileID: metadata.cloudFileID, token: token)
        let context = try ActualBudgetCrypto.validateUserKeyResponse(
            keyResponse,
            password: password
        )
        guard context.keyID == keyID else {
            throw LocalFirstError.invalidEncryptionKey
        }
        try Task.checkCancellation()
        if let expectedGeneration, expectedGeneration != budgetSessionGeneration { throw CancellationError() }
        try keychain.saveLocalFirstEncryptionKey(
            context.keyData,
            fileID: metadata.cloudFileID,
            keyID: keyID
        )
        return context
    }

    func encryptionContext(
        remote: ActualSyncRemoteFile,
        client: any ActualServerConnectionTransport,
        token: String,
        password: String?,
        expectedGeneration: Int? = nil
    ) async throws -> ActualBudgetEncryptionContext? {
        guard remote.requiresEncryptionPassword else {
            return nil
        }
        guard let keyID = remote.syncEncryptionKeyID else {
            throw LocalFirstError.invalidEncryptionKey
        }
        if let keyData = try keychain.readLocalFirstEncryptionKey(fileID: remote.fileID, keyID: keyID) {
            return ActualBudgetEncryptionContext(keyID: keyID, keyData: keyData)
        }
        guard let password, !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalFirstError.encryptedBudgetRequiresPassword
        }

        let keyResponse = try await client.userKey(fileID: remote.fileID, token: token)
        let context = try ActualBudgetCrypto.validateUserKeyResponse(
            keyResponse,
            password: password
        )
        guard context.keyID == keyID else {
            throw LocalFirstError.invalidEncryptionKey
        }
        try Task.checkCancellation()
        if let expectedGeneration, expectedGeneration != budgetSessionGeneration { throw CancellationError() }
        try keychain.saveLocalFirstEncryptionKey(context.keyData, fileID: remote.fileID, keyID: keyID)
        return context
    }

}
