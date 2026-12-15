import AppKit
import DexBarCore
import SwiftUI
import UniformTypeIdentifiers

struct FileTransferView: View {
    let store: DexStore
    @Bindable var fileStore: FileTransferStore

    @State private var isDropTargeted = false
    @State private var isShowingNewFolderSheet = false
    @State private var newFolderName = ""
    @State private var isShowingAddShortcutSheet = false
    @State private var customShortcutTitle = ""
    @State private var customShortcutPath = ""
    @State private var itemToRename: PhoneFileItem?
    @State private var renameText = ""
    @State private var itemsToDelete: [PhoneFileItem] = []
    @State private var isShowingDeleteConfirm = false
    @State private var isShowingSyncPairSheet = false
    @State private var editingSyncPair: FolderSyncPair?
    @State private var syncPairToDelete: FolderSyncPair?

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private var selectedItems: [PhoneFileItem] {
        fileStore.displayedItems.filter { fileStore.selectedIDs.contains($0.id) }
    }

    var body: some View {
        Group {
            if let device = store.device {
                HSplitView {
                    sidebar(device: device)
                        .frame(minWidth: 185, idealWidth: 205, maxWidth: 240)

                    Group {
                        if let selectedPair = fileStore.selectedSyncPair {
                            FolderSyncDetailView(
                                pair: selectedPair,
                                fileStore: fileStore,
                                onEdit: { openEditSyncPairSheet(selectedPair) },
                                onRequestDelete: { syncPairToDelete = selectedPair }
                            )
                        } else {
                            VStack(spacing: 0) {
                                toolbar
                                Divider()
                                statusBanner
                                multiSelectionBar
                                fileListArea
                                if !fileStore.tasks.isEmpty {
                                    transferQueuePanel
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                }
                            }
                            .background(Color(nsColor: .textBackgroundColor))
                        }
                    }
                    .frame(minWidth: 620)
                }
            } else {
                disconnectedView
            }
        }
        .frame(minWidth: 840, minHeight: 540)
        .background(.ultraThinMaterial)
        .onAppear {
            fileStore.setWindowVisible(true)
        }
        .onDisappear {
            fileStore.setWindowVisible(false)
        }
        .sheet(isPresented: $isShowingNewFolderSheet) {
            newFolderSheet
        }
        .sheet(isPresented: $isShowingAddShortcutSheet) {
            addShortcutSheet
        }
        .sheet(isPresented: $isShowingSyncPairSheet) {
            FolderSyncEditorSheet(
                fileStore: fileStore,
                editingPair: editingSyncPair,
                initialPhonePath: fileStore.currentPath,
                onDismiss: { isShowingSyncPairSheet = false }
            )
        }
        .sheet(item: $itemToRename) { item in
            renameSheet(for: item)
        }
        .alert(
            "确认删除同步项",
            isPresented: Binding(
                get: { syncPairToDelete != nil },
                set: { if !$0 { syncPairToDelete = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                syncPairToDelete = nil
            }
            Button("删除", role: .destructive) {
                if let target = syncPairToDelete {
                    syncPairToDelete = nil
                    fileStore.deleteSyncPair(id: target.id)
                }
            }
        } message: {
            if let target = syncPairToDelete {
                Text("确定要删除同步项「\(target.name)」吗？仅会移除此同步配置及回档缓存，不会删除 Mac 或手机上的任何文件。")
            }
        }
        .alert("确认删除", isPresented: $isShowingDeleteConfirm) {
            Button("取消", role: .cancel) {
                itemsToDelete = []
            }
            Button("删除", role: .destructive) {
                let targets = itemsToDelete
                itemsToDelete = []
                Task { await fileStore.delete(items: targets) }
            }
        } message: {
            if itemsToDelete.count == 1, let first = itemsToDelete.first {
                Text("确定要从手机中永久删除「\(first.name)」吗？此操作不可撤销。")
            } else {
                Text("确定要从手机中永久删除选中的 \(itemsToDelete.count) 个项目吗？此操作不可撤销。")
            }
        }
    }

    // MARK: - Disconnected State

    private var disconnectedView: some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone.slash")
                .font(.system(size: 36))
                .foregroundStyle(.tertiary)
            Text("未连接手机")
                .font(.system(size: 16, weight: .semibold))
            Text("请通过 USB 数据线或无线调试连接手机后再进行文件传输")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            Button("重新检测连接") {
                Task { await store.refreshDevice(loadAppsIfNeeded: true) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sidebar

    private func sidebar(device: PhoneDevice) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Device header card
            HStack(spacing: 10) {
                Image(systemName: "iphone")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(device.modelName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text(device.transport.rawValue)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(device.transport == .usb ? Color(red: 0.12, green: 0.52, blue: 0.22) : .blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(device.transport == .usb ? Color.green.opacity(0.16) : Color.blue.opacity(0.16))
                            )
                    }

                    if let battery = device.batteryLevel {
                        HStack(spacing: 4) {
                            Image(systemName: battery >= 20 ? "battery.75" : "battery.25")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text("\(battery)%")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
                    )
            )
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()

            // Shortcuts
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("常用目录")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            openAddShortcutSheet()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("添加自定义侧边目录")
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 4)

                    ForEach(fileStore.shortcuts) { folder in
                        let isSelected = fileStore.selectedSyncPairID == nil
                            && AdbFileService.normalizeRemotePath(fileStore.currentPath) == folder.path
                        SidebarFolderRow(
                            folder: folder,
                            isSelected: isSelected,
                            onSelect: {
                                fileStore.navigate(to: folder.path)
                            },
                            onRemove: folder.isCustom ? {
                                fileStore.removeCustomShortcut(path: folder.path)
                            } : nil
                        )
                        .contextMenu {
                            if folder.isCustom {
                                Button("移出侧边栏", role: .destructive) {
                                    fileStore.removeCustomShortcut(path: folder.path)
                                }
                            }
                        }
                    }

                    Divider()
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)

                    // Folder Sync section
                    HStack {
                        Text("双端同步")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            openAddSyncPairSheet()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("添加双端同步目录")
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)

                    if fileStore.syncPairs.isEmpty {
                        Button {
                            openAddSyncPairSheet()
                        } label: {
                            Text("点击 + 添加同步目录")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        ForEach(fileStore.syncPairs) { pair in
                            SidebarSyncPairRow(
                                pair: pair,
                                isSelected: fileStore.selectedSyncPairID == pair.id,
                                isSyncing: fileStore.activeSyncPairID == pair.id,
                                onSelect: {
                                    fileStore.selectSyncPair(id: pair.id)
                                }
                            )
                            .contextMenu {
                                Button("从 Mac 更新到手机") {
                                    fileStore.selectSyncPair(id: pair.id)
                                    fileStore.triggerManualSync(pairID: pair.id, direction: .macToPhone)
                                }
                                .disabled(fileStore.isAnySyncRunning)

                                Button("从手机更新到 Mac") {
                                    fileStore.selectSyncPair(id: pair.id)
                                    fileStore.triggerManualSync(pairID: pair.id, direction: .phoneToMac)
                                }
                                .disabled(fileStore.isAnySyncRunning)

                                Divider()

                                Button(pair.autoSyncEnabled ? "关闭自动同步" : "开启自动同步") {
                                    fileStore.setAutoSync(pairID: pair.id, enabled: !pair.autoSyncEnabled)
                                }

                                Button("编辑…") {
                                    openEditSyncPairSheet(pair)
                                }
                                .disabled(fileStore.activeSyncPairID == pair.id)

                                Divider()

                                Button("删除同步项…", role: .destructive) {
                                    syncPairToDelete = pair
                                }
                                .disabled(fileStore.activeSyncPairID == pair.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            Spacer(minLength: 8)

            // Storage info
            if let storage = fileStore.storageInfo {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("手机存储")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((storage.usageRatio * 100).rounded()))%")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: storage.usageRatio)
                        .progressViewStyle(.linear)
                        .tint(storage.usageRatio > 0.9 ? .red : .accentColor)
                    Text("\(PhoneFileItem.formatBytes(storage.usedBytes)) / \(PhoneFileItem.formatBytes(storage.totalBytes))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .background(Color.primary.opacity(0.025))
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            // Compact Back / Forward pill
            HStack(spacing: 0) {
                Button {
                    fileStore.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(fileStore.canGoBack ? Color.primary : Color.secondary.opacity(0.35))
                .disabled(!fileStore.canGoBack)
                .help("后退")

                Divider()
                    .frame(height: 14)

                Button {
                    fileStore.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(fileStore.canGoForward ? Color.primary : Color.secondary.opacity(0.35))
                .disabled(!fileStore.canGoForward)
                .help("前进")
            }
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                    )
            )

            // Breadcrumb pill + copy path
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        let crumbs = fileStore.pathBreadcrumbs
                        ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            Button {
                                fileStore.navigate(to: crumb.path)
                            } label: {
                                Text(crumb.title)
                                    .font(.system(size: 12, weight: index == crumbs.count - 1 ? .semibold : .regular))
                                    .foregroundStyle(index == crumbs.count - 1 ? .primary : .secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 6)
                }

                Button {
                    fileStore.copyCurrentPathToPasteboard()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("复制当前完整路径：\(fileStore.currentPath)")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            // Search box
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("搜索文件", text: $fileStore.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !fileStore.searchQuery.isEmpty {
                    Button {
                        fileStore.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(width: 148)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                    )
            )

            // Primary blue Upload button
            Button {
                pickFilesToUpload()
            } label: {
                Text("上传")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.accentColor)
                    )
            }
            .buttonStyle(.plain)
            .help("选择 Mac 文件或文件夹上传到当前目录")

            // Compact icon actions
            HStack(spacing: 4) {
                Button {
                    fileStore.toggleCurrentPathShortcut()
                } label: {
                    Image(systemName: fileStore.isCurrentPathInSidebar ? "star.fill" : "star")
                        .font(.system(size: 12))
                        .foregroundStyle(fileStore.isCurrentPathInSidebar ? Color.orange : Color.secondary)
                        .frame(width: 26, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                                )
                        )
                }
                .buttonStyle(.plain)
                .disabled(fileStore.isBuiltInShortcut(path: fileStore.currentPath))
                .opacity(fileStore.isBuiltInShortcut(path: fileStore.currentPath) ? 0.45 : 1)
                .help(
                    fileStore.isBuiltInShortcut(path: fileStore.currentPath)
                        ? "当前目录为默认侧边目录"
                        : (fileStore.isCustomShortcut(path: fileStore.currentPath) ? "从侧边栏移除当前目录" : "将当前目录收藏到侧边栏")
                )

                Button {
                    newFolderName = ""
                    isShowingNewFolderSheet = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.8))
                        .frame(width: 26, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("新建文件夹")

                Button {
                    Task { await fileStore.refreshCurrentDirectory() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary.opacity(0.8))
                        .frame(width: 26, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("刷新当前目录")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - Banner & Multi-Selection Bar

    @ViewBuilder
    private var statusBanner: some View {
        if let err = fileStore.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.system(size: 12))
                Text(err)
                    .font(.system(size: 11.5))
                    .lineLimit(2)
                Spacer()
                Button("关闭") {
                    fileStore.errorMessage = nil
                }
                .font(.system(size: 11))
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.red.opacity(0.1))
            Divider()
        } else if let msg = fileStore.bannerMessage {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 12))
                Text(msg)
                    .font(.system(size: 11.5))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.green.opacity(0.08))
            Divider()
        }
    }

    @ViewBuilder
    private var multiSelectionBar: some View {
        let targets = selectedItems
        if targets.count > 1 {
            HStack(spacing: 10) {
                Text("已选中 \(targets.count) 个项目")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    pickDestinationAndDownload(items: targets)
                } label: {
                    Label("传到 Mac (\(targets.count))…", systemImage: "square.and.arrow.down")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)

                Button(role: .destructive) {
                    itemsToDelete = targets
                    isShowingDeleteConfirm = true
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.system(size: 11.5))
                }
                .controlSize(.small)

                Button("取消选择") {
                    fileStore.selectedIDs.removeAll()
                }
                .font(.system(size: 11))
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.08))
            Divider()
        }
    }

    // MARK: - File List

    private var fileListArea: some View {
        ZStack {
            if fileStore.isLoading && fileStore.items.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取手机目录...")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if fileStore.displayedItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: fileStore.searchQuery.isEmpty ? "folder" : "magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(fileStore.searchQuery.isEmpty ? "当前目录为空" : "没有匹配的文件")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    if fileStore.searchQuery.isEmpty {
                        Text("可将 Mac 上的文件或文件夹直接拖入此处上传")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    // Column headers
                    HStack(spacing: 8) {
                        SortableColumnHeader(
                            title: "名称",
                            field: .name,
                            alignment: .leading,
                            activeField: fileStore.sortField,
                            ascending: fileStore.sortAscending
                        ) {
                            fileStore.toggleSort(by: .name)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        SortableColumnHeader(
                            title: "大小",
                            field: .size,
                            alignment: .trailing,
                            activeField: fileStore.sortField,
                            ascending: fileStore.sortAscending
                        ) {
                            fileStore.toggleSort(by: .size)
                        }
                        .frame(width: 72, alignment: .trailing)

                        SortableColumnHeader(
                            title: "修改时间",
                            field: .date,
                            alignment: .trailing,
                            activeField: fileStore.sortField,
                            ascending: fileStore.sortAscending
                        ) {
                            fileStore.toggleSort(by: .date)
                        }
                        .frame(width: 118, alignment: .trailing)

                        Spacer()
                            .frame(width: 84)
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.02))

                    Divider()

                    List(selection: $fileStore.selectedIDs) {
                        ForEach(fileStore.displayedItems) { item in
                            FileRowView(
                                item: item,
                                thumbnail: fileStore.thumbnails[item.path],
                                formattedDate: item.modifiedDate.map { dateFormatter.string(from: $0) } ?? "--",
                                isSelected: fileStore.selectedIDs.contains(item.id),
                                onDownloadWithPicker: {
                                    pickDestinationAndDownload(items: [item])
                                },
                                onQuickOpen: item.isDirectory ? nil : {
                                    fileStore.openWithMacApp(item: item)
                                },
                                onDelete: {
                                    itemsToDelete = [item]
                                    isShowingDeleteConfirm = true
                                }
                            )
                            .tag(item.id)
                            .task(id: item.id) {
                                if item.isImageFile {
                                    fileStore.requestThumbnail(for: item)
                                }
                            }
                            .itemProvider {
                                makeDragItemProvider(for: item)
                            }
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                    .contextMenu(forSelectionType: PhoneFileItem.ID.self) { ids in
                        selectionContextMenu(for: ids)
                    } primaryAction: { ids in
                        handlePrimaryAction(for: ids)
                    }
                }
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.accentColor.opacity(0.10))
                    .overlay(
                        VStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(Color.accentColor)
                            Text("松开以上传到 \(fileStore.currentPath)")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private func resolveItems(for ids: Set<PhoneFileItem.ID>) -> [PhoneFileItem] {
        fileStore.displayedItems.filter { ids.contains($0.id) }
    }

    private func handlePrimaryAction(for ids: Set<PhoneFileItem.ID>) {
        let matched = resolveItems(for: ids)
        guard !matched.isEmpty else { return }
        if matched.count == 1, let single = matched.first {
            if single.isDirectory {
                fileStore.navigate(to: single.path)
            } else if fileStore.canQuickOpen(single) {
                fileStore.openWithMacApp(item: single)
            } else {
                pickDestinationAndDownload(items: [single])
            }
        } else {
            pickDestinationAndDownload(items: matched)
        }
    }

    @ViewBuilder
    private func selectionContextMenu(for ids: Set<PhoneFileItem.ID>) -> some View {
        let matched = resolveItems(for: ids)
        if matched.count == 1, let item = matched.first {
            if item.isDirectory {
                Button("打开文件夹") {
                    fileStore.navigate(to: item.path)
                }
                if !fileStore.isBuiltInShortcut(path: item.path) {
                    if fileStore.isCustomShortcut(path: item.path) {
                        Button("从侧边栏移除") {
                            fileStore.removeCustomShortcut(path: item.path)
                        }
                    } else {
                        Button("添加到侧边栏") {
                            fileStore.addCustomShortcut(title: item.name, path: item.path)
                        }
                    }
                }
            } else {
                Button("用 Mac 默认应用打开") {
                    fileStore.openWithMacApp(item: item)
                }
            }
            Button("传到 Mac（选择位置）…") {
                pickDestinationAndDownload(items: [item])
            }
            Button("快速下载到「下载」文件夹") {
                fileStore.enqueueDownloads(items: [item])
            }
            Divider()
            Button("重命名…") {
                renameText = item.name
                itemToRename = item
            }
            Button("复制手机路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            }
            Divider()
            Button("删除", role: .destructive) {
                itemsToDelete = [item]
                isShowingDeleteConfirm = true
            }
        } else if matched.count > 1 {
            Button("传到 Mac（\(matched.count) 项，选择位置）…") {
                pickDestinationAndDownload(items: matched)
            }
            Button("快速下载到「下载」文件夹（\(matched.count) 项）") {
                fileStore.enqueueDownloads(items: matched)
            }
            Divider()
            Button("删除（\(matched.count) 项）", role: .destructive) {
                itemsToDelete = matched
                isShowingDeleteConfirm = true
            }
        }
    }

    // MARK: - Transfer Queue Panel (Floating Capsule Card)

    private var transferQueuePanel: some View {
        let runningTask = fileStore.tasks.first {
            if case .running = $0.status { return true }
            return false
        }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        fileStore.isTransferPanelExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: fileStore.activeTaskCount > 0 ? "arrow.up.arrow.down.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(fileStore.activeTaskCount > 0 ? Color.accentColor : Color.green)

                        if fileStore.activeTaskCount > 0 {
                            Text("传输队列 · \(fileStore.activeTaskCount) 个进行中")
                                .font(.system(size: 12, weight: .medium))
                        } else {
                            Text("传输队列 · 共 \(fileStore.tasks.count) 项")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                if !fileStore.isTransferPanelExpanded, let runningTask {
                    HStack(spacing: 8) {
                        Text(runningTask.fileName)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 160, alignment: .trailing)

                        if case .running(let progress, _) = runningTask.status, let progress {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(width: 84)
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 32, alignment: .trailing)
                        } else {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                }

                if fileStore.tasks.contains(where: { $0.status.isTerminal }) {
                    Button("清空已完成") {
                        fileStore.clearFinishedTasks()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.borderless)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        fileStore.isTransferPanelExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(fileStore.isTransferPanelExpanded ? "收起传输队列" : "展开传输队列")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if fileStore.isTransferPanelExpanded {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(fileStore.tasks) { task in
                            TransferTaskRowView(
                                task: task,
                                onCancel: { fileStore.cancelTask(id: task.id) },
                                onRetry: { fileStore.retryTask(id: task.id) },
                                onReveal: { fileStore.revealInFinder(task: task) }
                            )
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 176)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.05), radius: 6, y: 2)
        )
    }

    // MARK: - Sheets

    private var newFolderSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建文件夹")
                .font(.system(size: 14, weight: .semibold))
            TextField("文件夹名称", text: $newFolderName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit {
                    submitNewFolder()
                }
            HStack {
                Spacer()
                Button("取消") {
                    isShowingNewFolderSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Button("创建") {
                    submitNewFolder()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
    }

    private func renameSheet(for item: PhoneFileItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名「\(item.name)」")
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            TextField("新名称", text: $renameText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit {
                    submitRename(for: item)
                }
            HStack {
                Spacer()
                Button("取消") {
                    itemToRename = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("确定") {
                    submitRename(for: item)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
    }

    // MARK: - Actions & Drag/Drop

    @State private var isBrowsingPhoneFolders = false

    private var addShortcutSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加自定义侧边目录")
                .font(.system(size: 14, weight: .semibold))
            VStack(alignment: .leading, spacing: 6) {
                Text("显示名称")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField("例如：微信文件", text: $customShortcutTitle)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 380)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("手机目录路径")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(isBrowsingPhoneFolders ? "收起目录浏览" : "浏览手机目录…") {
                        isBrowsingPhoneFolders.toggle()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.borderless)
                }
                TextField("例如：/sdcard/Download/WeiXin", text: $customShortcutPath)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 380)
                    .onSubmit {
                        submitAddShortcut()
                    }
            }

            if isBrowsingPhoneFolders {
                PhoneFolderPickerView(
                    fileStore: fileStore,
                    selectedPath: $customShortcutPath,
                    selectedTitle: $customShortcutTitle
                )
                .frame(width: 380, height: 240)
            }

            HStack {
                Spacer()
                Button("取消") {
                    isShowingAddShortcutSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Button("添加") {
                    submitAddShortcut()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(customShortcutPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func openAddShortcutSheet() {
        let normalized = AdbFileService.normalizeRemotePath(fileStore.currentPath)
        customShortcutPath = normalized
        customShortcutTitle = normalized == "/" ? "/" : URL(fileURLWithPath: normalized).lastPathComponent
        isBrowsingPhoneFolders = false
        isShowingAddShortcutSheet = true
    }

    private func submitAddShortcut() {
        let path = customShortcutPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        isShowingAddShortcutSheet = false
        fileStore.addCustomShortcut(title: customShortcutTitle, path: path)
    }

    private func openAddSyncPairSheet() {
        editingSyncPair = nil
        isShowingSyncPairSheet = true
    }

    private func openEditSyncPairSheet(_ pair: FolderSyncPair) {
        editingSyncPair = pair
        isShowingSyncPairSheet = true
    }

    private func submitNewFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isShowingNewFolderSheet = false
        Task { await fileStore.createFolder(named: name) }
    }

    private func submitRename(for item: PhoneFileItem) {
        let newName = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else { return }
        itemToRename = nil
        Task { await fileStore.rename(item: item, to: newName) }
    }

    private func pickFilesToUpload() {
        let panel = NSOpenPanel()
        panel.title = "选择要上传到手机的文件或文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "上传"

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            fileStore.enqueueUploads(urls: panel.urls)
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }

    private func pickDestinationAndDownload(items: [PhoneFileItem]) {
        guard !items.isEmpty else { return }
        let panel = NSOpenPanel()
        if items.count == 1, let first = items.first {
            panel.title = "选择「\(first.name)」在 Mac 上的保存位置"
        } else {
            panel.title = "选择 \(items.count) 个项目在 Mac 上的保存位置"
        }
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = fileStore.defaultDownloadDirectory
        panel.prompt = "保存到此处"

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let folder = panel.url else { return }
            fileStore.enqueueDownloads(items: items, to: folder)
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else {
                    resolvedURL = nil
                }
                guard let url = resolvedURL, !url.path.contains("/DexBarDrag-") else { return }
                Task { @MainActor in
                    fileStore.enqueueUploads(urls: [url])
                }
            }
        }
        return true
    }

    private func makeDragItemProvider(for item: PhoneFileItem) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = item.name
        let utType: UTType = item.isDirectory
            ? .folder
            : (UTType(filenameExtension: item.fileExtension) ?? .data)

        provider.registerFileRepresentation(
            forTypeIdentifier: utType.identifier,
            fileOptions: [],
            visibility: .all
        ) { [fileStore] completion in
            Task { @MainActor in
                do {
                    let localURL = try await fileStore.pullForDragExport(item: item)
                    completion(localURL, false, nil)
                } catch {
                    completion(nil, false, error)
                }
            }
            return nil
        }
        return provider
    }
}

// MARK: - Sidebar Row

private struct SidebarFolderRow: View {
    let folder: PhoneShortcutFolder
    let isSelected: Bool
    let onSelect: () -> Void
    let onRemove: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    Image(systemName: folder.systemImage)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .frame(width: 18)
                    Text(folder.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.88))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .padding(.trailing, onRemove != nil ? 4 : 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onRemove, isHovered {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 6)
                .help("从侧边栏移除")
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.16)
                        : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                )
        )
        .onHover { isHovered = $0 }
    }
}

private struct SidebarSyncPairRow: View {
    let pair: FolderSyncPair
    let isSelected: Bool
    let isSyncing: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12.5))
                    .foregroundStyle(isSelected ? Color.accentColor : (pair.autoSyncEnabled ? Color(red: 0.14, green: 0.56, blue: 0.30) : .secondary))
                    .frame(width: 18)

                Text(pair.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.88))
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isSyncing {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                } else if pair.autoSyncEnabled {
                    Text("自动")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.12, green: 0.52, blue: 0.22))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.green.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.16)
                        : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
                )
        )
        .onHover { isHovered = $0 }
        .help("Mac: \(pair.macPath)\n手机: \(pair.phonePath)")
    }
}

// MARK: - File Row

private struct FileRowView: View {
    let item: PhoneFileItem
    let thumbnail: NSImage?
    let formattedDate: String
    let isSelected: Bool
    let onDownloadWithPicker: () -> Void
    let onQuickOpen: (() -> Void)?
    let onDelete: () -> Void

    @State private var isRowHovered = false
    @State private var isDeleteHovered = false

    var body: some View {
        HStack(spacing: 8) {
            leadingIcon
                .frame(width: 28, height: 28)

            Text(item.name)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(item.formattedSize)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 72, alignment: .trailing)

            Text(formattedDate)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 118, alignment: .trailing)

            HStack(spacing: 4) {
                if isRowHovered || isSelected {
                    Button(action: onDownloadWithPicker) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("传到 Mac（选择保存位置）")

                    if let onQuickOpen {
                        Button(action: onQuickOpen) {
                            Image(systemName: "eye")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("用 Mac 默认应用打开")
                    }

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 12.5))
                            .foregroundStyle(isDeleteHovered ? Color.red : Color.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isDeleteHovered = $0 }
                    .help("删除")
                }
            }
            .frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isRowHovered = $0 }
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if item.isImageFile, let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
        } else {
            Image(systemName: iconName)
                .font(.system(size: 15))
                .foregroundStyle(iconColor)
        }
    }

    private var iconName: String {
        if item.isDirectory { return "folder.fill" }
        if item.isApk { return "shippingbox.fill" }
        if item.isMediaFile {
            let ext = item.fileExtension
            if ["mp4", "mov", "mkv", "webm", "avi", "3gp", "m4v"].contains(ext) {
                return "film"
            }
            if ["mp3", "flac", "wav", "m4a", "aac", "ogg", "opus"].contains(ext) {
                return "music.note"
            }
            return "photo"
        }
        return "doc"
    }

    private var iconColor: Color {
        if item.isDirectory { return Color(red: 0.25, green: 0.58, blue: 0.96) }
        if item.isApk { return .green }
        if item.isMediaFile { return .purple }
        return .secondary
    }
}

private struct TransferTaskRowView: View {
    let task: FileTransferTask
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onReveal: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: task.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(task.direction == .upload ? Color.accentColor : Color.green)

            VStack(alignment: .leading, spacing: 2) {
                Text(task.fileName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(task.direction == .upload ? "上传至 \(task.remotePath)" : "保存至 \(task.localURL.path)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            statusView
                .frame(width: 180, alignment: .trailing)

            actionButtons
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var statusView: some View {
        switch task.status {
        case .queued:
            Text("等待中")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .running(let progress, let detail):
            HStack(spacing: 6) {
                if let progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(width: 96)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                } else {
                    ProgressView()
                        .controlSize(.small)
                    Text(detail ?? "传输中")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        case .completed:
            Label("已完成", systemImage: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.green)
        case .failed(let message):
            Text("失败: \(message)")
                .font(.system(size: 11))
                .foregroundStyle(.red)
                .lineLimit(1)
                .help(message)
        case .cancelled:
            Text("已取消")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch task.status {
        case .queued, .running:
            Button("取消", action: onCancel)
                .font(.system(size: 11))
                .buttonStyle(.borderless)
        case .completed:
            if task.direction == .download {
                Button(action: onReveal) {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 13))
                }
                .buttonStyle(.borderless)
                .help("在访达中显示")
            } else {
                EmptyView()
            }
        case .failed, .cancelled:
            Button("重试", action: onRetry)
                .font(.system(size: 11))
                .buttonStyle(.borderless)
        }
    }
}

private struct SortableColumnHeader: View {
    let title: String
    let field: FileSortField
    let alignment: Alignment
    let activeField: FileSortField
    let ascending: Bool
    let action: () -> Void

    var body: some View {
        let isActive = (field == activeField)
        Button(action: action) {
            HStack(spacing: 3) {
                if alignment == .trailing {
                    Spacer(minLength: 0)
                }
                Text(title)
                    .foregroundStyle(isActive ? Color.primary : Color.secondary)
                if isActive {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                if alignment == .leading {
                    Spacer(minLength: 0)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct PhoneFolderPickerView: View {
    let fileStore: FileTransferStore
    @Binding var selectedPath: String
    @Binding var selectedTitle: String

    @State private var browsePath: String = "/sdcard"
    @State private var folders: [PhoneFileItem] = []
    @State private var isLoading = false
    @State private var isShowingNewFolderBar = false
    @State private var newFolderName = ""
    @State private var isCreatingFolder = false
    @State private var createError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    let parent = AdbFileService.parentRemotePath(of: browsePath)
                    load(path: parent)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .disabled(AdbFileService.normalizeRemotePath(browsePath) == "/")

                Text(browsePath)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isShowingNewFolderBar.toggle()
                        if !isShowingNewFolderBar {
                            newFolderName = ""
                            createError = nil
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("新建")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.accentColor.opacity(isShowingNewFolderBar ? 0.20 : 0.11))
                    )
                }
                .buttonStyle(.plain)
                .help("在当前目录下新建文件夹")

                Button("使用当前目录") {
                    let norm = AdbFileService.normalizeRemotePath(browsePath)
                    selectedPath = norm
                    selectedTitle = norm == "/" ? "/" : URL(fileURLWithPath: norm).lastPathComponent
                }
                .font(.system(size: 10.5))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.04))

            if isShowingNewFolderBar {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        TextField("输入新文件夹名称", text: $newFolderName)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.mini)
                            .disabled(isCreatingFolder)
                            .onSubmit {
                                createFolder()
                            }

                        Button("创建") {
                            createFolder()
                        }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                        .disabled(isCreatingFolder || newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("取消") {
                            withAnimation(.easeInOut(duration: 0.14)) {
                                isShowingNewFolderBar = false
                                newFolderName = ""
                                createError = nil
                            }
                        }
                        .controlSize(.mini)
                        .buttonStyle(.borderless)
                        .disabled(isCreatingFolder)
                    }

                    if let createError {
                        Text(createError)
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.05))
            }

            Divider()

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if folders.isEmpty {
                Text("无子文件夹")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(folders) { folder in
                    Button {
                        selectedPath = folder.path
                        selectedTitle = folder.name
                        load(path: folder.path)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color(red: 0.25, green: 0.58, blue: 0.96))
                            Text(folder.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
        .onAppear {
            load(path: selectedPath.isEmpty ? "/sdcard" : selectedPath)
        }
    }

    private func createFolder() {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCreatingFolder else { return }
        isCreatingFolder = true
        createError = nil
        let parent = browsePath
        Task {
            defer { isCreatingFolder = false }
            do {
                let createdPath = try await fileStore.createRemoteFolder(parentPath: parent, name: trimmed)
                newFolderName = ""
                isShowingNewFolderBar = false
                selectedPath = createdPath
                selectedTitle = trimmed
                load(path: createdPath)
            } catch {
                createError = error.localizedDescription
            }
        }
    }

    private func load(path: String) {
        let target = AdbFileService.normalizeRemotePath(path)
        browsePath = target
        isLoading = true
        Task {
            defer { isLoading = false }
            if let fetched = try? await fileStore.listSubdirectories(at: target) {
                folders = fetched
            } else {
                folders = []
            }
        }
    }
}
