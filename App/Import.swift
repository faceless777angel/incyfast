import Foundation

final class SameSite: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let origin = task.originalRequest?.url, let next = request.url,
              next.scheme?.lowercased() == "https", next.host?.lowercased() == origin.host?.lowercased(),
              (next.port ?? 443) == (origin.port ?? 443), next.user == nil, next.password == nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum Importer {
    static func load(_ input: String) async throws -> ImportResult {
        guard input.utf8.count <= ProfileParser.limit else { throw ProfileIssue.tooLarge }
        guard let url = ProfileParser.subscriptionURL(input) else { return try ProfileParser.parse(input) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: SameSite(), delegateQueue: nil)
        defer {session.invalidateAndCancel()}
        var request = URLRequest(url: url)
        request.setValue("Veya/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        var data = Data()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw ProfileIssue.fetch
            }
            guard response.expectedContentLength <= Int64(ProfileParser.limit) else { throw ProfileIssue.tooLarge }
            data.reserveCapacity(16384)
            for try await b in bytes {
                if data.count == ProfileParser.limit {throw ProfileIssue.tooLarge}
                data.append(b)
            }
        } catch let error as ProfileIssue {throw error}
          catch {throw ProfileIssue.fetch}
        guard let raw = String(data: data, encoding: .utf8) else {throw ProfileIssue.invalid}
        var result = try ProfileParser.parse(raw)
        result.subscription = url.absoluteString
        for i in result.nodes.indices {result.nodes[i].fromSubscription = true}
        return result
    }
}

enum Vault {
    static func file() throws -> URL {
        var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder.appendingPathComponent("Profiles.v1")
    }
    static func read() async throws -> ProfileList {
        let url = try file()
        if !FileManager.default.fileExists(atPath: url.path) {return ProfileList()}
        return try JSONDecoder().decode(ProfileList.self, from: Data(contentsOf: url))
    }
    static func write(_ profiles: ProfileList) async throws {
        let url = try file()
        if profiles.nodes.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {try FileManager.default.removeItem(at: url)}
            return
        }
        try JSONEncoder().encode(profiles).write(to: url, options: [.atomic,.completeFileProtection])
    }
}
