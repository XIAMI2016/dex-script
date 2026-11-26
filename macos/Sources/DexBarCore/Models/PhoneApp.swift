import Foundation

public struct PhoneApp: Identifiable, Hashable, Codable, Sendable {
    public var id: String { packageName }
    public let packageName: String
    public let englishName: String
    public var customName: String?
    public let isSystem: Bool

    public init(
        packageName: String,
        englishName: String,
        customName: String? = nil,
        isSystem: Bool = false
    ) {
        self.packageName = packageName
        self.englishName = englishName
        self.customName = customName
        self.isSystem = isSystem
    }

    public var displayName: String {
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customName
        }
        if !englishName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return englishName
        }
        return packageName.split(separator: ".").last.map(String.init) ?? packageName
    }

    public func matches(query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        if displayName.lowercased().contains(q) { return true }
        if englishName.lowercased().contains(q) { return true }
        if packageName.lowercased().contains(q) { return true }
        return false
    }
}
