import AppKit
import DexBarCore
import SwiftUI

struct FolderSyncEditorSheet: View {
    let fileStore: FileTransferStore
    let editingPair: FolderSyncPair?
    let initialPhonePath: String
    let onDismiss: () -> Void

    @State private var name: String
    @State private var macPath: String
    @State private var phonePath: String
    @State private var autoSyncEnabled: Bool
    @State private var autoSyncRule: AutoSyncRule
    @State private var isBrowsingPhoneFolders: Bool = false

    init(
        fileStore: FileTransferStore,
        editingPair: FolderSyncPair?,
        initialPhonePath: String,
        onDismiss: @escaping () -> Void
    ) {
        self.fileStore = fileStore
        self.editingPair = editingPair
        self.initialPhonePath = initialPhonePath
        self.onDismiss = onDismiss

        _name = State(initialValue: editingPair?.name ?? "")
        _macPath = State(initialValue: editingPair?.macPath ?? "")
        _phonePath = State(initialValue: editingPair?.phonePath ?? AdbFileService.normalizeRemotePath(initialPhonePath))
        _autoSyncEnabled = State(initialValue: editingPair?.autoSyncEnabled ?? false)
        _autoSyncRule = State(initialValue: editingPair?.autoSyncRule ?? .macToPhone)
    }

    private var isEditing: Bool { editingPair != nil }

    private var canSubmit: Bool {
        !macPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !phonePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor)
                        .frame(width: 28, height: 28)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text(isEditing ? "编辑双端同步目录" : "添加双端同步目录")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            // Name card
            HStack(spacing: 10) {
                Text("同步名称")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("留空默认使用 Mac 文件夹名", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(cardSurface)

            // Mac folder card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Mac 目录", systemImage: "laptopcomputer")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button("选择文件夹…") {
                        pickMacFolder()
                    }
                    .controlSize(.small)
                }

                TextField("/Users/name/Documents/Notes", text: $macPath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .controlSize(.small)
            }
            .padding(12)
            .background(cardSurface)

            // Phone folder card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("手机目录", systemImage: "iphone")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button(isBrowsingPhoneFolders ? "收起浏览" : "浏览手机目录") {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            isBrowsingPhoneFolders.toggle()
                        }
                    }
                    .controlSize(.small)
                }

                TextField("/sdcard/Documents/Notes", text: $phonePath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .controlSize(.small)

                if isBrowsingPhoneFolders {
                    PhoneFolderPickerView(
                        fileStore: fileStore,
                        selectedPath: $phonePath,
                        selectedTitle: Binding(
                            get: { name },
                            set: { newTitle in
                                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    name = newTitle
                                }
                            }
                        )
                    )
                    .frame(height: 185)
                }
            }
            .padding(12)
            .background(cardSurface)

            // Auto-sync card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("连上设备后自动同步（每次连接 1 次）")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Toggle("", isOn: $autoSyncEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                }

                if autoSyncEnabled {
                    Picker("", selection: $autoSyncRule) {
                        ForEach(AutoSyncRule.allCases) { rule in
                            Text(rule.displayName).tag(rule)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .labelsHidden()

                    Text(autoSyncRule.descriptionText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(12)
            .background(cardSurface)

            // Footer
            HStack(spacing: 8) {
                Spacer()
                Button("取消") {
                    onDismiss()
                }
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)

                Button(isEditing ? "保存修改" : "添加同步") {
                    submit()
                }
                .controlSize(.regular)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(width: 460)
        .fixedSize()
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
            )
    }

    private func pickMacFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择要同步的 Mac 文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if !macPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: macPath)
        }
        panel.prompt = "选择"

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            macPath = url.path
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = url.lastPathComponent
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }

    private func submit() {
        let cleanMac = macPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPhone = phonePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMac.isEmpty, !cleanPhone.isEmpty else { return }

        if var existing = editingPair {
            existing.name = name
            existing.macPath = cleanMac
            existing.phonePath = cleanPhone
            existing.autoSyncEnabled = autoSyncEnabled
            existing.autoSyncRule = autoSyncRule
            fileStore.updateSyncPair(existing)
        } else {
            fileStore.addSyncPair(
                name: name,
                macPath: cleanMac,
                phonePath: cleanPhone,
                autoSyncEnabled: autoSyncEnabled,
                autoSyncRule: autoSyncRule
            )
        }
        onDismiss()
    }
}
