import Foundation

public struct AppUpdateRelease: Equatable, Sendable, Identifiable {
    public let tagName: String
    public let version: AppReleaseVersion
    public let name: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let archiveAssetName: String
    public let archiveDownloadURL: URL
    public let archiveSizeBytes: Int64?
    public let checksumDownloadURL: URL

    public var id: String { tagName }

    public init(tagName: String,
                version: AppReleaseVersion,
                name: String,
                releaseNotes: String,
                htmlURL: URL,
                publishedAt: Date?,
                archiveAssetName: String,
                archiveDownloadURL: URL,
                archiveSizeBytes: Int64?,
                checksumDownloadURL: URL) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.archiveAssetName = archiveAssetName
        self.archiveDownloadURL = archiveDownloadURL
        self.archiveSizeBytes = archiveSizeBytes
        self.checksumDownloadURL = checksumDownloadURL
    }
}

public enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case invalidRepository(String)
    case invalidURL(String)
    case httpError(statusCode: Int, message: String)
    case networkFailure(String)
    case invalidResponse(String)
    case missingChecksumAsset(String)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case verificationFailed(String)
    case unsupportedInstallLocation(String)
    case launchHelperFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRepository(let repository):
            return "Invalid update repository: \(repository)."
        case .invalidURL(let urlString):
            return "Rejected untrusted or invalid update URL: \(urlString)."
        case .httpError(let statusCode, let message):
            if statusCode == 403 || statusCode == 429 {
                return "GitHub API rate limit reached (HTTP \(statusCode)). Try again later."
            }
            return "Update server returned HTTP \(statusCode): \(message)."
        case .networkFailure(let message):
            return "Network error while checking or downloading updates: \(message)."
        case .invalidResponse(let message):
            return "Unexpected update response: \(message)."
        case .missingChecksumAsset(let expected):
            return "Release is missing required checksum asset \(expected)."
        case .checksumMismatch(let expected, let actual):
            return "Downloaded update failed SHA-256 verification (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
        case .extractionFailed(let message):
            return "Could not extract update archive: \(message)."
        case .verificationFailed(let message):
            return "Downloaded app failed verification: \(message)."
        case .unsupportedInstallLocation(let message):
            return message
        case .launchHelperFailed(let message):
            return "Could not launch the update installer: \(message)."
        }
    }
}

public enum AppUpdateGitHubParser {
    public static let allowedDownloadHosts: Set<String> = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    private struct GitHubReleaseDTO: Decodable {
        let tagName: String
        let name: String?
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let htmlURL: String
        let publishedAt: String?
        let assets: [GitHubAssetDTO]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case draft
            case prerelease
            case htmlURL = "html_url"
            case publishedAt = "published_at"
            case assets
        }
    }

    private struct GitHubAssetDTO: Decodable {
        let name: String
        let size: Int64?
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case size
            case browserDownloadURL = "browser_download_url"
        }
    }

    public static func validateRepository(_ repository: String) throws -> String {
        let trimmed = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            throw AppUpdateError.invalidRepository(repository)
        }
        for part in parts {
            guard !part.isEmpty,
                  part != ".",
                  part != "..",
                  part.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-") }) else {
                throw AppUpdateError.invalidRepository(repository)
            }
        }
        return trimmed
    }

    public static func validateAllowedHTTPSURL(_ raw: String) throws -> URL {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host?.lowercased(),
              isAllowedHost(host) else {
            throw AppUpdateError.invalidURL(raw)
        }
        return url
    }

    public static func isAllowedHost(_ host: String) -> Bool {
        let normalized = host.lowercased()
        if allowedDownloadHosts.contains(normalized) {
            return true
        }
        return normalized.hasSuffix(".githubusercontent.com")
    }

    public static func parseLatestRelease(from data: Data) throws -> AppUpdateRelease? {
        let decoder = JSONDecoder()
        let dtos: [GitHubReleaseDTO]
        do {
            dtos = try decoder.decode([GitHubReleaseDTO].self, from: data)
        } catch {
            throw AppUpdateError.invalidResponse("Could not decode GitHub releases JSON: \(error.localizedDescription)")
        }

        let fractionalDateFormatter = ISO8601DateFormatter()
        fractionalDateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standardDateFormatter = ISO8601DateFormatter()
        standardDateFormatter.formatOptions = [.withInternetDateTime]

        var bestRelease: AppUpdateRelease?

        for dto in dtos {
            guard !dto.draft, !dto.prerelease else { continue }
            guard let version = AppReleaseVersion(dto.tagName) else { continue }

            let archiveAssets = dto.assets.filter {
                $0.name.hasPrefix("TurboFieldfare-") && $0.name.hasSuffix("-arm64.zip")
            }
            guard let archiveAsset = archiveAssets.first else { continue }

            let checksumName = "\(archiveAsset.name).sha256"
            guard let checksumAsset = dto.assets.first(where: { $0.name == checksumName }) else {
                continue
            }

            let htmlURL = try validateAllowedHTTPSURL(dto.htmlURL)
            let archiveURL = try validateAllowedHTTPSURL(archiveAsset.browserDownloadURL)
            let checksumURL = try validateAllowedHTTPSURL(checksumAsset.browserDownloadURL)

            let publishedAt: Date? = dto.publishedAt.flatMap {
                fractionalDateFormatter.date(from: $0) ?? standardDateFormatter.date(from: $0)
            }

            let displayName = (dto.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? "TurboFieldfare \(dto.tagName)"

            let candidate = AppUpdateRelease(
                tagName: dto.tagName,
                version: version,
                name: displayName,
                releaseNotes: dto.body ?? "",
                htmlURL: htmlURL,
                publishedAt: publishedAt,
                archiveAssetName: archiveAsset.name,
                archiveDownloadURL: archiveURL,
                archiveSizeBytes: archiveAsset.size,
                checksumDownloadURL: checksumURL
            )

            if let currentBest = bestRelease {
                if candidate.version > currentBest.version {
                    bestRelease = candidate
                }
            } else {
                bestRelease = candidate
            }
        }

        return bestRelease
    }

    /// Parses `<64-hex>  <filename>` or bare `<64-hex>`, returning lowercase hex.
    public static func parseSHA256(from text: String) throws -> String {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let firstLine = lines.first else {
            throw AppUpdateError.invalidResponse("Checksum file is empty.")
        }
        let token = firstLine
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .first
            .map(String.init) ?? ""
        let normalized = token.lowercased()
        guard normalized.count == 64,
              normalized.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
            throw AppUpdateError.invalidResponse("Checksum file does not contain a valid SHA-256 digest.")
        }
        return normalized
    }
}
