import Foundation
import Testing
import TurboFieldfare
@testable import TurboFieldfareAppCore

@Suite struct AppUpdateInstallerTests {
    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw AppUpdateError.verificationFailed("\(executable) failed: \(err)")
        }
    }

    private static func makeDummyApp(at appURL: URL,
                                     bundleID: String = "com.turbofieldfare.mac",
                                     version: String = "0.12.0") throws {
        let fileManager = FileManager.default
        let macOS = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fileManager.createDirectory(at: macOS, withIntermediateDirectories: true)

        for name in ["TurboFieldfareMac", "TurboFieldfareDecodeService"] {
            let target = macOS.appendingPathComponent(name)
            try fileManager.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: target)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        }

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>TurboFieldfareMac</string>
        <key>CFBundleIdentifier</key><string>\(bundleID)</string>
        <key>CFBundleName</key><string>TurboFieldfare</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>CFBundleShortVersionString</key><string>\(version)</string>
        <key>CFBundleVersion</key><string>\(version)</string>
        </dict></plist>
        """
        try Data(plist.utf8).write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        for name in ["TurboFieldfareMac", "TurboFieldfareDecodeService"] {
            try run("/usr/bin/codesign", ["--force", "--sign", "-", macOS.appendingPathComponent(name).path])
        }
        try run("/usr/bin/codesign", ["--force", "--sign", "-", appURL.path])
    }

    private static func zipApp(appURL: URL, to archiveURL: URL) throws -> String {
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", appURL.path, archiveURL.path])
        return try Sha256Verifier.hashFile(at: archiveURL)
    }

    @Test func stageAndVerifyRejectsChecksumMismatchBeforeExtraction() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-installer-mismatch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let archiveURL = root.appendingPathComponent("update.zip")
        try Data("not-a-zip".utf8).write(to: archiveURL)

        let staging = root.appendingPathComponent("staging", isDirectory: true)
        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateInstaller.stageAndVerify(
                archiveURL: archiveURL,
                expectedSHA256: String(repeating: "a", count: 64),
                stagingDirectory: staging,
                runResourceSelfCheck: false
            )
        }
        #expect(!FileManager.default.fileExists(atPath: staging.appendingPathComponent("extracted").path))
    }

    @Test func stageAndVerifyAcceptsValidBundleAndRejectsWrongBundleID() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-installer-verify-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let goodApp = root.appendingPathComponent("good/TurboFieldfare.app", isDirectory: true)
        try Self.makeDummyApp(at: goodApp, bundleID: "com.turbofieldfare.mac", version: "0.12.0")
        let goodZip = root.appendingPathComponent("good.zip")
        let goodHash = try Self.zipApp(appURL: goodApp, to: goodZip)

        let staged = try AppUpdateInstaller.stageAndVerify(
            archiveURL: goodZip,
            expectedSHA256: goodHash,
            stagingDirectory: root.appendingPathComponent("staging-good", isDirectory: true),
            runResourceSelfCheck: false
        )
        #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent("Contents/Info.plist").path))

        let badApp = root.appendingPathComponent("bad/TurboFieldfare.app", isDirectory: true)
        try Self.makeDummyApp(at: badApp, bundleID: "com.example.other", version: "0.12.0")
        let badZip = root.appendingPathComponent("bad.zip")
        let badHash = try Self.zipApp(appURL: badApp, to: badZip)

        #expect(throws: AppUpdateError.self) {
            _ = try AppUpdateInstaller.stageAndVerify(
                archiveURL: badZip,
                expectedSHA256: badHash,
                stagingDirectory: root.appendingPathComponent("staging-bad", isDirectory: true),
                runResourceSelfCheck: false
            )
        }
    }

    @Test func swapHelperWaitsForHelperProcessThenAtomicallySwapsAndCleansUp() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-installer-swap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let targetApp = root.appendingPathComponent("TurboFieldfare.app", isDirectory: true)
        try Self.makeDummyApp(at: targetApp, version: "0.11.0")

        let stagingDir = root.appendingPathComponent("staging", isDirectory: true)
        let stagedApp = stagingDir.appendingPathComponent("extracted/TurboFieldfare.app", isDirectory: true)
        try Self.makeDummyApp(at: stagedApp, version: "0.12.0")

        let helper = Process()
        helper.executableURL = targetApp.appendingPathComponent("Contents/MacOS/TurboFieldfareDecodeService")
        helper.arguments = ["1"]
        try helper.run()

        let logURL = root.appendingPathComponent("updater.log")
        let scriptURL = try AppUpdateInstaller.writeSwapHelperScript(
            targetAppURL: targetApp,
            stagedAppURL: stagedApp,
            stagingDirectory: stagingDir,
            currentPID: helper.processIdentifier,
            relaunch: false,
            logFileURL: logURL
        )

        try AppUpdateInstaller.launchSwapHelper(scriptURL: scriptURL)

        // While the helper is still alive, targetApp must still contain 0.11.0.
        Thread.sleep(forTimeInterval: 0.25)
        if helper.isRunning {
            let livePlist = try String(contentsOf: targetApp.appendingPathComponent("Contents/Info.plist"), encoding: .utf8)
            #expect(livePlist.contains("<string>0.11.0</string>"))
        }

        helper.waitUntilExit()

        let deadline = Date().addingTimeInterval(15)
        var swapped = false
        while Date() < deadline {
            if let plist = try? String(contentsOf: targetApp.appendingPathComponent("Contents/Info.plist"), encoding: .utf8),
               plist.contains("<string>0.12.0</string>"),
               !FileManager.default.fileExists(atPath: stagingDir.path) {
                swapped = true
                break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        #expect(swapped, "Swap script should replace app with 0.12.0 and remove staging dir")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let leftovers = siblings.filter { $0.hasPrefix(".TurboFieldfare.update-") }
        #expect(leftovers.isEmpty, "Unexpected leftover swap files: \(leftovers)")
    }
}
