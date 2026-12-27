import Foundation

let link = "trojan://test@example.invalid:443?security=tls#%D0%A2%D0%B5%D1%81%D1%82"
let x = "vless://11111111-1111-4111-8111-111111111111@example.invalid:443?security=reality&type=tcp#Berlin"
let raw = [link,x,link,"ss://dGVzdA@example.invalid:443#Oslo","#comment","broken"].joined(separator: "\r\n")
let list = try ProfileParser.parse(Data(raw.utf8).base64EncodedString())
precondition(list.nodes.count == 3 && list.skipped == 2)
precondition(list.nodes[0].title == "Тест" && list.nodes[1].kind == "VLESS")
precondition(ProfileParser.subscriptionURL("incy://import/https%3A%2F%2Fexample.invalid%2Fs")?.host == "example.invalid")
precondition(ProfileParser.subscriptionURL("http://example.invalid/") == nil)
precondition(ProfileParser.subscriptionURL("https://a:b@example.invalid/") == nil)
precondition((try? ProfileParser.parse("not a profile")) == nil)
precondition((try? ProfileParser.parse("vless://broken")) == nil)
let json = #"{"inbounds":[],"outbounds":[{"protocol":"freedom"},{"protocol":"trojan","settings":{"servers":[]},"tag":"A"}],"routing":{},"observatory":{}}"#
let result = try ProfileParser.parse(json)
precondition(result.containsJSON && result.nodes.count == 1 && result.skipped == 1)
precondition(!result.nodes[0].value.contains("observatory"))
let archived = try JSONEncoder().encode(ProfileList(nodes:list.nodes,selected:list.nodes[1].id))
let restored = try JSONDecoder().decode(ProfileList.self,from:archived)
precondition(restored.current?.title == "Berlin")
let many = (0..<501).map { "trojan://pass\($0)@example.invalid:443#\($0)" }.joined(separator:"\n")
precondition((try? ProfileParser.parse(many)) == nil)
print("PASS • links, Base64, selection, subscription URLs, malformed input, limits and isolated JSON")
