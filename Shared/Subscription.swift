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
        guard let url = ProfileParser.subscriptionURL(input) else {return try ProfileParser.parse(input)}
        guard let result = try await request(url, previous: nil) else {throw ProfileIssue.fetch}
        return result
    }

    static func refresh(_ list: ProfileList, configuration: URLSessionConfiguration = .ephemeral) async throws -> RefreshResult {
        guard let source = list.subscription, let url = ProfileParser.subscriptionURL(source) else {
            throw ProfileIssue.invalid
        }
        let fetched = try await request(url, previous: list, configuration: configuration)
        if let result = fetched {
            return try list.merging(result, now: Date())
        }
        // 304 with a local validator. Keep every UUID and the current selection.
        var copy = list
        copy.lastChecked = Date()
        return RefreshResult(list: copy, added: 0, removed: 0, changed: false, lostSelection: false, skipped: 0)
    }

    private static func header(_ value: String?) -> String? {
        guard let v = value, !v.isEmpty, v.utf8.count <= 1024,
              v.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return v
    }

    private static func request(_ url: URL, previous: ProfileList?,
                                configuration config: URLSessionConfiguration = .ephemeral) async throws -> ImportResult? {
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: SameSite(), delegateQueue: nil)
        defer {session.invalidateAndCancel()}
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("Veya/1.1 (iOS)", forHTTPHeaderField:"User-Agent")
        let tag = header(previous?.etag)
        let modified = header(previous?.modified)
        if let tag {request.setValue(tag, forHTTPHeaderField:"If-None-Match")}
        if let modified {request.setValue(modified, forHTTPHeaderField:"If-Modified-Since")}
        var data = Data()
        let http: HTTPURLResponse
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let status = response as? HTTPURLResponse else {throw ProfileIssue.fetch}
            if status.statusCode == 304, tag != nil || modified != nil {return nil}
            guard status.statusCode == 200 else {throw ProfileIssue.fetch}
            http = status
            guard response.expectedContentLength <= Int64(ProfileParser.limit) else {throw ProfileIssue.tooLarge}
            data.reserveCapacity(16384)
            for try await b in bytes {
                if data.count == ProfileParser.limit {throw ProfileIssue.tooLarge}
                data.append(b)
            }
        } catch let error as ProfileIssue {throw error}
          catch {throw ProfileIssue.fetch}
        guard let raw = String(data:data, encoding:.utf8) else {throw ProfileIssue.invalid}
        var result: ImportResult
        do {result = try ProfileParser.parse(raw)}
        catch let err as ProfileIssue {throw err}
        catch {throw ProfileIssue.invalid}
        result.subscription = url.absoluteString
        result.etag = header(http.value(forHTTPHeaderField:"ETag"))
        result.modified = header(http.value(forHTTPHeaderField:"Last-Modified"))
        for i in result.nodes.indices {result.nodes[i].fromSubscription = true}
        return result
    }
}
