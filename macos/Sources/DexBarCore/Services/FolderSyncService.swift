import Foundation

public struct FolderSyncExecutionOutput: Sendable {
    public let result: FolderSyncResult
    public let updatedBaseline: FolderSyncBaseline
    public let newMacRollback: SyncRollbackSnapshot?
    public let newPhoneRollback: SyncRollbackSnapshot?
}

public final class FolderSyncService: Sendable {
    public static let timestampToleranceSeconds: Int64 = 2

    public let fileService: AdbFileService

    public init(fileService: AdbFileService) {
        self.fileService = fileService
    }

    // MARK: - Pure Filtering & Planning (unit-testable)

    public static func shouldIgnore(relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/")
        guard !components.isEmpty else { return true }
        for rawComp in components {
            let comp = String(rawComp)
            if comp == ".DS_Store" ||
                comp == "Thumbs.db" ||
                comp == ".Trashes" ||
                comp == ".Spotlight-V100" ||
                comp == ".fseventsd" ||
                comp == ".TemporaryItems" ||
                comp.hasPrefix("._") {
                return true
            }
        }
        return false
    }

    public static func buildPlan(
        macFiles: [String: SyncFileEntry],
        phoneFiles: [String: SyncFileEntry],
        baseline: FolderSyncBaseline,
        direction: FolderSyncDirection,
        macRoot: URL,
        phoneRoot: String
    ) -> (actions: [SyncPlanAction], skippedCount: Int) {
        let normalizedPhoneRoot = AdbFileService.normalizeRemotePath(phoneRoot)
        let allPaths = Set(macFiles.keys).union(phoneFiles.keys).sorted()
        var actions: [SyncPlanAction] = []
        var skippedCount = 0

        for relPath in allPaths {
            if shouldIgnore(relativePath: relPath) { continue }
            let macEntry = macFiles[relPath]
            let phoneEntry = phoneFiles[relPath]
            let baseEntry = baseline.entries[relPath]

            let localURL = macRoot.appendingPathComponent(relPath)
            let remotePath = AdbFileService.joinRemotePath(normalizedPhoneRoot, relPath)

            switch (macEntry, phoneEntry) {
            case (let mac?, nil):
                switch direction {
                case .macToPhone, .bidirectionalNewest:
                    actions.append(.upload(
                        relativePath: relPath,
                        localURL: localURL,
                        remotePath: remotePath,
                        sizeBytes: mac.sizeBytes,
                        overwritesExisting: false,
                        existingPhoneModifiedEpoch: nil
                    ))
                case .phoneToMac:
                    // Safe rule: never delete Mac-only files.
                    skippedCount += 1
                }

            case (nil, let phone?):
                switch direction {
                case .phoneToMac, .bidirectionalNewest:
                    actions.append(.download(
                        relativePath: relPath,
                        remotePath: remotePath,
                        localURL: localURL,
                        sizeBytes: phone.sizeBytes,
                        remoteModifiedEpoch: phone.modifiedEpoch,
                        overwritesExisting: false,
                        existingMacModifiedEpoch: nil
                    ))
                case .macToPhone:
                    // Safe rule: never delete Phone-only files.
                    skippedCount += 1
                }

            case (let mac?, let phone?):
                if isInSync(mac: mac, phone: phone, baseline: baseEntry) {
                    skippedCount += 1
                    continue
                }

                let macChangedSinceBase = hasChanged(entry: mac, expectedSize: baseEntry?.sizeBytes, expectedEpoch: baseEntry?.macModifiedEpoch)
                let phoneChangedSinceBase = hasChanged(entry: phone, expectedSize: baseEntry?.sizeBytes, expectedEpoch: baseEntry?.phoneModifiedEpoch)

                switch direction {
                case .macToPhone:
                    let macIsNewer = mac.modifiedEpoch > phone.modifiedEpoch + timestampToleranceSeconds
                    let sameTimeDiffSize = abs(mac.modifiedEpoch - phone.modifiedEpoch) <= timestampToleranceSeconds && mac.sizeBytes != phone.sizeBytes
                    if macIsNewer || sameTimeDiffSize || (baseEntry != nil && macChangedSinceBase && !phoneChangedSinceBase) {
                        actions.append(.upload(
                            relativePath: relPath,
                            localURL: localURL,
                            remotePath: remotePath,
                            sizeBytes: mac.sizeBytes,
                            overwritesExisting: true,
                            existingPhoneModifiedEpoch: phone.modifiedEpoch
                        ))
                    } else {
                        skippedCount += 1
                    }

                case .phoneToMac:
                    let phoneIsNewer = phone.modifiedEpoch > mac.modifiedEpoch + timestampToleranceSeconds
                    let sameTimeDiffSize = abs(phone.modifiedEpoch - mac.modifiedEpoch) <= timestampToleranceSeconds && phone.sizeBytes != mac.sizeBytes
                    if phoneIsNewer || sameTimeDiffSize || (baseEntry != nil && phoneChangedSinceBase && !macChangedSinceBase) {
                        actions.append(.download(
                            relativePath: relPath,
                            remotePath: remotePath,
                            localURL: localURL,
                            sizeBytes: phone.sizeBytes,
                            remoteModifiedEpoch: phone.modifiedEpoch,
                            overwritesExisting: true,
                            existingMacModifiedEpoch: mac.modifiedEpoch
                        ))
                    } else {
                        skippedCount += 1
                    }

                case .bidirectionalNewest:
                    if baseEntry != nil && macChangedSinceBase && !phoneChangedSinceBase {
                        actions.append(.upload(
                            relativePath: relPath,
                            localURL: localURL,
                            remotePath: remotePath,
                            sizeBytes: mac.sizeBytes,
                            overwritesExisting: true,
                            existingPhoneModifiedEpoch: phone.modifiedEpoch
                        ))
                    } else if baseEntry != nil && phoneChangedSinceBase && !macChangedSinceBase {
                        actions.append(.download(
                            relativePath: relPath,
                            remotePath: remotePath,
                            localURL: localURL,
                            sizeBytes: phone.sizeBytes,
                            remoteModifiedEpoch: phone.modifiedEpoch,
                            overwritesExisting: true,
                            existingMacModifiedEpoch: mac.modifiedEpoch
                        ))
                    } else if phone.modifiedEpoch > mac.modifiedEpoch + timestampToleranceSeconds {
                        actions.append(.download(
                            relativePath: relPath,
                            remotePath: remotePath,
                            localURL: localURL,
                            sizeBytes: phone.sizeBytes,
                            remoteModifiedEpoch: phone.modifiedEpoch,
                            overwritesExisting: true,
                            existingMacModifiedEpoch: mac.modifiedEpoch
                        ))
                    } else {
                        // Mac is newer, or within 2s tolerance with different size -> prefer Mac deterministically
                        actions.append(.upload(
                            relativePath: relPath,
                            localURL: localURL,
                            remotePath: remotePath,
                            sizeBytes: mac.sizeBytes,
                            overwritesExisting: true,
                            existingPhoneModifiedEpoch: phone.modifiedEpoch
                        ))
                    }
                }

            case (nil, nil):
                break
            }
        }

        return (actions, skippedCount)
    }

    private static func isInSync(mac: SyncFileEntry, phone: SyncFileEntry, baseline: SyncBaselineEntry?) -> Bool {
        if mac.sizeBytes == phone.sizeBytes && abs(mac.modifiedEpoch - phone.modifiedEpoch) <= timestampToleranceSeconds {
            return true
        }
        if let base = baseline,
           mac.sizeBytes == base.sizeBytes,
           phone.sizeBytes == base.sizeBytes,
           abs(mac.modifiedEpoch - base.macModifiedEpoch) <= timestampToleranceSeconds,
           abs(phone.modifiedEpoch - base.phoneModifiedEpoch) <= timestampToleranceSeconds {
            return true
        }
        return false
    }

    private static func hasChanged(entry: SyncFileEntry, expectedSize: Int64?, expectedEpoch: Int64?) -> Bool {
        guard let expectedSize, let expectedEpoch else { return true }
        return entry.sizeBytes != expectedSize || abs(entry.modifiedEpoch - expectedEpoch) > timestampToleranceSeconds
    }

    // MARK: - Local Scanning

    public func scanLocalDirectory(at rootURL: URL) throws -> [String: SyncFileEntry] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: rootURL.path, isDirectory: &isDir) {
            return [:]
        }
        guard isDir.boolValue else {
            throw AdbFileError.commandFailed("Mac 路径不是文件夹：\(rootURL.path)")
        }

        let standardizedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot.path + "/"

        guard let enumerator = fm.enumerator(
            at: standardizedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsPackageDescendants]
        ) else {
            return [:]
        }

        var result: [String: SyncFileEntry] = [:]
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            let resolvedPath = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolvedPath.hasPrefix(rootPrefix) else { continue }
            let relPath = String(resolvedPath.dropFirst(rootPrefix.count))
            guard !relPath.isEmpty, !Self.shouldIgnore(relativePath: relPath) else { continue }

            let size = Int64(values?.fileSize ?? 0)
            let mtime = Int64((values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970)
            result[relPath] = SyncFileEntry(relativePath: relPath, sizeBytes: max(0, size), modifiedEpoch: mtime)
        }
        return result
    }

    // MARK: - Sync Execution

    public func executeSync(
        pair: FolderSyncPair,
        direction: FolderSyncDirection,
        serial: String,
        baseline: FolderSyncBaseline,
        backupRootURL: URL,
        onProgress: @escaping @Sendable (FolderSyncProgress) -> Void
    ) async throws -> FolderSyncExecutionOutput {
        let macRoot = URL(fileURLWithPath: pair.macPath)
        let phoneRoot = AdbFileService.normalizeRemotePath(pair.phonePath)

        onProgress(FolderSyncProgress(pairID: pair.id, phase: "正在扫描 Mac 与手机目录…"))
        let macFiles = try scanLocalDirectory(at: macRoot)
        let phoneList = try await fileService.listFilesRecursively(serial: serial, rootPath: phoneRoot)
        let phoneFiles = Dictionary(uniqueKeysWithValues: phoneList.map { ($0.relativePath, $0) })

        if Task.isCancelled { throw AdbFileError.cancelled }

        let (actions, skippedCount) = Self.buildPlan(
            macFiles: macFiles,
            phoneFiles: phoneFiles,
            baseline: baseline,
            direction: direction,
            macRoot: macRoot,
            phoneRoot: phoneRoot
        )

        var updatedBaseline = baseline
        // Keep baseline fresh for skipped files that exist on both sides
        for (relPath, macEntry) in macFiles {
            if let phoneEntry = phoneFiles[relPath],
               Self.isInSync(mac: macEntry, phone: phoneEntry, baseline: baseline.entries[relPath]) {
                updatedBaseline.entries[relPath] = SyncBaselineEntry(
                    sizeBytes: macEntry.sizeBytes,
                    macModifiedEpoch: macEntry.modifiedEpoch,
                    phoneModifiedEpoch: phoneEntry.modifiedEpoch
                )
            }
        }

        if actions.isEmpty {
            return FolderSyncExecutionOutput(
                result: FolderSyncResult(uploadedCount: 0, downloadedCount: 0, skippedCount: skippedCount),
                updatedBaseline: updatedBaseline,
                newMacRollback: nil,
                newPhoneRollback: nil
            )
        }

        let fm = FileManager.default
        let pairBackupDir = Self.pairBackupDirectory(pairID: pair.id, backupRootURL: backupRootURL)
        let stagingMacDir = pairBackupDir.appendingPathComponent("mac-staging-\(UUID().uuidString)", isDirectory: true)
        let stagingPhoneDir = pairBackupDir.appendingPathComponent("phone-staging-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: stagingMacDir)
            try? fm.removeItem(at: stagingPhoneDir)
        }

        var macOverwritten: [SyncRollbackFileRecord] = []
        var macAdded: [String] = []
        var phoneOverwritten: [SyncRollbackFileRecord] = []
        var phoneAdded: [String] = []

        var uploadedCount = 0
        var downloadedCount = 0
        var failedFiles: [String] = []
        var uploadedRelPaths: [String] = []

        let total = actions.count
        for (idx, action) in actions.enumerated() {
            if Task.isCancelled { throw AdbFileError.cancelled }

            let fileName = URL(fileURLWithPath: action.relativePath).lastPathComponent
            let baseFraction = Double(idx) / Double(total)

            do {
                switch action {
                case .upload(let relPath, let localURL, let remotePath, _, let overwritesExisting, let existingPhoneEpoch):
                    var backedUpPhoneRecord: SyncRollbackFileRecord?
                    if overwritesExisting {
                        onProgress(FolderSyncProgress(
                            pairID: pair.id,
                            phase: "正在备份手机旧文件…",
                            currentFileName: fileName,
                            completedItems: idx,
                            totalItems: total,
                            fraction: baseFraction
                        ))
                        let backupDest = stagingPhoneDir.appendingPathComponent(relPath)
                        try fm.createDirectory(at: backupDest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try await fileService.pull(serial: serial, remotePath: remotePath, localDestinationURL: backupDest) { _ in }
                        backedUpPhoneRecord = SyncRollbackFileRecord(
                            relativePath: relPath,
                            backupRelativePath: relPath,
                            originalModifiedEpoch: existingPhoneEpoch
                        )
                    }

                    let remoteParent = AdbFileService.parentRemotePath(of: remotePath)
                    try await fileService.ensureRemoteDirectory(serial: serial, path: remoteParent)

                    onProgress(FolderSyncProgress(
                        pairID: pair.id,
                        phase: "正在上传到手机…",
                        currentFileName: fileName,
                        completedItems: idx,
                        totalItems: total,
                        fraction: baseFraction
                    ))
                    try await fileService.push(serial: serial, localURL: localURL, remoteDirectory: remoteParent) { fileProgress in
                        let combined = (Double(idx) + (fileProgress ?? 0)) / Double(total)
                        onProgress(FolderSyncProgress(
                            pairID: pair.id,
                            phase: "正在上传到手机…",
                            currentFileName: fileName,
                            completedItems: idx,
                            totalItems: total,
                            fraction: min(0.99, combined)
                        ))
                    }
                    if let record = backedUpPhoneRecord {
                        phoneOverwritten.append(record)
                    } else {
                        phoneAdded.append(relPath)
                    }
                    uploadedCount += 1
                    uploadedRelPaths.append(relPath)

                case .download(let relPath, let remotePath, let localURL, let sizeBytes, let remoteEpoch, let overwritesExisting, let existingMacEpoch):
                    var backedUpMacRecord: SyncRollbackFileRecord?
                    if overwritesExisting && fm.fileExists(atPath: localURL.path) {
                        let backupDest = stagingMacDir.appendingPathComponent(relPath)
                        try fm.createDirectory(at: backupDest.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if fm.fileExists(atPath: backupDest.path) {
                            try fm.removeItem(at: backupDest)
                        }
                        try fm.copyItem(at: localURL, to: backupDest)
                        backedUpMacRecord = SyncRollbackFileRecord(
                            relativePath: relPath,
                            backupRelativePath: relPath,
                            originalModifiedEpoch: existingMacEpoch
                        )
                    }

                    try fm.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)

                    onProgress(FolderSyncProgress(
                        pairID: pair.id,
                        phase: "正在下载到 Mac…",
                        currentFileName: fileName,
                        completedItems: idx,
                        totalItems: total,
                        fraction: baseFraction
                    ))
                    try await fileService.pull(serial: serial, remotePath: remotePath, localDestinationURL: localURL) { fileProgress in
                        let combined = (Double(idx) + (fileProgress ?? 0)) / Double(total)
                        onProgress(FolderSyncProgress(
                            pairID: pair.id,
                            phase: "正在下载到 Mac…",
                            currentFileName: fileName,
                            completedItems: idx,
                            totalItems: total,
                            fraction: min(0.99, combined)
                        ))
                    }
                    // Align Mac mtime to phone's mtime so subsequent syncs treat them as equal
                    let remoteDate = Date(timeIntervalSince1970: TimeInterval(remoteEpoch))
                    try? fm.setAttributes([.modificationDate: remoteDate], ofItemAtPath: localURL.path)

                    if let record = backedUpMacRecord {
                        macOverwritten.append(record)
                    } else {
                        macAdded.append(relPath)
                    }
                    updatedBaseline.entries[relPath] = SyncBaselineEntry(
                        sizeBytes: sizeBytes,
                        macModifiedEpoch: remoteEpoch,
                        phoneModifiedEpoch: remoteEpoch
                    )
                    downloadedCount += 1
                }
            } catch let err as AdbFileError where err == .cancelled {
                throw err
            } catch is CancellationError {
                throw AdbFileError.cancelled
            } catch {
                failedFiles.append("\(fileName): \(error.localizedDescription)")
            }
        }

        // Refresh remote mtimes for uploaded files so Android FUSE mtime shifts don't cause re-sync loops
        if !uploadedRelPaths.isEmpty {
            if let refreshedRemote = try? await fileService.listFilesRecursively(serial: serial, rootPath: phoneRoot) {
                let remoteMap = Dictionary(uniqueKeysWithValues: refreshedRemote.map { ($0.relativePath, $0) })
                for relPath in uploadedRelPaths {
                    if let macEntry = macFiles[relPath], let remoteEntry = remoteMap[relPath] {
                        updatedBaseline.entries[relPath] = SyncBaselineEntry(
                            sizeBytes: macEntry.sizeBytes,
                            macModifiedEpoch: macEntry.modifiedEpoch,
                            phoneModifiedEpoch: remoteEntry.modifiedEpoch
                        )
                    }
                }
            }
        }

        // Commit rollback snapshots atomically only for sides that were actually modified
        var newMacRollback: SyncRollbackSnapshot?
        if downloadedCount > 0 && (!macOverwritten.isEmpty || !macAdded.isEmpty) {
            let finalMacDir = Self.targetBackupDirectory(pairID: pair.id, target: .mac, backupRootURL: backupRootURL)
            try Self.replaceDirectory(at: finalMacDir, withStagingDir: stagingMacDir)
            newMacRollback = SyncRollbackSnapshot(
                target: .mac,
                createdAt: Date(),
                overwrittenFiles: macOverwritten,
                addedRelativePaths: macAdded
            )
        }

        var newPhoneRollback: SyncRollbackSnapshot?
        if uploadedCount > 0 && (!phoneOverwritten.isEmpty || !phoneAdded.isEmpty) {
            let finalPhoneDir = Self.targetBackupDirectory(pairID: pair.id, target: .phone, backupRootURL: backupRootURL)
            try Self.replaceDirectory(at: finalPhoneDir, withStagingDir: stagingPhoneDir)
            newPhoneRollback = SyncRollbackSnapshot(
                target: .phone,
                createdAt: Date(),
                overwrittenFiles: phoneOverwritten,
                addedRelativePaths: phoneAdded
            )
        }

        onProgress(FolderSyncProgress(
            pairID: pair.id,
            phase: "同步完成",
            completedItems: total,
            totalItems: total,
            fraction: 1.0
        ))

        return FolderSyncExecutionOutput(
            result: FolderSyncResult(
                uploadedCount: uploadedCount,
                downloadedCount: downloadedCount,
                skippedCount: skippedCount,
                failedFiles: failedFiles
            ),
            updatedBaseline: updatedBaseline,
            newMacRollback: newMacRollback,
            newPhoneRollback: newPhoneRollback
        )
    }

    // MARK: - Rollback Execution

    public func rollbackMac(
        pair: FolderSyncPair,
        snapshot: SyncRollbackSnapshot,
        backupRootURL: URL,
        baseline: FolderSyncBaseline,
        onProgress: @escaping @Sendable (FolderSyncProgress) -> Void
    ) throws -> FolderSyncBaseline {
        let fm = FileManager.default
        let macRoot = URL(fileURLWithPath: pair.macPath)
        let backupDir = Self.targetBackupDirectory(pairID: pair.id, target: .mac, backupRootURL: backupRootURL)

        let total = max(1, snapshot.totalAffectedCount)
        var completed = 0
        var updatedBaseline = baseline

        for record in snapshot.overwrittenFiles {
            let src = backupDir.appendingPathComponent(record.backupRelativePath)
            let dest = macRoot.appendingPathComponent(record.relativePath)
            let name = dest.lastPathComponent

            onProgress(FolderSyncProgress(
                pairID: pair.id,
                phase: "正在回档 Mac 文件…",
                currentFileName: name,
                completedItems: completed,
                totalItems: total,
                fraction: Double(completed) / Double(total)
            ))

            if fm.fileExists(atPath: src.path) {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: src, to: dest)
                if let epoch = record.originalModifiedEpoch {
                    let date = Date(timeIntervalSince1970: TimeInterval(epoch))
                    try? fm.setAttributes([.modificationDate: date], ofItemAtPath: dest.path)
                }
            }
            updatedBaseline.entries.removeValue(forKey: record.relativePath)
            completed += 1
        }

        for relPath in snapshot.addedRelativePaths {
            let target = macRoot.appendingPathComponent(relPath)
            let name = target.lastPathComponent
            onProgress(FolderSyncProgress(
                pairID: pair.id,
                phase: "正在移除上次新增的 Mac 文件…",
                currentFileName: name,
                completedItems: completed,
                totalItems: total,
                fraction: Double(completed) / Double(total)
            ))
            if fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
            }
            updatedBaseline.entries.removeValue(forKey: relPath)
            completed += 1
        }

        try? fm.removeItem(at: backupDir)

        onProgress(FolderSyncProgress(
            pairID: pair.id,
            phase: "Mac 回档完成",
            completedItems: total,
            totalItems: total,
            fraction: 1.0
        ))

        return updatedBaseline
    }

    public func rollbackPhone(
        pair: FolderSyncPair,
        snapshot: SyncRollbackSnapshot,
        serial: String,
        backupRootURL: URL,
        baseline: FolderSyncBaseline,
        onProgress: @escaping @Sendable (FolderSyncProgress) -> Void
    ) async throws -> FolderSyncBaseline {
        let fm = FileManager.default
        let phoneRoot = AdbFileService.normalizeRemotePath(pair.phonePath)
        let backupDir = Self.targetBackupDirectory(pairID: pair.id, target: .phone, backupRootURL: backupRootURL)

        let total = max(1, snapshot.totalAffectedCount)
        var completed = 0
        var updatedBaseline = baseline

        for record in snapshot.overwrittenFiles {
            if Task.isCancelled { throw AdbFileError.cancelled }
            let src = backupDir.appendingPathComponent(record.backupRelativePath)
            let remoteDest = AdbFileService.joinRemotePath(phoneRoot, record.relativePath)
            let remoteParent = AdbFileService.parentRemotePath(of: remoteDest)
            let name = src.lastPathComponent

            onProgress(FolderSyncProgress(
                pairID: pair.id,
                phase: "正在回档手机文件…",
                currentFileName: name,
                completedItems: completed,
                totalItems: total,
                fraction: Double(completed) / Double(total)
            ))

            if fm.fileExists(atPath: src.path) {
                try await fileService.ensureRemoteDirectory(serial: serial, path: remoteParent)
                try await fileService.push(serial: serial, localURL: src, remoteDirectory: remoteParent) { _ in }
            }
            updatedBaseline.entries.removeValue(forKey: record.relativePath)
            completed += 1
        }

        if !snapshot.addedRelativePaths.isEmpty {
            if Task.isCancelled { throw AdbFileError.cancelled }
            onProgress(FolderSyncProgress(
                pairID: pair.id,
                phase: "正在移除上次新增的手机文件…",
                completedItems: completed,
                totalItems: total,
                fraction: Double(completed) / Double(total)
            ))
            let remotePaths = snapshot.addedRelativePaths.map { AdbFileService.joinRemotePath(phoneRoot, $0) }
            try await fileService.deleteItems(serial: serial, paths: remotePaths)
            for relPath in snapshot.addedRelativePaths {
                updatedBaseline.entries.removeValue(forKey: relPath)
            }
        }

        try? fm.removeItem(at: backupDir)

        onProgress(FolderSyncProgress(
            pairID: pair.id,
            phase: "手机回档完成",
            completedItems: total,
            totalItems: total,
            fraction: 1.0
        ))

        return updatedBaseline
    }

    public func removeAllBackups(pairID: UUID, backupRootURL: URL) {
        let dir = Self.pairBackupDirectory(pairID: pairID, backupRootURL: backupRootURL)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Backup Path Helpers

    public static func pairBackupDirectory(pairID: UUID, backupRootURL: URL) -> URL {
        backupRootURL.appendingPathComponent(pairID.uuidString, isDirectory: true)
    }

    public static func targetBackupDirectory(pairID: UUID, target: SyncRollbackTarget, backupRootURL: URL) -> URL {
        pairBackupDirectory(pairID: pairID, backupRootURL: backupRootURL)
            .appendingPathComponent(target.rawValue, isDirectory: true)
    }

    private static func replaceDirectory(at destination: URL, withStagingDir staging: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        if fm.fileExists(atPath: staging.path) {
            try fm.moveItem(at: staging, to: destination)
        } else {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        }
    }
}
