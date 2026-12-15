import AppKit
import DexBarCore
import SwiftUI

struct FolderSyncDetailView: View {
    let pair: FolderSyncPair
    @Bindable var fileStore: FileTransferStore
    let onEdit: () -> Void
    let onRequestDelete: () -> Void

    @State private var pendingRollbackTarget: SyncRollbackTarget?

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private var isThisPairActive: Bool {
        fileStore.activeSyncPairID == pair.id
    }

    private var isOtherPairActive: Bool {
        fileStore.isAnySyncRunning && !isThisPairActive
    }

    private var macSnapshot: SyncRollbackSnapshot? {
        fileStore.rollbackSnapshot(for: pair.id, target: .mac)
    }

    private var phoneSnapshot: SyncRollbackSnapshot? {
        fileStore.rollbackSnapshot(for: pair.id, target: .phone)
    }

    private var displayMacPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if pair.macPath.hasPrefix(home) {
            return "~" + pair.macPath.dropFirst(home.count)
        }
        return pair.macPath
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            VStack(spacing: 16) {
                statusStrip

                Spacer(minLength: 4)

                // Hero 3-column Mac ⇄ Phone Bridge
                VStack(spacing: 14) {
                    Text("Mac ⇄ 手机")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)

                    HStack(alignment: .center, spacing: 14) {
                        endpointCard(
                            icon: "laptopcomputer",
                            title: "Mac 目录",
                            path: displayMacPath,
                            fullPath: pair.macPath,
                            actionTitle: "在访达中打开",
                            rollbackTitle: "回档 Mac",
                            snapshot: macSnapshot,
                            onOpenAction: { fileStore.openMacFolderInFinder(path: pair.macPath) },
                            onRollback: { pendingRollbackTarget = .mac }
                        )

                        centerActionBridge

                        endpointCard(
                            icon: "iphone",
                            title: "手机目录",
                            path: pair.phonePath,
                            fullPath: pair.phonePath,
                            actionTitle: "浏览手机目录",
                            rollbackTitle: "回档手机",
                            snapshot: phoneSnapshot,
                            onOpenAction: { fileStore.navigate(to: pair.phonePath) },
                            onRollback: { pendingRollbackTarget = .phone }
                        )
                    }
                }

                Spacer(minLength: 4)

                autoSyncBar
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.35))
        .alert(
            pendingRollbackTarget == .mac ? "确认回档 Mac 目录" : "确认回档手机目录",
            isPresented: Binding(
                get: { pendingRollbackTarget != nil },
                set: { if !$0 { pendingRollbackTarget = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingRollbackTarget = nil
            }
            Button("确认回档", role: .destructive) {
                if let target = pendingRollbackTarget {
                    pendingRollbackTarget = nil
                    fileStore.triggerRollback(pairID: pair.id, target: target)
                }
            }
        } message: {
            if let target = pendingRollbackTarget,
               let snap = fileStore.rollbackSnapshot(for: pair.id, target: target) {
                Text("将撤销上次同步对「\(target.displayName)」的改动：恢复 \(snap.overwrittenFiles.count) 个被覆盖文件，并移除 \(snap.addedRelativePaths.count) 个新增文件。回档后该端本次快照将被消耗，确认继续吗？")
            }
        }
    }

    // MARK: - Compact Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(pair.name)
                    .font(.system(size: 14.5, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Circle()
                        .fill(pair.lastSyncAt != nil ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 6, height: 6)
                    if let lastAt = pair.lastSyncAt, let summary = pair.lastSyncSummary {
                        Text("上次同步：\(timeFormatter.string(from: lastAt)) · \(summary)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("尚未执行过同步")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Button(action: onEdit) {
                    Text("编辑")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .disabled(isThisPairActive)

                Button(action: onRequestDelete) {
                    Text("删除")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.red)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.red.opacity(0.11))
                        )
                }
                .buttonStyle(.plain)
                .disabled(isThisPairActive)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.015))
    }

    // MARK: - Inline Progress / Status Strip

    @ViewBuilder
    private var statusStrip: some View {
        if isThisPairActive, let progress = fileStore.syncProgress {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progress.phase)
                        .font(.system(size: 12, weight: .medium))
                    if let name = progress.currentFileName {
                        Text(name)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if progress.totalItems > 0 {
                        Text("\(min(progress.completedItems, progress.totalItems))/\(progress.totalItems)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Button("取消") {
                        fileStore.cancelActiveSync()
                    }
                    .controlSize(.mini)
                }
                if let fraction = progress.fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.20), lineWidth: 0.75)
                    )
            )
        } else if let err = fileStore.syncErrorByPairID[pair.id] {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.system(size: 12))
                Text(err)
                    .font(.system(size: 11.5))
                    .lineLimit(2)
                Spacer()
                Button("关闭") {
                    fileStore.syncErrorByPairID.removeValue(forKey: pair.id)
                }
                .font(.system(size: 11))
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.red.opacity(0.10))
            )
        } else if let banner = fileStore.syncBannerByPairID[pair.id] {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 12))
                Text(banner)
                    .font(.system(size: 11.5))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.green.opacity(0.10))
            )
        } else if isOtherPairActive {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("正在同步其他目录，请稍候…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
        }
    }

    // MARK: - Endpoint Card (with integrated per-endpoint rollback)

    private func endpointCard(
        icon: String,
        title: String,
        path: String,
        fullPath: String,
        actionTitle: String,
        rollbackTitle: String,
        snapshot: SyncRollbackSnapshot?,
        onOpenAction: @escaping () -> Void,
        onRollback: @escaping () -> Void
    ) -> some View {
        let canRollback = snapshot != nil && !(snapshot?.isEmpty ?? true) && !fileStore.isAnySyncRunning

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.8))
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
            }

            Text(path)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                        )
                )
                .help(fullPath)

            Button(action: onOpenAction) {
                Text(actionTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)

            Divider()
                .padding(.vertical, 2)

            VStack(spacing: 5) {
                Button(action: onRollback) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .semibold))
                        Text(rollbackTitle)
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(canRollback ? Color(red: 0.76, green: 0.42, blue: 0.06) : Color.secondary.opacity(0.6))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(canRollback ? Color.orange.opacity(0.14) : Color.primary.opacity(0.04))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canRollback)

                if let snapshot, !snapshot.isEmpty {
                    Text("\(timeFormatter.string(from: snapshot.createdAt)) · \(snapshot.shortSummary)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("暂无可回档记录")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    // MARK: - Center Directional Sync Bridge

    private var centerActionBridge: some View {
        VStack(spacing: 10) {
            bridgeSyncButton(
                title: "Mac → 手机",
                subtitle: "推送更新",
                fill: Color.accentColor
            ) {
                fileStore.triggerManualSync(pairID: pair.id, direction: .macToPhone)
            }

            bridgeSyncButton(
                title: "手机 → Mac",
                subtitle: "拉取更新",
                fill: Color(red: 0.16, green: 0.68, blue: 0.34)
            ) {
                fileStore.triggerManualSync(pairID: pair.id, direction: .phoneToMac)
            }
        }
        .frame(width: 128)
    }

    private func bridgeSyncButton(
        title: String,
        subtitle: String,
        fill: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 10))
                    .opacity(0.88)
            }
            .foregroundStyle(.white)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(fileStore.isAnySyncRunning ? fill.opacity(0.35) : fill)
                    .shadow(color: fill.opacity(fileStore.isAnySyncRunning ? 0 : 0.22), radius: 5, y: 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(fileStore.isAnySyncRunning)
    }

    // MARK: - Bottom Single-Row Auto-Sync Bar

    private var autoSyncBar: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Toggle(isOn: Binding(
                    get: { pair.autoSyncEnabled },
                    set: { fileStore.setAutoSync(pairID: pair.id, enabled: $0) }
                )) {
                    Text("连上设备后自动同步（每次连接 1 次）")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Spacer(minLength: 8)

                Picker("", selection: Binding(
                    get: { pair.autoSyncRule },
                    set: { fileStore.setAutoSyncRule(pairID: pair.id, rule: $0) }
                )) {
                    ForEach(AutoSyncRule.allCases) { rule in
                        Text(rule.displayName).tag(rule)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .frame(width: 224)
                .disabled(!pair.autoSyncEnabled)
                .opacity(pair.autoSyncEnabled ? 1.0 : 0.45)
            }

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text("安全模式：仅新增与覆盖较新文件，绝不自动删除两端文件；覆盖前自动留存 1 次回档备份。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(cardSurface)
    }

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.03), radius: 6, y: 2)
    }
}
