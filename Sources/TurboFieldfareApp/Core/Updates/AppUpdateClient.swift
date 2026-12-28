import Foundation

public protocol AppUpdateClient: Sendable {
    func fetchLatestRelease(repository: String) async throws -> AppUpdateRelease?
    func fetchExpectedSHA256(from url: URL) async throws -> String
    func downloadArchive(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws
}

public final class GitHubAppUpdateClient: AppUpdateClient, Sendable {
    private let session: URLSession
    private let userAgent: String

    public init(appVersion: String = "0.0.0", session: URLSession? = nil) {
        self.userAgent = "TurboFieldfare/\(appVersion)"
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 600
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }
    }

    public func fetchLatestRelease(repository: String) async throws -> AppUpdateRelease? {
        let validRepo = try AppUpdateGitHubParser.validateRepository(repository)
        guard let url = URL(string: "https://api.github.com/repos/\(validRepo)/releases?per_page=20") else {
            throw AppUpdateError.invalidRepository(repository)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw AppUpdateError.networkFailure(error.localizedDescription)
        }

        try Self.validateHTTPResponse(response, expectedAllowedHost: true)
        return try AppUpdateGitHubParser.parseLatestRelease(from: data)
    }

    public func fetchExpectedSHA256(from url: URL) async throws -> String {
        let validURL = try AppUpdateGitHubParser.validateAllowedHTTPSURL(url.absoluteString)
        var request = URLRequest(url: validURL)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw AppUpdateError.networkFailure(error.localizedDescription)
        }

        try Self.validateHTTPResponse(response, expectedAllowedHost: true)
        guard let text = String(data: data, encoding: .utf8) else {
            throw AppUpdateError.invalidResponse("Checksum file is not valid UTF-8.")
        }
        return try AppUpdateGitHubParser.parseSHA256(from: text)
    }

    public func downloadArchive(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let validURL = try AppUpdateGitHubParser.validateAllowedHTTPSURL(url.absoluteString)
        var request = URLRequest(url: validURL)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let error as CancellationError {
            throw error
        } catch {
            throw AppUpdateError.networkFailure(error.localizedDescription)
        }

        try Self.validateHTTPResponse(response, expectedAllowedHost: false)

        let expectedLength = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        let fileManager = FileManager.default
        let parent = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
            throw AppUpdateError.networkFailure("Could not create temporary download file.")
        }

        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        let chunkCapacity = 64 * 1024
        var buffer: [UInt8] = []
        buffer.reserveCapacity(chunkCapacity)

        var received: Int64 = 0
        var lastReportedTime = ContinuousClock.now
        var didReportInitial = false

        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                buffer.append(byte)
                if buffer.count >= chunkCapacity {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)

                    let now = ContinuousClock.now
                    if !didReportInitial || now - lastReportedTime >= .milliseconds(100) {
                        didReportInitial = true
                        lastReportedTime = now
                        onProgress(received, expectedLength)
                    }
                }
            }
            try Task.checkCancellation()
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: false)
            }
            try handle.synchronize()
            onProgress(received, expectedLength)
        } catch let error as CancellationError {
            try? fileManager.removeItem(at: destinationURL)
            throw error
        } catch {
            try? fileManager.removeItem(at: destinationURL)
            throw AppUpdateError.networkFailure(error.localizedDescription)
        }
    }

    private static func validateHTTPResponse(_ response: URLResponse,
                                             expectedAllowedHost: Bool) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.invalidResponse("Response was not HTTP.")
        }
        if let finalURL = http.url {
            guard finalURL.scheme?.lowercased() == "https" else {
                throw AppUpdateError.invalidURL(finalURL.absoluteString)
            }
            if expectedAllowedHost,
               let host = finalURL.host?.lowercased(),
               !AppUpdateGitHubParser.isAllowedHost(host) {
                throw AppUpdateError.invalidURL(finalURL.absoluteString)
            }
        }
        guard (200...299).contains(http.statusCode) else {
            let reason = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw AppUpdateError.httpError(statusCode: http.statusCode, message: reason)
        }
    }
}
