import Foundation
import Testing
@testable import TurboFieldfareAppCore

@Suite struct AppUpdateGitHubParserTests {
    @Test func picksNewestStableReleaseWithZipAndChecksum() throws {
        let json = """
        [
          {
            "tag_name": "v0.12.0-rc.1",
            "name": "Prerelease",
            "body": "skip",
            "draft": false,
            "prerelease": true,
            "html_url": "https://github.com/isuyu/turbo-fieldfare/releases/tag/v0.12.0-rc.1",
            "published_at": "2026-12-28T00:00:00Z",
            "assets": [
              { "name": "TurboFieldfare-v0.12.0-rc.1-arm64.zip", "size": 100, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.12.0-rc.1/TurboFieldfare-v0.12.0-rc.1-arm64.zip" },
              { "name": "TurboFieldfare-v0.12.0-rc.1-arm64.zip.sha256", "size": 80, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.12.0-rc.1/TurboFieldfare-v0.12.0-rc.1-arm64.zip.sha256" }
            ]
          },
          {
            "tag_name": "v0.13.0",
            "name": "Draft",
            "body": "skip",
            "draft": true,
            "prerelease": false,
            "html_url": "https://github.com/isuyu/turbo-fieldfare/releases/tag/v0.13.0",
            "published_at": "2026-12-28T00:00:00Z",
            "assets": [
              { "name": "TurboFieldfare-v0.13.0-arm64.zip", "size": 100, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.13.0/TurboFieldfare-v0.13.0-arm64.zip" },
              { "name": "TurboFieldfare-v0.13.0-arm64.zip.sha256", "size": 80, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.13.0/TurboFieldfare-v0.13.0-arm64.zip.sha256" }
            ]
          },
          {
            "tag_name": "v0.14.0",
            "name": "Missing checksum",
            "body": "skip",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/isuyu/turbo-fieldfare/releases/tag/v0.14.0",
            "published_at": "2026-12-28T00:00:00Z",
            "assets": [
              { "name": "TurboFieldfare-v0.14.0-arm64.zip", "size": 100, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.14.0/TurboFieldfare-v0.14.0-arm64.zip" }
            ]
          },
          {
            "tag_name": "v0.11.0",
            "name": "TurboFieldfare 0.11.0",
            "body": "Initial release",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/isuyu/turbo-fieldfare/releases/tag/v0.11.0",
            "published_at": "2026-12-27T19:53:56Z",
            "assets": [
              { "name": "TurboFieldfare-v0.11.0-arm64.zip", "size": 1234567, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.11.0/TurboFieldfare-v0.11.0-arm64.zip" },
              { "name": "TurboFieldfare-v0.11.0-arm64.zip.sha256", "size": 96, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.11.0/TurboFieldfare-v0.11.0-arm64.zip.sha256" }
            ]
          },
          {
            "tag_name": "v0.11.0-mac.2",
            "name": "TurboFieldfare 0.11.0 (build 2)",
            "body": "Rebuild notes",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/isuyu/turbo-fieldfare/releases/tag/v0.11.0-mac.2",
            "published_at": "2026-12-28T01:00:00Z",
            "assets": [
              { "name": "TurboFieldfare-v0.11.0-mac.2-arm64.zip", "size": 2234567, "browser_download_url": "https://objects.githubusercontent.com/some/path/TurboFieldfare-v0.11.0-mac.2-arm64.zip" },
              { "name": "TurboFieldfare-v0.11.0-mac.2-arm64.zip.sha256", "size": 96, "browser_download_url": "https://release-assets.githubusercontent.com/some/path/TurboFieldfare-v0.11.0-mac.2-arm64.zip.sha256" }
            ]
          }
        ]
        """

        let release = try #require(try AppUpdateGitHubParser.parseLatestRelease(from: Data(json.utf8)))
        #expect(release.tagName == "v0.11.0-mac.2")
        #expect(release.version == AppReleaseVersion("v0.11.0-mac.2"))
        #expect(release.archiveAssetName == "TurboFieldfare-v0.11.0-mac.2-arm64.zip")
        #expect(release.archiveSizeBytes == 2_234_567)
        #expect(release.releaseNotes == "Rebuild notes")
    }

    @Test func rejectsUntrustedOrNonHTTPSURLs() {
        let httpJSON = """
        [
          {
            "tag_name": "v0.12.0",
            "name": "Bad",
            "body": "",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/isuyu/turbo-fieldfare/releases/tag/v0.12.0",
            "assets": [
              { "name": "TurboFieldfare-v0.12.0-arm64.zip", "size": 100, "browser_download_url": "http://github.com/isuyu/turbo-fieldfare/releases/download/v0.12.0/TurboFieldfare-v0.12.0-arm64.zip" },
              { "name": "TurboFieldfare-v0.12.0-arm64.zip.sha256", "size": 80, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.12.0/TurboFieldfare-v0.12.0-arm64.zip.sha256" }
            ]
          }
        ]
        """
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateGitHubParser.parseLatestRelease(from: Data(httpJSON.utf8))
        }

        let evilHostJSON = """
        [
          {
            "tag_name": "v0.12.0",
            "name": "Evil",
            "body": "",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/isuyu/turbo-fieldfare/releases/tag/v0.12.0",
            "assets": [
              { "name": "TurboFieldfare-v0.12.0-arm64.zip", "size": 100, "browser_download_url": "https://evil.example.com/TurboFieldfare-v0.12.0-arm64.zip" },
              { "name": "TurboFieldfare-v0.12.0-arm64.zip.sha256", "size": 80, "browser_download_url": "https://github.com/isuyu/turbo-fieldfare/releases/download/v0.12.0/TurboFieldfare-v0.12.0-arm64.zip.sha256" }
            ]
          }
        ]
        """
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateGitHubParser.parseLatestRelease(from: Data(evilHostJSON.utf8))
        }
    }

    @Test func parsesAndValidatesSHA256() throws {
        let digest = String(repeating: "aB", count: 32)
        let expected = digest.lowercased()
        #expect(try AppUpdateGitHubParser.parseSHA256(from: "\(digest)  TurboFieldfare-v0.11.0-arm64.zip\n") == expected)
        #expect(try AppUpdateGitHubParser.parseSHA256(from: "  \(digest)\n") == expected)
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateGitHubParser.parseSHA256(from: "not-a-hash  file.zip")
        }
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateGitHubParser.parseSHA256(from: "   \n")
        }
    }

    @Test func validatesRepositoryFormat() throws {
        #expect(try AppUpdateGitHubParser.validateRepository("isuyu/turbo-fieldfare") == "isuyu/turbo-fieldfare")
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateGitHubParser.validateRepository("bad repo")
        }
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateGitHubParser.validateRepository("../evil")
        }
    }
}
