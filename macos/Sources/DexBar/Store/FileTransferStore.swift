import AppKit
import DexBarCore
import Foundation
import Observation

public enum FileSortField: String, CaseIterable, Identifiable, Sendable {
    case name = "名称"
    case size = "大小"
    case date = "修改时间"

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class FileTransferStore {
    public var currentPath: String = "/sdcard/Download"
    public var backStack: [String] = []
    public var forwardStack: [String] = []
    public var items: [PhoneFileItem] = []
    public var selectedIDs: Set<String> = []
    public var searchQuery: String = ""
    public var sortField: FileSortField = .name
    public var sortAscending: Bool = true
    public var showHiddenFiles: Bool = false
    public var isLoading: Bool = false
    public var errorMessage: String?
    public var bannerMessage: String?
    public var storageInfo: PhoneStorageInfo?
    public var customShortcuts: [PhoneShortcutFolder] = []
    public var tasks: [FileTransferTask] = []
    public var isTransferPanelExpanded: Bool = true
    public var defaultDownloadDirectory: URL
    public var thumbnails: [String: NSImage] = [:]

    public static let quickOpenMaxBytes: Int64 = 30 * 1024 * 1024

    public let fileService: AdbFileService
    public let thumbnailService: PhoneThumbnailService
    private let configBridge: ConfigBridge?

    private var activeSerial: String?
    private var isWindowVisible: Bool = false
    private var loadGeneration: Int = 0
    private var queueProcessorTask: Task<Void, Never>?
    private var currentTransferTask: Task<Void, Error>?
    private var currentTransferID: UUID?

    private var thumbnailOrder: [String] = []
    private var thumbnailPendingQueue: [PhoneFileItem] = []
    private var thumbnailInFlightPaths: Set<String> = []
    private var thumbnailTasks: [String: Task<Void, Never>] = [:]
    private let maxConcurrentThumbnails = 2
    private let maxInMemoryThumbnails = 200

    public init(tools: DexToolPaths, configBridge: ConfigBridge? = nil) {
        self.fileService = AdbFileService(tools: tools)
        self.thumbnailService = PhoneThumbnailService(tools: tools)
        self.configBridge = configBridge
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        self.defaultDownloadDirectory = downloads
        if let configBridge {
            let builtInPaths = Set(PhoneShortcutFolder.standardFolders.map(\.path))
            self.customShortcuts = configBridge.loadCustomFileShortcuts().filter { !builtInPaths.contains($0.path) }
        }
    }

    public var shortcuts: [PhoneShortcutFolder] {
        PhoneShortcutFolder.standardFolders + customShortcuts
    }

    public func isBuiltInShortcut(path: String) -> Bool {
        let normalized = AdbFileService.normalizeRemotePath(path)
        return PhoneShortcutFolder.standardFolders.contains { $0.path == normalized }
    }

    public func isCustomShortcut(path: String) -> Bool {
        let normalized = AdbFileService.normalizeRemotePath(path)
        return customShortcuts.contains { $0.path == normalized }
    }

    public var isCurrentPathInSidebar: Bool {
        isBuiltInShortcut(path: currentPath) || isCustomShortcut(path: currentPath)
    }

    public func addCustomShortcut(title: String, path: String) {
        let normalizedPath = AdbFileService.normalizeRemotePath(path)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty
            ? (normalizedPath == "/" ? "/" : URL(fileURLWithPath: normalizedPath).lastPathComponent)
            : trimmedTitle

        if isBuiltInShortcut(path: normalizedPath) {
            showBanner("「\(displayTitle)」已在默认侧边栏中")
            return
        }

        if let idx = customShortcuts.firstIndex(where: { $0.path == normalizedPath }) {
            customShortcuts[idx] = PhoneShortcutFolder(
                title: displayTitle,
                path: normalizedPath,
                systemImage: "folder",
                isCustom: true
            )
        } else {
            customShortcuts.append(PhoneShortcutFolder(
                title: displayTitle,
                path: normalizedPath,
                systemImage: "folder",
                isCustom: true
            ))
        }
        configBridge?.saveCustomFileShortcuts(customShortcuts)
        showBanner("已添加到侧边栏「\(displayTitle)」")
    }

    public func removeCustomShortcut(path: String) {
        let normalizedPath = AdbFileService.normalizeRemotePath(path)
        let before = customShortcuts.count
        customShortcuts.removeAll { $0.path == normalizedPath }
        guard customShortcuts.count != before else { return }
        configBridge?.saveCustomFileShortcuts(customShortcuts)
        showBanner("已从侧边栏移除")
    }

    public func toggleCurrentPathShortcut() {
        let normalized = AdbFileService.normalizeRemotePath(currentPath)
        guard !isBuiltInShortcut(path: normalized) else { return }
        if isCustomShortcut(path: normalized) {
            removeCustomShortcut(path: normalized)
        } else {
            let defaultTitle = normalized == "/" ? "/" : URL(fileURLWithPath: normalized).lastPathComponent
            addCustomShortcut(title: defaultTitle, path: normalized)
        }
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }
    public var canGoUp: Bool { AdbFileService.normalizeRemotePath(currentPath) != "/" }

    public var activeTaskCount: Int {
        tasks.filter { $0.status.isActive }.count
    }

    public func toggleSort(by field: FileSortField) {
        if sortField == field {
            sortAscending.toggle()
        } else {
            sortField = field
            sortAscending = (field == .name)
        }
    }

    public var displayedItems: [PhoneFileItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = q.isEmpty
            ? items
            : items.filter { $0.name.localizedCaseInsensitiveContains(q) }

        return filtered.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let cmp: ComparisonResult
            switch sortField {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name)
            case .date:
                let d1 = lhs.modifiedDate ?? .distantPast
                let d2 = rhs.modifiedDate ?? .distantPast
                if d1 == d2 {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = d1 < d2 ? .orderedAscending : .orderedDescending
                }
            case .size:
                if lhs.sizeBytes == rhs.sizeBytes {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lhs.sizeBytes < rhs.sizeBytes ? .orderedAscending : .orderedDescending
                }
            }
            if sortAscending {
                return cmp == .orderedAscending
            } else {
                return cmp == .orderedDescending
            }
        }
    }

    public var pathBreadcrumbs: [(title: String, path: String)] {
        let normalized = AdbFileService.normalizeRemotePath(currentPath)
        if normalized == "/sdcard" {
            return [("内部存储", "/sdcard")]
        }
        if normalized.hasPrefix("/sdcard/") {
            var crumbs: [(String, String)] = [("内部存储", "/sdcard")]
            let suffix = String(normalized.dropFirst("/sdcard/".count))
            var running = "/sdcard"
            for comp in suffix.split(separator: "/") {
                running += "/\(comp)"
                crumbs.append((String(comp), running))
            }
            return crumbs
        }
        var crumbs: [(String, String)] = [("/", "/")]
        var running = ""
        for comp in normalized.split(separator: "/") {
            running += "/\(comp)"
            crumbs.append((String(comp), running))
        }
        return crumbs
    }

    // MARK: - Device & Window Lifecycle

    public func syncDevice(_ device: PhoneDevice?) {
        let newSerial = device?.serial
        guard newSerial != activeSerial else { return }
        activeSerial = newSerial

        if newSerial == nil {
            items = []
            selectedIDs = []
            storageInfo = nil
            errorMessage = nil
            cancelPendingThumbnails()
            thumbnails.removeAll()
            thumbnailOrder.removeAll()
            cancelAllActiveTasks()
            return
        }

        if isWindowVisible {
            Task {
                await reloadAllForConnectedDevice()
            }
        }
    }

    public func setWindowVisible(_ visible: Bool) {
        isWindowVisible = visible
        if visible, activeSerial != nil {
            Task {
                await reloadAllForConnectedDevice()
            }
        } else if !visible {
            cancelPendingThumbnails()
            thumbnails.removeAll()
            thumbnailOrder.removeAll()
        }
    }

    private func reloadAllForConnectedDevice() async {
        guard let serial = activeSerial else { return }
        await refreshCurrentDirectory()
        storageInfo = await fileService.fetchStorageInfo(serial: serial)
    }

    // MARK: - Thumbnails

    public func requestThumbnail(for item: PhoneFileItem) {
        guard item.isImageFile,
              activeSerial != nil,
              thumbnails[item.path] == nil,
              !thumbnailInFlightPaths.contains(item.path),
              !thumbnailPendingQueue.contains(where: { $0.path == item.path }) else {
            return
        }
        thumbnailPendingQueue.append(item)
        pumpThumbnailQueue()
    }

    public func clearThumbnailCache() {
        cancelPendingThumbnails()
        thumbnails.removeAll()
        thumbnailOrder.removeAll()
        let svc = thumbnailService
        Task.detached(priority: .utility) {
            svc.clearDiskCache()
        }
    }

    private func cancelPendingThumbnails() {
        thumbnailPendingQueue.removeAll()
        for (_, task) in thumbnailTasks {
            task.cancel()
        }
        thumbnailTasks.removeAll()
        thumbnailInFlightPaths.removeAll()
    }

    private func pumpThumbnailQueue() {
        guard activeTaskCount == 0, let serial = activeSerial else { return }
        while thumbnailInFlightPaths.count < maxConcurrentThumbnails, !thumbnailPendingQueue.isEmpty {
            let item = thumbnailPendingQueue.removeFirst()
            guard thumbnails[item.path] == nil, !thumbnailInFlightPaths.contains(item.path) else {
                continue
            }
            thumbnailInFlightPaths.insert(item.path)
            let svc = thumbnailService
            let task = Task { [weak self] in
                let data = await svc.fetchThumbnailData(serial: serial, item: item)
                guard !Task.isCancelled else { return }
                let image = data.flatMap { NSImage(data: $0) }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.thumbnailInFlightPaths.remove(item.path)
                    self.thumbnailTasks.removeValue(forKey: item.path)
                    if let image {
                        self.storeInMemoryThumbnail(image, forPath: item.path)
                    }
                    self.pumpThumbnailQueue()
                }
            }
            thumbnailTasks[item.path] = task
        }
    }

    private func storeInMemoryThumbnail(_ image: NSImage, forPath path: String) {
        thumbnails[path] = image
        thumbnailOrder.removeAll { $0 == path }
        thumbnailOrder.append(path)
        while thumbnailOrder.count > maxInMemoryThumbnails {
            let oldest = thumbnailOrder.removeFirst()
            thumbnails.removeValue(forKey: oldest)
        }
    }

    // MARK: - Navigation

    public func navigate(to path: String, recordHistory: Bool = true) {
        let normalized = AdbFileService.normalizeRemotePath(path)
        if recordHistory && normalized != currentPath {
            backStack.append(currentPath)
            forwardStack.removeAll()
        }
        currentPath = normalized
        selectedIDs.removeAll()
        searchQuery = ""
        cancelPendingThumbnails()
        Task { await refreshCurrentDirectory() }
    }

    public func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(currentPath)
        currentPath = previous
        selectedIDs.removeAll()
        cancelPendingThumbnails()
        Task { await refreshCurrentDirectory() }
    }

    public func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentPath)
        currentPath = next
        selectedIDs.removeAll()
        cancelPendingThumbnails()
        Task { await refreshCurrentDirectory() }
    }

    public func goUp() {
        guard canGoUp else { return }
        let parent = AdbFileService.parentRemotePath(of: currentPath)
        navigate(to: parent)
    }

    public func refreshCurrentDirectory() async {
        guard let serial = activeSerial else {
            items = []
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        let targetPath = currentPath

        isLoading = true
        errorMessage = nil
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }

        do {
            let fetched = try await fileService.listDirectory(
                serial: serial,
                path: targetPath,
                showHidden: showHiddenFiles
            )
            guard generation == loadGeneration, targetPath == currentPath else { return }
            items = fetched
        } catch {
            guard generation == loadGeneration, targetPath == currentPath else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func listSubdirectories(at path: String) async throws -> [PhoneFileItem] {
        guard let serial = activeSerial else {
            throw AdbFileError.commandFailed("手机未连接")
        }
        let all = try await fileService.listDirectory(serial: serial, path: path, showHidden: false)
        return all.filter(\.isDirectory)
    }

    public func copyCurrentPathToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(currentPath, forType: .string)
        showBanner("已复制路径：\(currentPath)")
    }

    public func canQuickOpen(_ item: PhoneFileItem) -> Bool {
        !item.isDirectory && item.sizeBytes <= Self.quickOpenMaxBytes
    }

    public func openWithMacApp(item: PhoneFileItem) {
        guard !item.isDirectory, let serial = activeSerial else { return }
        let mtime = Int64(item.modifiedDate?.timeIntervalSince1970 ?? 0)
        let previewRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("DexBarPreview", isDirectory: true)
            .appendingPathComponent("\(serial.hashValue)-\(item.sizeBytes)-\(mtime)", isDirectory: true)
        let localURL = previewRoot.appendingPathComponent(item.name)

        if FileManager.default.fileExists(atPath: localURL.path) {
            NSWorkspace.shared.open(localURL)
            showBanner("已使用系统默认应用打开「\(item.name)」")
            return
        }

        try? FileManager.default.createDirectory(at: previewRoot, withIntermediateDirectories: true)
        let task = FileTransferTask(
            direction: .download,
            fileName: item.name,
            localURL: localURL,
            remotePath: item.path,
            isDirectory: false,
            totalBytes: item.sizeBytes,
            status: .running(progress: 0, detail: "准备打开")
        )
        tasks.append(task)
        isTransferPanelExpanded = true
        let taskID = task.id

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.fileService.pull(
                    serial: serial,
                    remotePath: item.path,
                    localDestinationURL: localURL
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.updateTaskProgressIfRunning(id: taskID, progress: progress)
                    }
                }
                self.updateTask(id: taskID, status: .completed)
                NSWorkspace.shared.open(localURL)
                self.showBanner("已使用系统默认应用打开「\(item.name)」")
            } catch {
                self.updateTask(id: taskID, status: .failed(error.localizedDescription))
                self.errorMessage = "打开失败：\(error.localizedDescription)"
            }
        }
    }

    public func toggleShowHiddenFiles() {
        showHiddenFiles.toggle()
        Task { await refreshCurrentDirectory() }
    }

    // MARK: - File Management

    public func createFolder(named name: String) async {
        guard let serial = activeSerial else { return }
        do {
            _ = try await fileService.createDirectory(serial: serial, parentPath: currentPath, name: name)
            showBanner("已创建文件夹「\(name)」")
            await refreshCurrentDirectory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func rename(item: PhoneFileItem, to newName: String) async {
        guard let serial = activeSerial else { return }
        do {
            _ = try await fileService.renameItem(serial: serial, oldPath: item.path, newName: newName)
            showBanner("已重命名为「\(newName)」")
            await refreshCurrentDirectory()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func delete(items targetItems: [PhoneFileItem]) async {
        guard let serial = activeSerial, !targetItems.isEmpty else { return }
        do {
            try await fileService.deleteItems(serial: serial, paths: targetItems.map(\.path))
            selectedIDs.subtract(targetItems.map(\.id))
            showBanner("已删除 \(targetItems.count) 个项目")
            await refreshCurrentDirectory()
            storageInfo = await fileService.fetchStorageInfo(serial: serial)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Transfer Queue

    public func enqueueUploads(urls: [URL], to remoteDirectory: String? = nil) {
        guard activeSerial != nil else { return }
        let targetDir = AdbFileService.normalizeRemotePath(remoteDirectory ?? currentPath)
        let fm = FileManager.default
        var added = 0

        for url in urls where url.isFileURL {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let task = FileTransferTask(
                direction: .upload,
                fileName: url.lastPathComponent,
                localURL: url,
                remotePath: AdbFileService.joinRemotePath(targetDir, url.lastPathComponent),
                isDirectory: isDir.boolValue,
                status: .queued
            )
            tasks.append(task)
            added += 1
        }

        if added > 0 {
            isTransferPanelExpanded = true
            processQueueIfNeeded()
        }
    }

    public func enqueueDownloads(items targetItems: [PhoneFileItem], to destinationFolder: URL? = nil) {
        guard activeSerial != nil, !targetItems.isEmpty else { return }
        let folder = destinationFolder ?? defaultDownloadDirectory
        var reservedPaths = Set(tasks.filter { $0.status.isActive }.map { $0.localURL.path })

        for item in targetItems {
            let localURL = Self.uniqueLocalURL(forFileName: item.name, in: folder, reservedPaths: reservedPaths)
            reservedPaths.insert(localURL.path)
            let task = FileTransferTask(
                direction: .download,
                fileName: item.name,
                localURL: localURL,
                remotePath: item.path,
                isDirectory: item.isDirectory,
                totalBytes: item.sizeBytes,
                status: .queued
            )
            tasks.append(task)
        }

        isTransferPanelExpanded = true
        processQueueIfNeeded()
    }

    /// Executes an immediate pull into a temporary file for Finder drag-out (`NSItemProvider`).
    public func pullForDragExport(item: PhoneFileItem) async throws -> URL {
        guard let serial = activeSerial else {
            throw AdbFileError.commandFailed("手机未连接")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DexBarDrag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let destination = tempDir.appendingPathComponent(item.name)

        let transferTask = FileTransferTask(
            direction: .download,
            fileName: item.name,
            localURL: destination,
            remotePath: item.path,
            isDirectory: item.isDirectory,
            status: .running(progress: 0, detail: "拖出导出中")
        )
        tasks.append(transferTask)
        isTransferPanelExpanded = true
        let taskID = transferTask.id

        do {
            try await fileService.pull(serial: serial, remotePath: item.path, localDestinationURL: destination) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.updateTask(id: taskID, status: .running(progress: progress, detail: "拖出导出中"))
                }
            }
            updateTask(id: taskID, status: .completed)
            return destination
        } catch {
            updateTask(id: taskID, status: .failed(error.localizedDescription))
            throw error
        }
    }

    public func cancelTask(id: UUID) {
        if id == currentTransferID {
            updateTask(id: id, status: .cancelled)
            currentTransferTask?.cancel()
            return
        }
        if let idx = tasks.firstIndex(where: { $0.id == id }), tasks[idx].status == .queued {
            tasks[idx].status = .cancelled
        }
    }

    public func retryTask(id: UUID) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        switch tasks[idx].status {
        case .failed, .cancelled:
            tasks[idx].status = .queued
            processQueueIfNeeded()
        default:
            break
        }
    }

    public func clearFinishedTasks() {
        tasks.removeAll { $0.status.isTerminal }
    }

    public func revealInFinder(task: FileTransferTask) {
        if FileManager.default.fileExists(atPath: task.localURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([task.localURL])
        } else {
            NSWorkspace.shared.open(task.localURL.deletingLastPathComponent())
        }
    }

    public func cancelAllAndCleanupForTermination() async {
        let runningDownloadURLs: [URL] = tasks.compactMap { task in
            guard case .running = task.status,
                  task.direction == .download,
                  !task.isDirectory else {
                return nil
            }
            return task.localURL
        }
        cancelPendingThumbnails()
        cancelAllActiveTasks()

        if let activeTask = currentTransferTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    _ = try? await activeTask.value
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
                await group.next()
                group.cancelAll()
            }
        }

        for url in runningDownloadURLs {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func cancelAllActiveTasks() {
        currentTransferTask?.cancel()
        for idx in tasks.indices where tasks[idx].status.isActive {
            tasks[idx].status = .cancelled
        }
    }

    private func processQueueIfNeeded() {
        guard queueProcessorTask == nil else { return }
        queueProcessorTask = Task { [weak self] in
            defer {
                self?.queueProcessorTask = nil
                self?.pumpThumbnailQueue()
            }
            while let self, let nextIndex = self.tasks.firstIndex(where: { $0.status == .queued }) {
                guard let serial = self.activeSerial else {
                    self.cancelAllActiveTasks()
                    break
                }
                let taskItem = self.tasks[nextIndex]
                await self.executeTransfer(taskItem, serial: serial)
            }
        }
    }

    private func executeTransfer(_ item: FileTransferTask, serial: String) async {
        currentTransferID = item.id
        updateTask(id: item.id, status: .running(progress: 0, detail: nil))

        let worker = Task<Void, Error> { [fileService, weak self] in
            switch item.direction {
            case .upload:
                let parentDir = AdbFileService.parentRemotePath(of: item.remotePath)
                try await fileService.push(
                    serial: serial,
                    localURL: item.localURL,
                    remoteDirectory: parentDir
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.updateTaskProgressIfRunning(id: item.id, progress: progress)
                    }
                }
            case .download:
                try await fileService.pull(
                    serial: serial,
                    remotePath: item.remotePath,
                    localDestinationURL: item.localURL
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.updateTaskProgressIfRunning(id: item.id, progress: progress)
                    }
                }
            }
        }

        currentTransferTask = worker

        var byteMonitorTask: Task<Void, Never>?
        if item.direction == .download, !item.isDirectory, item.totalBytes > 0 {
            let localPath = item.localURL.path
            let expectedBytes = item.totalBytes
            let taskID = item.id
            byteMonitorTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard !Task.isCancelled else { break }
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
                       let written = attrs[.size] as? Int64, written > 0 {
                        let ratio = min(0.99, Double(written) / Double(expectedBytes))
                        await MainActor.run { [weak self] in
                            self?.updateTaskProgressIfRunning(id: taskID, progress: ratio)
                        }
                    }
                }
            }
        }
        defer { byteMonitorTask?.cancel() }

        do {
            try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            if isTaskCancelled(id: item.id) {
                updateTask(id: item.id, status: .cancelled)
                cleanupIncompleteDownload(item)
            } else {
                updateTask(id: item.id, status: .completed)
                if item.direction == .upload {
                    let parentDir = AdbFileService.parentRemotePath(of: item.remotePath)
                    if parentDir == AdbFileService.normalizeRemotePath(currentPath) {
                        await refreshCurrentDirectory()
                    }
                    storageInfo = await fileService.fetchStorageInfo(serial: serial)
                }
            }
        } catch is CancellationError {
            updateTask(id: item.id, status: .cancelled)
            cleanupIncompleteDownload(item)
        } catch let err as AdbFileError where err == .cancelled {
            updateTask(id: item.id, status: .cancelled)
            cleanupIncompleteDownload(item)
        } catch {
            if isTaskCancelled(id: item.id) {
                updateTask(id: item.id, status: .cancelled)
                cleanupIncompleteDownload(item)
            } else {
                updateTask(id: item.id, status: .failed(error.localizedDescription))
            }
        }

        currentTransferTask = nil
        currentTransferID = nil
    }

    private func cleanupIncompleteDownload(_ item: FileTransferTask) {
        guard item.direction == .download, !item.isDirectory else { return }
        try? FileManager.default.removeItem(at: item.localURL)
    }

    private func isTaskCancelled(id: UUID) -> Bool {
        tasks.first(where: { $0.id == id })?.status == .cancelled
    }

    private func updateTask(id: UUID, status: TransferStatus) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].status = status
    }

    private func updateTaskProgressIfRunning(id: UUID, progress: Double?) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        if case .running(let existing, let detail) = tasks[idx].status {
            let next: Double?
            if let progress, let existing {
                next = max(existing, progress)
            } else {
                next = progress ?? existing
            }
            tasks[idx].status = .running(progress: next, detail: detail)
        }
    }

    private func showBanner(_ message: String) {
        bannerMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self?.bannerMessage == message {
                self?.bannerMessage = nil
            }
        }
    }

    public static func uniqueLocalURL(
        forFileName fileName: String,
        in directory: URL,
        reservedPaths: Set<String> = []
    ) -> URL {
        let fm = FileManager.default
        let initial = directory.appendingPathComponent(fileName)
        if !fm.fileExists(atPath: initial.path) && !reservedPaths.contains(initial.path) {
            return initial
        }

        let base = initial.deletingPathExtension().lastPathComponent
        let ext = initial.pathExtension
        var counter = 1
        while counter < 10_000 {
            let candidateName = ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) && !reservedPaths.contains(candidate.path) {
                return candidate
            }
            counter += 1
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(fileName)")
    }
}
