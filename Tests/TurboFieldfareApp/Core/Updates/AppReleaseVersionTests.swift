import Foundation
import Testing
@testable import TurboFieldfareAppCore

@Suite struct AppReleaseVersionTests {
    @Test(arguments: [
        ("0.11.0", [0, 11, 0], 0, "0.11.0"),
        ("v0.11.0", [0, 11, 0], 0, "0.11.0"),
        (" V1.2.3 \n", [1, 2, 3], 0, "1.2.3"),
        ("v0.11.0-mac.2", [0, 11, 0], 2, "0.11.0 (build 2)"),
        ("0.11.0-mac.0", [0, 11, 0], 0, "0.11.0"),
        ("0.4", [0, 4], 0, "0.4"),
    ])
    func parsesValidVersions(raw: String, expectedComponents: [Int], expectedBuild: Int, expectedDisplay: String) throws {
        let parsed = try #require(AppReleaseVersion(raw))
        #expect(parsed.components == expectedComponents)
        #expect(parsed.buildRevision == expectedBuild)
        #expect(parsed.displayString == expectedDisplay)
    }

    @Test(arguments: [
        "",
        "   ",
        "v",
        "v0.11.0-rc.1",
        "0.11.0-beta.1",
        "0.11.0-mac",
        "0.11.0-mac.",
        "0.11.0-mac.abc",
        "0..11",
        "abc.def",
        "0.11.-1",
    ])
    func rejectsInvalidVersions(raw: String) {
        #expect(AppReleaseVersion(raw) == nil)
    }

    @Test func orderingCoversBaseComponentsAndBuildRevisions() throws {
        let v0101 = try #require(AppReleaseVersion("0.10.1"))
        let v0110 = try #require(AppReleaseVersion("v0.11.0"))
        let v011 = try #require(AppReleaseVersion("0.11"))
        let v0110Mac1 = try #require(AppReleaseVersion("v0.11.0-mac.1"))
        let v0110Mac2 = try #require(AppReleaseVersion("v0.11.0-mac.2"))
        let v0120 = try #require(AppReleaseVersion("0.12.0"))

        #expect(v0110 == v011)
        #expect(v0110.hashValue == v011.hashValue)
        #expect(v0101 < v0110)
        #expect(v0110 < v0110Mac1)
        #expect(v0110Mac1 < v0110Mac2)
        #expect(v0110Mac2 < v0120)
    }

    @Test func currentPrefersReleaseTagThenShortVersionThenFallback() {
        #expect(
            AppReleaseVersion.current(
                infoDictionary: [
                    "TurboFieldfareReleaseTag": "v0.11.0-mac.3",
                    "CFBundleShortVersionString": "0.11.0",
                ],
                fallbackShortVersion: "0.10.1"
            ) == AppReleaseVersion("v0.11.0-mac.3")
        )
        #expect(
            AppReleaseVersion.current(
                infoDictionary: [
                    "TurboFieldfareReleaseTag": "invalid",
                    "CFBundleShortVersionString": "0.11.0",
                ],
                fallbackShortVersion: "0.10.1"
            ) == AppReleaseVersion("0.11.0")
        )
        #expect(
            AppReleaseVersion.current(
                infoDictionary: nil,
                fallbackShortVersion: "0.10.1"
            ) == AppReleaseVersion("0.10.1")
        )
    }
}
