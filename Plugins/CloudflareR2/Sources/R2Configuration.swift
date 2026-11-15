import Foundation
import MacToolsPluginKit
import Security

/// Controls what text format gets copied to the clipboard after a successful upload.
enum R2CopyFormat: String, Codable, Equatable, Sendable, CaseIterable {
    case url
    case markdown

    var title: String {
        switch self {
        case .url:
            return "URL 链接"
        case .markdown:
            return "Markdown"
        }
    }

    func formatted(url: URL) -> String {
        switch self {
        case .url:
            return url.absoluteString
        case .markdown:
            return "![](\(url.absoluteString))"
        }
    }
}

/// Controls how uploaded image assets are transcoded before sending to S3 storage.
enum R2ImageOutputFormat: String, Codable, Equatable, Sendable, CaseIterable {
    case original
    case webp
    case jpeg
    case png

    var title: String {
        switch self {
        case .original:
            return "原格式"
        case .webp:
            return "WebP"
        case .jpeg:
            return "JPEG"
        case .png:
            return "PNG"
        }
    }
}

/// Persisted record of a completed upload for quick menu-bar and settings re-copy.
struct R2UploadHistoryEntry: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let objectKey: String
    let publicURL: String?
    let markdownURL: String?
    let uploadedAt: Date
    let byteCount: Int

    var displayName: String {
        let candidate = (objectKey as NSString).lastPathComponent
        return candidate.isEmpty ? objectKey : candidate
    }

    func copyText(for format: R2CopyFormat) -> String? {
        guard let publicURL else { return nil }
        switch format {
        case .url:
            return publicURL
        case .markdown:
            return markdownURL ?? "![](\(publicURL))"
        }
    }
}

struct R2Configuration: Equatable, Sendable {
    var accountID: String
    var endpointURL: String
    var region: String
    var bucket: String
    var accessKeyID: String
    var publicBaseURL: String
    var objectPrefix: String
    var copyFormat: R2CopyFormat
    var imageFormat: R2ImageOutputFormat
    var imageQuality: Int
    var maxImageWidth: Int
    var stripMetadata: Bool
    var usesDatePath: Bool
    var silentUpload: Bool

    init(
        accountID: String,
        bucket: String,
        accessKeyID: String,
        publicBaseURL: String,
        objectPrefix: String,
        endpointURL: String = "",
        region: String = "",
        copyFormat: R2CopyFormat = .url,
        imageFormat: R2ImageOutputFormat = .original,
        imageQuality: Int = 85,
        maxImageWidth: Int = 0,
        stripMetadata: Bool = true,
        usesDatePath: Bool = true,
        silentUpload: Bool = true
    ) {
        self.accountID = accountID
        self.endpointURL = endpointURL
        self.region = region
        self.bucket = bucket
        self.accessKeyID = accessKeyID
        self.publicBaseURL = publicBaseURL
        self.objectPrefix = objectPrefix
        self.copyFormat = copyFormat
        self.imageFormat = imageFormat
        self.imageQuality = imageQuality
        self.maxImageWidth = maxImageWidth
        self.stripMetadata = stripMetadata
        self.usesDatePath = usesDatePath
        self.silentUpload = silentUpload
    }

    var hasCustomEndpoint: Bool {
        !endpointURL.trimmed.isEmpty
    }

    var hasValidEndpoint: Bool {
        Self.isValidEndpointURL(endpointURL)
    }

    // Use standard S3 default region for custom endpoints when left blank, preserving R2 "auto" otherwise.
    var resolvedRegion: String {
        let trimmedRegion = region.trimmed
        if !trimmedRegion.isEmpty {
            return trimmedRegion
        }
        return hasCustomEndpoint ? "us-east-1" : "auto"
    }

    var isComplete: Bool {
        let hasHost = hasCustomEndpoint ? hasValidEndpoint : !accountID.trimmed.isEmpty
        return hasHost && !bucket.trimmed.isEmpty && !accessKeyID.trimmed.isEmpty
    }

    static func isValidEndpointURL(_ value: String) -> Bool {
        let trimmed = value.trimmed
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.user == nil,
              components.password == nil else {
            return false
        }
        return R2PublicURLValidator.baseURL(from: trimmed) != nil
    }

    /// Returns an upload-time copy with `yyyy/MM/dd` appended to `objectPrefix` when date paths are active.
    func effectiveConfiguration(at date: Date) -> R2Configuration {
        guard usesDatePath else { return self }
        let dateSegment = Self.datePathSegment(for: date)
        let basePrefix = (try? R2ObjectPrefixValidator.normalizedPrefix(from: objectPrefix)) ?? objectPrefix.trimmed
        var updated = self
        updated.objectPrefix = basePrefix.isEmpty ? dateSegment : "\(basePrefix)/\(dateSegment)"
        return updated
    }

    private static func datePathSegment(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd"
        return formatter.string(from: date)
    }
}

@MainActor
final class R2ConfigurationStore: ObservableObject {
    @Published var accountID: String
    @Published var endpointURL: String
    @Published var region: String
    @Published var bucket: String
    @Published var accessKeyID: String
    @Published var publicBaseURL: String
    @Published var objectPrefix: String
    @Published var copyFormat: R2CopyFormat
    @Published var imageFormat: R2ImageOutputFormat
    @Published var imageQuality: Int
    @Published var maxImageWidth: Int
    @Published var stripMetadata: Bool
    @Published var usesDatePath: Bool
    @Published var silentUpload: Bool
    @Published var secretAccessKey = ""
    @Published private(set) var hasStoredSecret = false
    @Published private(set) var uploadHistory: [R2UploadHistoryEntry] = []
    @Published var errorMessage: String?

    private static let maxHistoryCount = 10

    private enum Key {
        static let accountID = "account-id"
        static let endpointURL = "endpoint-url"
        static let region = "region"
        static let bucket = "bucket"
        static let accessKeyID = "access-key-id"
        static let publicBaseURL = "public-base-url"
        static let objectPrefix = "object-prefix"
        static let copyFormat = "copy-format"
        static let imageFormat = "image-format"
        static let imageQuality = "image-quality"
        static let maxImageWidth = "max-image-width"
        static let stripMetadata = "strip-metadata"
        static let usesDatePath = "uses-date-path"
        static let silentUpload = "silent-upload"
        static let uploadHistory = "upload-history"
        static let retiredPreservesFileName = "preserves-file-name"
    }

    private let storage: PluginStorage
    private let secrets: R2SecretStoring
    private let localization: PluginLocalization

    init(
        storage: PluginStorage,
        secrets: R2SecretStoring = R2KeychainSecretStore(),
        localization: PluginLocalization = PluginLocalization(bundle: .main)
    ) {
        self.storage = storage
        _ = Self.portableStore(storage: storage).recover()
        self.secrets = secrets
        self.localization = localization
        accountID = storage.string(forKey: Key.accountID) ?? ""
        endpointURL = storage.string(forKey: Key.endpointURL) ?? ""
        region = storage.string(forKey: Key.region) ?? ""
        bucket = storage.string(forKey: Key.bucket) ?? ""
        accessKeyID = storage.string(forKey: Key.accessKeyID) ?? ""
        publicBaseURL = storage.string(forKey: Key.publicBaseURL) ?? ""
        objectPrefix = storage.string(forKey: Key.objectPrefix) ?? ""
        copyFormat = storage.string(forKey: Key.copyFormat)
            .flatMap(R2CopyFormat.init(rawValue:)) ?? .url
        imageFormat = storage.string(forKey: Key.imageFormat)
            .flatMap(R2ImageOutputFormat.init(rawValue:)) ?? .original
        let storedQuality = (storage.object(forKey: Key.imageQuality) as? Int) ?? 85
        imageQuality = min(100, max(10, storedQuality))
        let storedWidth = (storage.object(forKey: Key.maxImageWidth) as? Int) ?? 0
        maxImageWidth = max(0, storedWidth)
        stripMetadata = (storage.object(forKey: Key.stripMetadata) as? Bool) ?? true
        usesDatePath = (storage.object(forKey: Key.usesDatePath) as? Bool) ?? true
        silentUpload = (storage.object(forKey: Key.silentUpload) as? Bool) ?? true
        uploadHistory = Self.decodeHistory(from: storage.data(forKey: Key.uploadHistory))
        storage.removeObject(forKey: Key.retiredPreservesFileName)
        do {
            hasStoredSecret = try secrets.containsSecret()
        } catch {
            errorMessage = localizedMessage(for: error)
        }
    }

    var configuration: R2Configuration {
        R2Configuration(
            accountID: accountID.trimmed,
            bucket: bucket.trimmed,
            accessKeyID: accessKeyID.trimmed,
            publicBaseURL: publicBaseURL.trimmed,
            objectPrefix: objectPrefix.trimmed,
            endpointURL: endpointURL.trimmed,
            region: region.trimmed,
            copyFormat: copyFormat,
            imageFormat: imageFormat,
            imageQuality: min(100, max(10, imageQuality)),
            maxImageWidth: max(0, maxImageWidth),
            stripMetadata: stripMetadata,
            usesDatePath: usesDatePath,
            silentUpload: silentUpload
        )
    }

    var endpointURLValidationMessage: String? {
        let value = endpointURL.trimmed
        guard !value.isEmpty else { return nil }
        return R2Configuration.isValidEndpointURL(value)
            ? nil
            : "请输入以 http:// 或 https:// 开头的有效 S3 Endpoint。"
    }

    var publicBaseURLValidationMessage: String? {
        let value = publicBaseURL.trimmed
        guard !value.isEmpty else { return nil }
        return R2PublicURLValidator.baseURL(from: value) == nil
            ? localization.string(
                "validation.publicURL",
                defaultValue: "请输入以 http:// 或 https:// 开头的有效地址。"
            )
            : nil
    }

    var objectPrefixValidationMessage: String? {
        R2ObjectPrefixValidator.isValid(objectPrefix.trimmed)
            ? nil
            : localization.string(
                "validation.objectPrefix",
                defaultValue: "对象前缀不能包含 . 或 .. 路径段。"
            )
    }

    func save() {
        if let endpointError = endpointURLValidationMessage {
            errorMessage = endpointError
            return
        }
        let previous = portableStore.currentValues()
        guard portableStore.commit([
            Key.bucket: .string(bucket.trimmed),
            Key.publicBaseURL: .string(publicBaseURL.trimmed),
            Key.objectPrefix: .string(objectPrefix.trimmed),
        ]) else {
            errorMessage = PluginKitLocalization.actionInvalidParameters
            return
        }
        if previous != portableStore.currentValues() { onPersistentPreferencesChange?() }
        storage.set(accountID.trimmed, forKey: Key.accountID)
        storage.set(endpointURL.trimmed, forKey: Key.endpointURL)
        storage.set(region.trimmed, forKey: Key.region)
        storage.set(accessKeyID.trimmed, forKey: Key.accessKeyID)
        persistOptions()
        do {
            if !secretAccessKey.trimmed.isEmpty {
                try secrets.saveSecret(secretAccessKey)
                secretAccessKey = ""
            }
            hasStoredSecret = try secrets.containsSecret()
            errorMessage = nil
        } catch {
            errorMessage = localizedMessage(for: error)
        }
    }

    /// Persists workflow toggles and preprocessing parameters immediately without re-writing credentials.
    func persistOptions() {
        let clampedQuality = min(100, max(10, imageQuality))
        let clampedWidth = max(0, maxImageWidth)
        imageQuality = clampedQuality
        maxImageWidth = clampedWidth
        storage.set(copyFormat.rawValue, forKey: Key.copyFormat)
        storage.set(imageFormat.rawValue, forKey: Key.imageFormat)
        storage.set(clampedQuality, forKey: Key.imageQuality)
        storage.set(clampedWidth, forKey: Key.maxImageWidth)
        storage.set(stripMetadata, forKey: Key.stripMetadata)
        storage.set(usesDatePath, forKey: Key.usesDatePath)
        storage.set(silentUpload, forKey: Key.silentUpload)
    }

    func recordUpload(result: R2UploadResult, byteCount: Int, uploadedAt: Date = Date()) {
        let publicURLString = result.url?.absoluteString
        let markdownString = result.url.map { R2CopyFormat.markdown.formatted(url: $0) }
        let entry = R2UploadHistoryEntry(
            id: UUID().uuidString,
            objectKey: result.objectKey,
            publicURL: publicURLString,
            markdownURL: markdownString,
            uploadedAt: uploadedAt,
            byteCount: max(0, byteCount)
        )
        var nextHistory = uploadHistory.filter { $0.objectKey != result.objectKey }
        nextHistory.insert(entry, at: 0)
        if nextHistory.count > Self.maxHistoryCount {
            nextHistory = Array(nextHistory.prefix(Self.maxHistoryCount))
        }
        uploadHistory = nextHistory
        if let encoded = try? JSONEncoder().encode(nextHistory) {
            storage.set(encoded, forKey: Key.uploadHistory)
        }
    }

    func clearHistory() {
        uploadHistory = []
        storage.removeObject(forKey: Key.uploadHistory)
    }

    private static func decodeHistory(from data: Data?) -> [R2UploadHistoryEntry] {
        guard let data,
              let entries = try? JSONDecoder().decode([R2UploadHistoryEntry].self, from: data) else {
            return []
        }
        return Array(entries.prefix(maxHistoryCount))
    }

    var onPersistentPreferencesChange: (() -> Void)?
    private static func portableStore(storage: any PluginStorage) -> PortablePreferencesStore {
        PortablePreferencesStore(storage: storage, fields: [
            Key.bucket: PortablePreferenceField(fallback: .string("")) {
                if case let .string(value) = $0 {
                    value.isEmpty || (value.utf8.count <= 63 && value.utf8.count >= 3
                        && value.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-.").contains($0) })
                } else { false }
            },
            Key.publicBaseURL: PortablePreferenceField(fallback: .string("")) {
                guard case let .string(value) = $0, value.utf8.count <= 2_048 else { return false }
                if value.isEmpty { return true }
                guard let parts = URLComponents(string: value), parts.user == nil, parts.password == nil else { return false }
                return R2PublicURLValidator.baseURL(from: value) != nil
            },
            Key.objectPrefix: PortablePreferenceField(fallback: .string("")) {
                if case let .string(value) = $0 { value.utf8.count <= 1_024 && R2ObjectPrefixValidator.isValid(value) } else { false }
            }
        ])
    }
    private var portableStore: PortablePreferencesStore { Self.portableStore(storage: storage) }
    func portableBackup() -> Data? { portableStore.backup() }
    func restorePortableBackup(_ data: Data) -> Bool {
        let previous = portableStore.currentValues()
        guard portableStore.restore(data) else { return false }
        bucket = storage.string(forKey: Key.bucket) ?? ""
        publicBaseURL = storage.string(forKey: Key.publicBaseURL) ?? ""
        objectPrefix = storage.string(forKey: Key.objectPrefix) ?? ""
        if previous != portableStore.currentValues() { onPersistentPreferencesChange?() }
        return true
    }

    func loadSecret() throws -> String {
        guard let secret = try secrets.loadSecret(), !secret.isEmpty else {
            throw R2UploadError.missingSecret
        }
        return secret
    }

    private func localizedMessage(for error: Error) -> String {
        if let secretError = error as? R2SecretStoreError {
            return secretError.message(localization: localization)
        }
        return error.localizedDescription
    }
}

protocol R2SecretStoring: Sendable {
    func containsSecret() throws -> Bool
    func loadSecret() throws -> String?
    func saveSecret(_ value: String) throws
}

struct R2KeychainSecretStore: R2SecretStoring {
    let service: String
    let account: String

    init(
        service: String = "cc.ggbond.mactools.cloudflare-r2",
        account: String = "secret-access-key",
        releaseChannel: String? = Bundle.main.object(forInfoDictionaryKey: "MTReleaseChannel") as? String
    ) {
        self.service = service + (releaseChannel == "nightly" ? ".nightly" : "")
        self.account = account
    }

    func containsSecret() throws -> Bool {
        var query = baseQuery
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess || status == errSecInteractionNotAllowed { return true }
        if status == errSecItemNotFound { return false }
        throw R2SecretStoreError.security(status)
    }

    func loadSecret() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw R2SecretStoreError.security(status)
        }
        return value
    }

    func saveSecret(_ value: String) throws {
        let value = value.trimmed
        guard !value.isEmpty else { return }
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecSuccess { return }
        guard status == errSecDuplicateItem else { throw R2SecretStoreError.security(status) }
        let update: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        guard updateStatus == errSecSuccess else { throw R2SecretStoreError.security(updateStatus) }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

enum R2SecretStoreError: LocalizedError {
    case security(OSStatus)

    var errorDescription: String? {
        message(localization: PluginLocalization(bundle: .main))
    }

    func message(localization: PluginLocalization) -> String {
        switch self {
        case let .security(status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return localization.format(
                "error.keychain.access",
                defaultValue: "无法访问钥匙串：%@（%d）",
                detail,
                status
            )
        }
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
