import AppKit
import MacToolsPluginKit
import SwiftUI
import UniformTypeIdentifiers

struct R2SettingsView: View {
    @ObservedObject var plugin: CloudflareR2Plugin
    @ObservedObject private var store: R2ConfigurationStore
    @State private var isDropTargeted = false
    @State private var copiedEntryID: String?
    private let settingsContext: PluginSettingsContext
    private let localization: PluginLocalization

    init(
        plugin: CloudflareR2Plugin,
        settingsContext: PluginSettingsContext = PluginSettingsContext(pluginID: "cloudflare-r2"),
        localization: PluginLocalization = PluginLocalization(bundle: .main)
    ) {
        self.plugin = plugin
        store = plugin.configurationStore
        self.settingsContext = settingsContext
        self.localization = localization
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.section) {
            sectionHeader("快速上传", icon: "icloud.and.arrow.up.fill")
            quickUploadCard

            if !settingsContext.shortcutItems.isEmpty {
                sectionHeader("快捷键", icon: "command")
                shortcutsCard
            }

            sectionHeader(localization.string(
                "settings.credentials.section",
                defaultValue: "R2 凭据"
            ), icon: "key.fill")
            credentialsCard

            sectionHeader(localization.string(
                "settings.options.section",
                defaultValue: "上传选项"
            ), icon: "slider.horizontal.3")
            uploadOptionsCard

            sectionHeader("图片预处理与链接格式", icon: "photo.badge.checkmark")
            preprocessingCard

            if let message = store.errorMessage {
                Text(message)
                    .font(PluginSettingsTheme.Typography.rowDescription)
                    .foregroundStyle(.red)
            }

            actionFooterRow

            sectionHeader("最近上传记录", icon: "clock.arrow.circlepath")
            historyCard

            sectionHeader(localization.string(
                "settings.guide.section",
                defaultValue: "配置指引"
            ), icon: "questionmark.circle.fill")
            configurationGuide
        }
        .onChange(of: store.copyFormat) { _, _ in store.persistOptions() }
        .onChange(of: store.imageFormat) { _, _ in store.persistOptions() }
        .onChange(of: store.imageQuality) { _, _ in store.persistOptions() }
        .onChange(of: store.maxImageWidth) { _, _ in store.persistOptions() }
        .onChange(of: store.stripMetadata) { _, _ in store.persistOptions() }
        .onChange(of: store.usesDatePath) { _, _ in store.persistOptions() }
        .onChange(of: store.silentUpload) { _, _ in store.persistOptions() }
    }

    private var quickUploadCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [5, 4])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                    )

                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.doc")
                        .font(.title2)
                        .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
                    Text("拖拽图片或任意文件到此区域，或点击下方按钮立即上传")
                        .font(PluginSettingsTheme.Typography.rowTitle)
                    Text(plugin.status.subtitle(localization: localization))
                        .font(PluginSettingsTheme.Typography.rowDescription)
                        .foregroundStyle(plugin.status.errorMessage != nil ? .red : .secondary)
                        .lineLimit(1)
                }
                .padding(.vertical, 18)
                .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity)
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
            }

            HStack {
                Spacer()
                Button("上传剪贴板") { plugin.uploadClipboard() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(plugin.status.isUploading)
                if plugin.status.isUploading {
                    Button(localization.string(
                        "common.cancelUpload",
                        defaultValue: "取消上传"
                    )) { plugin.cancelUpload() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    Button(localization.string(
                        "shortcut.upload.title",
                        defaultValue: "选择文件并上传"
                    )) { plugin.chooseAndUpload() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
        .padding(.vertical, PluginSettingsTheme.Spacing.rowVertical)
        .pluginSettingsCardBackground(.standard)
    }

    private var shortcutsCard: some View {
        let items = settingsContext.shortcutItems
        return VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                R2ShortcutRow(
                    item: item,
                    settingsContext: settingsContext,
                    localization: localization
                )
                .pluginSettingsSearchAnchor(
                    pluginID: item.pluginID,
                    entryID: item.id
                )

                if index < items.count - 1 {
                    PluginSettingsListDivider()
                }
            }
        }
        .pluginSettingsCardBackground(.standard)
    }

    private var credentialsCard: some View {
        VStack(spacing: 0) {
            fieldRow(
                "S3 Endpoint",
                text: $store.endpointURL,
                prompt: "http://api.minio.internal.linran.top（留空使用 R2）"
            )
            if let validation = store.endpointURLValidationMessage {
                validationMessageRow(validation)
            }
            PluginSettingsListDivider()
            fieldRow(
                "Region",
                text: $store.region,
                prompt: "us-east-1（R2 默认 auto）"
            )
            PluginSettingsListDivider()
            fieldRow("Account ID", text: $store.accountID, prompt: "仅 Cloudflare R2 需要")
            PluginSettingsListDivider()
            fieldRow(
                "Bucket",
                text: $store.bucket,
                prompt: localization.string(
                    "settings.credentials.bucket.placeholder",
                    defaultValue: "Bucket 名称"
                )
            )
            PluginSettingsListDivider()
            fieldRow("Access Key ID", text: $store.accessKeyID, prompt: "Access Key ID")
            PluginSettingsListDivider()
            secureFieldRow
        }
        .pluginSettingsCardBackground(.standard)
    }

    private var uploadOptionsCard: some View {
        VStack(spacing: 0) {
            fieldRow(
                localization.string(
                    "settings.options.objectPrefix",
                    defaultValue: "对象前缀"
                ),
                text: $store.objectPrefix,
                prompt: localization.string(
                    "settings.options.objectPrefix.placeholder",
                    defaultValue: "例如 uploads/2026（可选）"
                )
            )
            if let validation = store.objectPrefixValidationMessage {
                validationMessageRow(validation)
            }
            PluginSettingsListDivider()
            fieldRow(
                localization.string(
                    "settings.options.publicURL",
                    defaultValue: "公开访问地址"
                ),
                text: $store.publicBaseURL,
                prompt: localization.string(
                    "settings.options.publicURL.placeholder",
                    defaultValue: "https://cdn.example.com（可选）"
                )
            )
            if let validation = store.publicBaseURLValidationMessage {
                validationMessageRow(validation)
            }
            PluginSettingsListDivider()
            switchRow(
                "按日期自动分组路径",
                description: "自动在前缀下附加 YYYY/MM/DD 日期目录。",
                isOn: $store.usesDatePath
            )
            PluginSettingsListDivider()
            switchRow(
                "静默极速上传",
                description: "跳过命名与确认弹窗，自动随机前缀命名并复制结果。",
                isOn: $store.silentUpload
            )
        }
        .pluginSettingsCardBackground(.standard)
    }

    private var preprocessingCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
                Text("复制链接格式")
                    .font(PluginSettingsTheme.Typography.rowTitle)
                Spacer()
                Picker("", selection: $store.copyFormat) {
                    ForEach(R2CopyFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            .pluginSettingsListRowPadding(interactive: true)

            PluginSettingsListDivider()

            HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
                Text("图片转换格式")
                    .font(PluginSettingsTheme.Typography.rowTitle)
                Spacer()
                Picker("", selection: $store.imageFormat) {
                    ForEach(R2ImageOutputFormat.allCases, id: \.self) { format in
                        Text(format.title).tag(format)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 140)
            }
            .pluginSettingsListRowPadding(interactive: true)

            if store.imageFormat == .webp || store.imageFormat == .jpeg {
                PluginSettingsListDivider()
                HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
                    VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.rowTitleDescription) {
                        Text("压缩质量")
                            .font(PluginSettingsTheme.Typography.rowTitle)
                        Text("仅在转换为 WebP 或 JPEG 时生效（10–100）。")
                            .font(PluginSettingsTheme.Typography.rowDescription)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(store.imageQuality)%")
                        .font(PluginSettingsTheme.Typography.monospacedValue)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                    Stepper("", value: $store.imageQuality, in: 10...100, step: 5)
                        .labelsHidden()
                }
                .pluginSettingsListRowPadding(interactive: true)
            }

            PluginSettingsListDivider()

            HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
                VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.rowTitleDescription) {
                    Text("最大图片宽度 (px)")
                        .font(PluginSettingsTheme.Typography.rowTitle)
                    Text("设为 0 表示保持原尺寸不缩放。")
                        .font(PluginSettingsTheme.Typography.rowDescription)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                TextField("0", value: $store.maxImageWidth, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
            }
            .pluginSettingsListRowPadding(interactive: true)

            PluginSettingsListDivider()

            switchRow(
                "移除 EXIF/GPS 隐私元数据",
                description: "上传图片前剔除拍摄设备与位置信息（WebP/JPEG/PNG/原格式均适用）。",
                isOn: $store.stripMetadata
            )
        }
        .pluginSettingsCardBackground(.standard)
    }

    private var actionFooterRow: some View {
        HStack {
            Text(localization.string(
                "settings.secret.keychainNotice",
                defaultValue: "Secret Access Key 仅保存在 macOS 钥匙串中。"
            ))
                .font(PluginSettingsTheme.Typography.rowDescription)
                .foregroundStyle(.secondary)
            Spacer()
            Button(localization.string(
                "settings.action.save",
                defaultValue: "保存配置"
            )) { store.save() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private var historyCard: some View {
        VStack(spacing: 0) {
            if store.uploadHistory.isEmpty {
                HStack {
                    Text("暂无上传记录")
                        .font(PluginSettingsTheme.Typography.rowDescription)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .pluginSettingsListRowPadding()
            } else {
                ForEach(Array(store.uploadHistory.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        PluginSettingsListDivider()
                    }
                    historyRow(entry)
                }
                PluginSettingsListDivider()
                HStack {
                    Spacer()
                    Button("清空历史记录", role: .destructive) {
                        store.clearHistory()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .pluginSettingsListRowPadding(interactive: true)
            }
        }
        .pluginSettingsCardBackground(.standard)
    }

    private func historyRow(_ entry: R2UploadHistoryEntry) -> some View {
        HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
            VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.rowTitleDescription) {
                Text(entry.displayName)
                    .font(PluginSettingsTheme.Typography.rowTitle)
                    .lineLimit(1)
                Text("\(entry.objectKey) · \(ByteCountFormatter.string(fromByteCount: Int64(entry.byteCount), countStyle: .file))")
                    .font(PluginSettingsTheme.Typography.rowDescription)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
            Spacer()
            if let publicURL = entry.publicURL {
                Button(copiedEntryID == entry.id ? "已复制" : "复制 URL") {
                    copyText(publicURL, entryID: entry.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                if let markdown = entry.markdownURL {
                    Button("Markdown") {
                        copyText(markdown, entryID: entry.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .pluginSettingsListRowPadding(interactive: true)
    }

    private func copyText(_ text: String, entryID: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedEntryID = entryID
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else {
                        resolvedURL = nil
                    }
                    guard let fileURL = resolvedURL else { return }
                    Task { @MainActor in
                        plugin.uploadDroppedFileURLs([fileURL])
                    }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let imageData = data, !imageData.isEmpty else { return }
                    Task { @MainActor in
                        plugin.uploadImageData(imageData, suggestedName: "dropped.png")
                    }
                }
                return true
            }
        }
        return false
    }

    private var configurationGuide: some View {
        VStack(alignment: .leading, spacing: 10) {
            guideRow(
                "1",
                title: localization.string(
                    "settings.guide.bucket.title",
                    defaultValue: "创建或选择 Bucket"
                ),
                detail: localization.string(
                    "settings.guide.bucket.detail",
                    defaultValue: "Cloudflare 控制台 → R2 对象存储；Bucket 名称来自存储桶列表，Account ID 位于 R2 概览的账户信息中。"
                )
            )
            guideRow(
                "2",
                title: localization.string(
                    "settings.guide.credentials.title",
                    defaultValue: "创建 S3 API 凭据"
                ),
                detail: localization.string(
                    "settings.guide.credentials.detail",
                    defaultValue: "R2 概览 → 账户详情，在 API Token 旁点“管理”。创建账户或用户 API Token，并选择“对象读和写”。创建后复制 Access Key ID 和 Secret Access Key；Secret 仅显示一次。"
                )
            )
            guideRow(
                "3",
                title: localization.string(
                    "settings.guide.publicURL.title",
                    defaultValue: "配置公开访问地址（可选）"
                ),
                detail: localization.string(
                    "settings.guide.publicURL.detail",
                    defaultValue: "Bucket → 设置 → 自定义域，或启用 r2.dev 开发地址；填写包含 https:// 的根地址。"
                )
            )

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    dashboardLink
                    credentialsDocumentationLink
                    publicAccessDocumentationLink
                }
                VStack(alignment: .leading, spacing: 6) {
                    dashboardLink
                    credentialsDocumentationLink
                    publicAccessDocumentationLink
                }
            }
            .font(PluginSettingsTheme.Typography.rowDescription)
        }
        .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
        .padding(.vertical, PluginSettingsTheme.Spacing.rowVertical)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pluginSettingsCardBackground(.standard)
    }

    private var dashboardLink: some View {
        Link(
            localization.string(
                "settings.guide.openDashboard",
                defaultValue: "打开 R2 控制台"
            ),
            destination: URL(string: "https://dash.cloudflare.com/?to=/:account/r2")!
        )
    }

    private var credentialsDocumentationLink: some View {
        Link(
            localization.string(
                "settings.guide.credentialsDocs",
                defaultValue: "查看凭据文档"
            ),
            destination: URL(string: "https://developers.cloudflare.com/r2/api/tokens/")!
        )
    }

    private var publicAccessDocumentationLink: some View {
        Link(
            localization.string(
                "settings.guide.publicAccessDocs",
                defaultValue: "查看公开访问文档"
            ),
            destination: URL(string: "https://developers.cloudflare.com/r2/buckets/public-buckets/")!
        )
    }

    private func guideRow(_ number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(PluginSettingsTheme.Typography.statusBadge)
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PluginSettingsTheme.Typography.rowTitle)
                Text(detail)
                    .font(PluginSettingsTheme.Typography.rowDescription)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var secureFieldRow: some View {
        HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
            VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.rowTitleDescription) {
                Text("Secret Access Key").font(PluginSettingsTheme.Typography.rowTitle)
                Text(store.hasStoredSecret
                    ? localization.string(
                        "settings.secret.saved",
                        defaultValue: "已保存；留空不会覆盖"
                    )
                    : localization.string(
                        "settings.secret.notSaved",
                        defaultValue: "尚未保存"
                    ))
                    .font(PluginSettingsTheme.Typography.rowDescription)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            SecureField(localization.string(
                "settings.secret.placeholder",
                defaultValue: "输入 Secret Access Key"
            ), text: $store.secretAccessKey)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 220, idealWidth: 280, maxWidth: 340)
        }
        .pluginSettingsListRowPadding(interactive: true)
    }

    private func switchRow(
        _ title: String,
        description: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
            VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.rowTitleDescription) {
                Text(title).font(PluginSettingsTheme.Typography.rowTitle)
                Text(description)
                    .font(PluginSettingsTheme.Typography.rowDescription)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .pluginSettingsListRowPadding(interactive: true)
    }

    private func validationMessageRow(_ message: String) -> some View {
        Text(message)
            .font(PluginSettingsTheme.Typography.rowDescription)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, PluginSettingsTheme.Spacing.rowHorizontal)
            .padding(.bottom, PluginSettingsTheme.Spacing.rowVertical)
    }

    private func fieldRow(_ title: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: PluginSettingsTheme.Spacing.rowContentControl) {
            Text(title).font(PluginSettingsTheme.Typography.rowTitle)
            Spacer()
            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 220, idealWidth: 280, maxWidth: 340)
        }
        .pluginSettingsListRowPadding(interactive: true)
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(PluginSettingsTheme.Typography.sectionTitle)
            .foregroundStyle(.secondary)
    }
}

private struct R2ShortcutRow: View {
    let item: ShortcutSettingsItem
    let settingsContext: PluginSettingsContext
    let localization: PluginLocalization
    @State private var displayedBinding: String?
    @State private var errorMessage: String?
    @State private var pendingBinding: ShortcutBinding?
    @State private var showsConflictWarning = false

    var body: some View {
        let activeError = errorMessage ?? item.errorMessage
        let clearTitle = localization.string("common.clear", defaultValue: "清除")
        let canClear = displayedBinding.map { !$0.isEmpty } ?? item.canClear
        VStack(alignment: .leading, spacing: PluginSettingsTheme.Spacing.rowTitleDescription) {
            PluginSettingsItem(
                title: item.title,
                description: item.description
            ) {
                PluginSettingsShortcutRecorderControl(
                    title: item.title,
                    displayText: displayedBinding ?? item.bindingText,
                    canAssign: true,
                    canClear: canClear,
                    clearTitle: clearTitle,
                    onRecord: { binding in
                        recordShortcut(binding)
                    },
                    onBeginRecording: {
                        errorMessage = nil
                        settingsContext.beginShortcutRecording(for: item.id)
                    },
                    onClear: {
                        settingsContext.clearShortcut(for: item.id)
                        displayedBinding = ""
                        errorMessage = nil
                    }
                )
            }

            if let activeError {
                Text(activeError)
                    .font(PluginSettingsTheme.Typography.rowDescription)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .pluginSettingsListRowPadding(interactive: true)
        .onChange(of: item.bindingText) { _, _ in
            displayedBinding = nil
        }
        .alert(conflictTitle, isPresented: $showsConflictWarning) {
            Button(confirmButtonTitle) {
                if let pendingBinding {
                    _ = saveBinding(pendingBinding)
                }
                pendingBinding = nil
            }
            Button(cancelButtonTitle, role: .cancel) {
                pendingBinding = nil
            }
        } message: {
            Text(conflictMessage)
        }
    }

    private var conflictTitle: String {
        let display = pendingBinding.map { ShortcutFormatter.displayString(for: $0) } ?? ""
        return localization.format(
            "settings.shortcut.commonConflictWarning.title",
            defaultValue: "仍要使用“%@”？",
            display
        )
    }

    private var confirmButtonTitle: String {
        localization.string(
            "settings.shortcut.commonConflictWarning.confirm",
            defaultValue: "仍要使用"
        )
    }

    private var cancelButtonTitle: String {
        localization.string(
            "common.cancel",
            defaultValue: "取消"
        )
    }

    private var conflictMessage: String {
        localization.string(
            "settings.shortcut.commonConflictWarning.message",
            defaultValue: "这是全局快捷键，可能覆盖其他应用的常用操作。"
        )
    }

    private func recordShortcut(_ binding: ShortcutBinding) -> PluginShortcutRecordingResult {
        if CommonApplicationShortcutBindings.requiresConflictWarning(for: binding) {
            pendingBinding = binding
            showsConflictWarning = true
            return .accepted
        }
        return saveBinding(binding)
    }

    private func saveBinding(_ binding: ShortcutBinding) -> PluginShortcutRecordingResult {
        let result = settingsContext.recordShortcut(binding, for: item.id)
        switch result {
        case .accepted:
            displayedBinding = ShortcutFormatter.displayString(for: binding)
            errorMessage = nil
        case let .rejected(message):
            errorMessage = message
        }
        return result
    }
}
