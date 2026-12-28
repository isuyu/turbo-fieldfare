import Foundation

/// Parsed semantic-like version with optional fork macOS rebuild revision (`-mac.N`).
public struct AppReleaseVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let components: [Int]
    public let buildRevision: Int

    public init?(components: [Int], buildRevision: Int = 0) {
        guard !components.isEmpty,
              components.allSatisfy({ $0 >= 0 }),
              buildRevision >= 0 else {
            return nil
        }
        self.components = components
        self.buildRevision = buildRevision
    }

    /// Parses tags such as `0.11.0`, `v0.11.0`, or `v0.11.0-mac.2`.
    /// Rejects empty strings, non-numeric segments, and prereleases such as `-rc.1`.
    public init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        let versionPart: Substring
        let buildRevision: Int
        if let dashIndex = trimmed.firstIndex(of: "-") {
            versionPart = trimmed[..<dashIndex]
            let suffix = trimmed[trimmed.index(after: dashIndex)...]
            guard suffix.hasPrefix("mac.") else { return nil }
            let revisionText = suffix.dropFirst(4)
            guard !revisionText.isEmpty,
                  revisionText.allSatisfy(\.isASCII),
                  revisionText.allSatisfy(\.isNumber),
                  let parsedRevision = Int(revisionText),
                  parsedRevision >= 0 else {
                return nil
            }
            buildRevision = parsedRevision
        } else {
            versionPart = trimmed[...]
            buildRevision = 0
        }

        let rawSegments = versionPart.split(separator: ".", omittingEmptySubsequences: false)
        guard !rawSegments.isEmpty else { return nil }
        var parsedComponents: [Int] = []
        parsedComponents.reserveCapacity(rawSegments.count)
        for segment in rawSegments {
            guard !segment.isEmpty,
                  segment.allSatisfy(\.isASCII),
                  segment.allSatisfy(\.isNumber),
                  let value = Int(segment),
                  value >= 0 else {
                return nil
            }
            parsedComponents.append(value)
        }

        self.components = parsedComponents
        self.buildRevision = buildRevision
    }

    public var displayString: String {
        let base = components.map(String.init).joined(separator: ".")
        if buildRevision > 0 {
            return "\(base) (build \(buildRevision))"
        }
        return base
    }

    public var description: String {
        let base = components.map(String.init).joined(separator: ".")
        if buildRevision > 0 {
            return "\(base)-mac.\(buildRevision)"
        }
        return base
    }

    public static func < (lhs: AppReleaseVersion, rhs: AppReleaseVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right {
                return left < right
            }
        }
        return lhs.buildRevision < rhs.buildRevision
    }

    public static func == (lhs: AppReleaseVersion, rhs: AppReleaseVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right {
                return false
            }
        }
        return lhs.buildRevision == rhs.buildRevision
    }

    public func hash(into hasher: inout Hasher) {
        var trimmed = components
        while trimmed.count > 1, trimmed.last == 0 {
            trimmed.removeLast()
        }
        hasher.combine(trimmed)
        hasher.combine(buildRevision)
    }

    /// Resolves the running app's version, preferring `TurboFieldfareReleaseTag`,
    /// then `CFBundleShortVersionString`, then `fallbackShortVersion`.
    public static func current(infoDictionary: [String: Any]?,
                               fallbackShortVersion: String) -> AppReleaseVersion {
        if let rawTag = infoDictionary?["TurboFieldfareReleaseTag"] as? String,
           let parsed = AppReleaseVersion(rawTag) {
            return parsed
        }
        if let rawShort = infoDictionary?["CFBundleShortVersionString"] as? String,
           let parsed = AppReleaseVersion(rawShort) {
            return parsed
        }
        if let parsed = AppReleaseVersion(fallbackShortVersion) {
            return parsed
        }
        return AppReleaseVersion(components: [0, 0, 0])!
    }
}
