import Foundation

private let one = "trojan://demo@one.invalid:443#First"
private let two = "trojan://demo@two.invalid:443#Second"
private let three = "vless://11111111-1111-4111-8111-111111111111@three.invalid:8443#Third"
private let local = "trojan://demo@manual.invalid:443#Manual"

final class StubFeed: URLProtocol, @unchecked Sendable {
    override class func canInit(with request:URLRequest) -> Bool {true}
    override class func canonicalRequest(for request:URLRequest) -> URLRequest {request}
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        precondition(url.host == "feed.invalid")
        var status = 200
        var body = ""
        switch url.path {
        case "/update":
            body = Data([three,two.replacingOccurrences(of:"#Second",with:"#New"),one,two]
                .joined(separator:"\n").utf8).base64EncodedString()
        case "/unchanged":
            precondition(request.value(forHTTPHeaderField:"If-None-Match") == "\"v2\"")
            status = 304
        case "/bad304": status = 304
        case "/broken": body = "<html>unavailable</html>"
        case "/partial": status = 206;body = one
        case "/error": status = 403
        default: break
        }
        let http = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",
                                   headerFields:["ETag":"\"v2\"","Content-Type":"text/plain"])!
        client?.urlProtocol(self,didReceive:http,cacheStoragePolicy:.notAllowed)
        if !body.isEmpty {client?.urlProtocol(self,didLoad:Data(body.utf8))}
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
struct RefreshTests {
    static func main() async throws {
        let now = Date()
        // Decode an actual v1-shaped record, without any refresh metadata.
        let v1 = #"{"nodes":[],"subscription":"https://feed.invalid/update"}"#
        var state = try JSONDecoder().decode(ProfileList.self,from:Data(v1.utf8))
        precondition(state.lastChecked == nil)
        state.nodes = try ProfileParser.parse(one+"\n"+two).nodes
        for i in state.nodes.indices {state.nodes[i].fromSubscription = true}
        state.nodes += try ProfileParser.parse(local).nodes
        state.selected = state.nodes[1].id
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubFeed.self]
        let update = try await Importer.refresh(state,configuration:config)
        precondition(update.list.nodes.map(\.title) == ["Third","New","First","Manual"])
        precondition(update.list.selected == state.selected && update.list.current?.title == "New")
        precondition(update.list.lastChecked != nil && update.added == 1 && update.skipped == 1)
        precondition(update.list.nodes.last == state.nodes.last)
        var stable = update.list
        stable.subscription = "https://feed.invalid/unchanged"
        let checked = try await Importer.refresh(stable,configuration:config)
        precondition(!checked.changed && checked.list.nodes == stable.nodes)
        for path in ["empty","error","broken","partial","bad304"] {
            var broken = state
            broken.subscription = "https://feed.invalid/"+path
            do {
                _ = try await Importer.refresh(broken,configuration:config)
                fatalError("invalid feed accepted")
            } catch {precondition(broken.nodes == state.nodes)}
        }
        var replace = try ProfileParser.parse(three)
        replace.subscription = state.subscription
        let lost = try update.list.merging(replace,now:now)
        precondition(lost.lostSelection && lost.removed == 2 && lost.list.nodes.last?.title == "Manual")
        precondition(!ProfileList.due(hours:0,checked:nil,attempt:nil,now:now))
        precondition(ProfileList.due(hours:12,checked:now.addingTimeInterval(-43201),attempt:nil,now:now))
        precondition(!ProfileList.due(hours:12,checked:now.addingTimeInterval(-60),attempt:nil,now:now))
        precondition(!ProfileList.due(hours:12,checked:nil,attempt:now,now:now))
        let list = update.list.nodes
        let report = await LocationPicker.evaluate(list) { address in
            if address.host == "two.invalid" {return 12}
            if address.host == "manual.invalid" {return nil}
            return 65
        }
        precondition(report.best?.title == "New" && report.milliseconds.count == 3)
        let tied = await LocationPicker.evaluate(list) { _ in 31 }
        precondition(tied.best?.id == list.first?.id)
        let failed = await LocationPicker.evaluate(list) { _ in nil }
        precondition(failed.best == nil)
        let sameHost = try ProfileParser.parse(one+"\n"+"trojan://another@one.invalid:443#Fourth")
        let dedup = await LocationPicker.evaluate(sameHost.nodes) { _ in 17 }
        precondition(dedup.total == 1 && dedup.milliseconds.count == 2)
        let vm = Data(#"{"add":"sample.invalid","port":"443","net":"ws"}"#.utf8).base64EncodedString()
        let vmNode = try ProfileParser.parse("vmess://"+vm).nodes[0]
        precondition(LocationTarget.parse(vmNode)?.host == "sample.invalid")
        let out = #"{"outbounds":[{"protocol":"vless","settings":{"vnext":[{"address":"vless.invalid","port":1443}]}}]}"#
        let jsonNode = try ProfileParser.parse(out).nodes[0]
        precondition(LocationTarget.parse(jsonNode)?.port == 1443)
        let ss = try ProfileParser.parse("ss://dGVzdA@ss.invalid:443#One").nodes[0]
        precondition(LocationTarget.parse(ss)?.host == "ss.invalid")
        let large = (0..<500).map { "trojan://demo@loc\($0).invalid:443#S\($0)" }.joined(separator:"\n")
        let l = try ProfileParser.parse(large)
        let largeReport = await LocationPicker.evaluate(l.nodes) { _ in 10 }
        precondition(largeReport.total == 500 && largeReport.best?.title == "S0" && l.nodes.last?.title == "S499")
        print("PASS • v1 data, refresh/304/errors, deduplication, order, selection, all 4 endpoint formats, simulated 500-node ranking")
    }
}
