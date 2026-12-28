import Foundation
import TurboFieldfare

public struct AppBundleInstallTarget: Equatable, Sendable {
    public let bundleURL: URL
    public let isWritable: Bool
    public let isAppTranslocated: Bool

    public var canInstallInPlace: Bool {
        isWritable && !isAppTranslocated
    }

    public init(bundleURL: URL, isWritable: Bool, isAppTranslocated: Bool) {
        self.bundleURL = bundleURL
        self.isWritable = isWritable
        self.isAppTranslocated = isAppTranslocated
    }

    public static func detect(bundleURL: URL = Bundle.main.bundleURL,
                              fileManager: FileManager = .default) -> AppBundleInstallTarget? {
        guard bundleURL.pathExtension.lowercased() == "app" else {
            return nil
        }
        let standardized = bundleURL.standardizedFileURL
        let path = standardized.path
        let isTranslocated = path.contains("/AppTranslocation/")
        let parentURL = standardized.deletingLastPathComponent()
        let isWritable = fileManager.isWritableFile(atPath: parentURL.path)
            && fileManager.isWritableFile(atPath: path)
        return AppBundleInstallTarget(
            bundleURL: standardized,
            isWritable: isWritable,
            isAppTranslocated: isTranslocated
        )
    }
}

public enum AppUpdateInstaller {
    private static let requiredExecutables = ["TurboFieldfareMac", "TurboFieldfareDecodeService"]

    public static func defaultStagingParentURL(fileManager: FileManager = .default) -> URL {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        return caches
            .appendingPathComponent("com.turbofieldfare.mac", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    public static func defaultLogFileURL(fileManager: FileManager = .default) -> URL {
        let logs = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/TurboFieldfare", isDirectory: true)
        return logs.appendingPathComponent("updater.log")
    }

    public static func stageAndVerify(
        archiveURL: URL,
        expectedSHA256: String,
        expectedBundleIdentifier: String = "com.turbofieldfare.mac",
        stagingDirectory: URL,
        runResourceSelfCheck: Bool = true
    ) throws -> URL {
        let fileManager = FileManager.default
        let normalizedExpected = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. Verify archive SHA-256 before extracting anything.
        let actualSHA256: String
        do {
            actualSHA256 = try Sha256Verifier.hashFile(at: archiveURL).lowercased()
        } catch {
            throw AppUpdateError.verificationFailed("Could not compute archive checksum: \(error.localizedDescription)")
        }
        guard actualSHA256 == normalizedExpected else {
            throw AppUpdateError.checksumMismatch(expected: normalizedExpected, actual: actualSHA256)
        }

        // 2. Extract with ditto.
        let extractedDir = stagingDirectory.appendingPathComponent("extracted", isDirectory: true)
        if fileManager.fileExists(atPath: extractedDir.path) {
            try fileManager.removeItem(at: extractedDir)
        }
        try fileManager.createDirectory(at: extractedDir, withIntermediateDirectories: true)

        let dittoResult = try runProcess(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", archiveURL.path, extractedDir.path],
            timeout: .seconds(120)
        )
        guard dittoResult.exitCode == 0 else {
            throw AppUpdateError.extractionFailed(dittoResult.combinedOutput.isEmpty
                ? "ditto exited with status \(dittoResult.exitCode)."
                : dittoResult.combinedOutput)
        }

        // 3. Locate TurboFieldfare.app (or a single top-level .app) and confirm it is not a symlink.
        let stagedAppURL = try locateAppBundle(in: extractedDir, fileManager: fileManager)

        // 4. Strip quarantine xattr if present.
        _ = try? runProcess(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path],
            timeout: .seconds(30)
        )

        // 5. Verify Info.plist metadata.
        let infoPlistURL = stagedAppURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw AppUpdateError.verificationFailed("Contents/Info.plist could not be read.")
        }
        let bundleID = plist["CFBundleIdentifier"] as? String
        guard bundleID == expectedBundleIdentifier else {
            throw AppUpdateError.verificationFailed("Unexpected bundle identifier: \(bundleID ?? "missing").")
        }
        let executableName = plist["CFBundleExecutable"] as? String
        guard executableName == "TurboFieldfareMac" else {
            throw AppUpdateError.verificationFailed("Unexpected CFBundleExecutable: \(executableName ?? "missing").")
        }

        // 6. Verify required executables exist and are executable.
        let macOSDir = stagedAppURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        for name in requiredExecutables {
            let executableURL = macOSDir.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: executableURL.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  fileManager.isExecutableFile(atPath: executableURL.path) else {
                throw AppUpdateError.verificationFailed("Missing executable: Contents/MacOS/\(name).")
            }
        }

        // 7. Verify code signatures (matching Scripts/build_app.rb standard vs legacy layouts).
        let legacyBundleMarker = stagedAppURL.appendingPathComponent("TurboFieldfare_TurboFieldfare.bundle")
        if fileManager.fileExists(atPath: legacyBundleMarker.path) {
            let bareVerifyDir = stagingDirectory.appendingPathComponent(".signature-check", isDirectory: true)
            if fileManager.fileExists(atPath: bareVerifyDir.path) {
                try? fileManager.removeItem(at: bareVerifyDir)
            }
            try fileManager.createDirectory(at: bareVerifyDir, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: bareVerifyDir) }

            for name in requiredExecutables {
                let source = macOSDir.appendingPathComponent(name)
                let copy = bareVerifyDir.appendingPathComponent(name)
                try fileManager.copyItem(at: source, to: copy)
                let verify = try runProcess(
                    executable: "/usr/bin/codesign",
                    arguments: ["--verify", copy.path],
                    timeout: .seconds(30)
                )
                guard verify.exitCode == 0 else {
                    throw AppUpdateError.verificationFailed("Signature verification failed for \(name): \(verify.combinedOutput)")
                }
            }
        } else {
            let verify = try runProcess(
                executable: "/usr/bin/codesign",
                arguments: ["--verify", "--strict", stagedAppURL.path],
                timeout: .seconds(30)
            )
            guard verify.exitCode == 0 else {
                throw AppUpdateError.verificationFailed("App bundle signature verification failed: \(verify.combinedOutput)")
            }
        }

        // 8. Execute --check-resources on both binaries when requested.
        if runResourceSelfCheck {
            for name in requiredExecutables {
                let executable = macOSDir.appendingPathComponent(name)
                let check = try runProcess(
                    executable: executable.path,
                    arguments: ["--check-resources"],
                    timeout: .seconds(30)
                )
                guard check.exitCode == 0 else {
                    throw AppUpdateError.verificationFailed("\(name) --check-resources failed: \(check.combinedOutput)")
                }
            }
        }

        return stagedAppURL
    }

    public static func writeSwapHelperScript(
        targetAppURL: URL,
        stagedAppURL: URL,
        stagingDirectory: URL,
        currentPID: Int32,
        relaunch: Bool = true,
        logFileURL: URL? = nil
    ) throws -> URL {
        let fileManager = FileManager.default
        let resolvedLogURL = logFileURL ?? defaultLogFileURL(fileManager: fileManager)
        try fileManager.createDirectory(at: resolvedLogURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let scriptURL = stagingDirectory.appendingPathComponent("apply-update.sh")
        let targetResolved = targetAppURL.resolvingSymlinksInPath().path
        let targetLiteral = targetAppURL.standardizedFileURL.path
        let parentDir = targetAppURL.standardizedFileURL.deletingLastPathComponent().path

        let script = """
        #!/bin/sh
        set -u
        trap '' HUP

        PARENT_PID=\(shellQuote(String(currentPID)))
        TARGET_APP=\(shellQuote(targetLiteral))
        TARGET_APP_REAL=\(shellQuote(targetResolved))
        PARENT_DIR=\(shellQuote(parentDir))
        STAGED_APP=\(shellQuote(stagedAppURL.standardizedFileURL.path))
        STAGING_DIR=\(shellQuote(stagingDirectory.standardizedFileURL.path))
        LOG_FILE=\(shellQuote(resolvedLogURL.standardizedFileURL.path))
        RELAUNCH=\(relaunch ? "1" : "0")

        log() {
            printf '%s [updater] %s\\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1" >> "$LOG_FILE" 2>/dev/null || true
        }

        has_running_bundle_process() {
            /bin/ps -axww -o comm= | while IFS= read -r proc; do
                case "$proc" in
                    "$TARGET_APP/Contents/MacOS/"*|"$TARGET_APP_REAL/Contents/MacOS/"*)
                        exit 10
                        ;;
                esac
            done
            if [ "$?" -eq 10 ]; then
                return 0
            fi
            return 1
        }

        log "Starting update swap for $TARGET_APP (waiting for PID $PARENT_PID)"

        WAIT_COUNT=0
        MAX_WAITS=450
        while [ "$WAIT_COUNT" -lt "$MAX_WAITS" ]; do
            PID_ALIVE=0
            if kill -0 "$PARENT_PID" 2>/dev/null; then
                PID_ALIVE=1
            fi
            PROCS_ALIVE=0
            if has_running_bundle_process; then
                PROCS_ALIVE=1
            fi
            if [ "$PID_ALIVE" -eq 0 ] && [ "$PROCS_ALIVE" -eq 0 ]; then
                break
            fi
            sleep 0.1
            WAIT_COUNT=$((WAIT_COUNT + 1))
        done

        if [ "$WAIT_COUNT" -ge "$MAX_WAITS" ]; then
            log "Timed out waiting for app or decode helper to exit; aborting without modifying $TARGET_APP"
            exit 1
        fi

        if [ ! -f "$TARGET_APP/Contents/Info.plist" ] || ! grep -q "com.turbofieldfare.mac" "$TARGET_APP/Contents/Info.plist"; then
            log "Refusing to replace unexpected directory at $TARGET_APP"
            exit 1
        fi

        STAGED_SIBLING="$PARENT_DIR/.TurboFieldfare.update-staging-$$.app"
        BACKUP_SIBLING="$PARENT_DIR/.TurboFieldfare.update-backup-$$.app"

        rm -rf "$STAGED_SIBLING" "$BACKUP_SIBLING"

        if ! /usr/bin/ditto "$STAGED_APP" "$STAGED_SIBLING"; then
            log "Failed to copy staged app to $STAGED_SIBLING"
            rm -rf "$STAGED_SIBLING"
            exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$STAGED_SIBLING" 2>/dev/null || true

        if ! mv "$TARGET_APP" "$BACKUP_SIBLING"; then
            log "Failed to move existing app to backup $BACKUP_SIBLING"
            rm -rf "$STAGED_SIBLING"
            exit 1
        fi

        if mv "$STAGED_SIBLING" "$TARGET_APP"; then
            log "Successfully swapped $TARGET_APP"
            rm -rf "$BACKUP_SIBLING"
            rm -rf "$STAGING_DIR"
            if [ "$RELAUNCH" -eq 1 ]; then
                sleep 0.3
                /usr/bin/open -n "$TARGET_APP" >> "$LOG_FILE" 2>&1 || log "Failed to relaunch $TARGET_APP"
            fi
            exit 0
        else
            log "Failed to move staged app into place; rolling back"
            mv "$BACKUP_SIBLING" "$TARGET_APP" || log "CRITICAL: rollback move failed"
            rm -rf "$STAGED_SIBLING"
            exit 1
        fi
        """

        try Data(script.utf8).write(to: scriptURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    public static func launchSwapHelper(scriptURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AppUpdateError.launchHelperFailed(error.localizedDescription)
        }
    }

    private static func locateAppBundle(in extractedDir: URL,
                                        fileManager: FileManager) throws -> URL {
        let directCandidate = extractedDir.appendingPathComponent("TurboFieldfare.app")
        let candidate: URL
        if fileManager.fileExists(atPath: directCandidate.path) {
            candidate = directCandidate
        } else {
            let contents = try fileManager.contentsOfDirectory(
                at: extractedDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
            let apps = contents.filter { $0.pathExtension.lowercased() == "app" }
            guard apps.count == 1, let single = apps.first else {
                throw AppUpdateError.verificationFailed("Archive must contain a single TurboFieldfare.app bundle.")
            }
            candidate = single
        }

        let values = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, values.isDirectory == true else {
            throw AppUpdateError.verificationFailed("Extracted app bundle must be a real directory, not a symlink.")
        }
        return candidate
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private struct ProcessResult {
        let exitCode: Int32
        let combinedOutput: String
    }

    private static func runProcess(executable: String,
                                   arguments: [String],
                                   timeout: Duration) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        try process.run()

        let timeoutSeconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        if exitSemaphore.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            _ = exitSemaphore.wait(timeout: .now() + 2)
            throw AppUpdateError.verificationFailed("\(URL(fileURLWithPath: executable).lastPathComponent) timed out.")
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let outText = String(data: stdoutData, encoding: .utf8) ?? ""
        let errText = String(data: stderrData, encoding: .utf8) ?? ""
        let combined = [outText, errText]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        return ProcessResult(exitCode: process.terminationStatus, combinedOutput: combined)
    }
}
