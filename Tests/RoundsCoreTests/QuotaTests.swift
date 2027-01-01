import Foundation
import Testing
@testable import RoundsCore

private let now = try! internetDate("2026-12-30T10:00:00Z")
private let later = #""resetsAt":"2026-12-30T12:00:00Z""#

private func reply(_ quotas: String, accounts: String = "") throws -> QuotaReply {
    try QuotaReply(quotas: Data(#"{"object":"list","data":[\#(quotas)]}"#.utf8), accounts: Data(#"{"object":"list","data":[\#(accounts)]}"#.utf8))
}

private func account(_ windows: String, more: String = "") throws -> QuotaAccount {
    try #require(try reply(#"{"provider":"claude","name":"Claude Code","kind":"subscription","user":"a@example.com","windows":[\#(windows)]\#(more)}"#).accounts.first)
}

private func state(_ windows: String, more: String = "") throws -> QuotaState { try account(windows, more: more).state(now) }

@Test func quotaReplyGivesOneSectionPerServiceInTheFixedOrder() throws {
    let r = try reply(#"""
        {"provider":"zeta","name":"Zeta Plan","kind":"plan","windows":[{"name":"Month","remaining":50}],"newField":{"a":1}},
        {"provider":"grok","name":"Grok","kind":"subscription","windows":[{"name":"Week","remaining":70}],"pin":"grok/1"},
        {"provider":"copilot","name":"Copilot","kind":"subscription","windows":[{"name":"Chat","remaining":100,"unlimited":true}]},
        {"provider":"codex","name":"ChatGPT","kind":"subscription","plan":"Plus","asOf":"2026-12-30T09:00:00Z","windows":[{"name":"5 hours","remaining":40,\#(later)}]},
        {"provider":"claude","name":"Claude Code","kind":"subscription","plan":"Max","alias":"Account 10","pin":"claude/10","windows":[{"name":"7 days","remaining":80},{"name":"5 hours","remaining":60}]},
        {"provider":"claude","name":"Claude Code","kind":"subscription","alias":"Account 2","pin":"claude/2","readAt":"2026-12-30T09:30:00Z","asOf":"2026-12-30T09:00:00Z",
         "windows":[{"name":"5 hours","remaining":61},{"name":"7 days · Fable","remaining":5},{"name":"Brand new","remaining":7}]},
        {"provider":"alpha","name":"Alpha Plan","kind":"plan","windows":[]}
        """#)
    let sections = r.sections()
    #expect(sections.map(\.title) == ["Claude", "Codex", "Copilot", "Grok", "Alpha Plan", "Zeta Plan"])
    #expect(sections[0].accounts.map(\.name) == ["Account 2", "Account 10"])
    #expect(sections[0].accounts.map(\.plan) == [nil, "Max"])
    #expect(sections[0].columns == ["7 days", "5 hours", "7 days Fable", "Brand new"])
    #expect(sections[0].accounts[0].readAt == (try internetDate("2026-12-30T09:30:00Z")))
    #expect(sections[1].accounts[0].readAt == (try internetDate("2026-12-30T09:00:00Z")))
    #expect(sections[1].accounts[0].limits[0].value(now) == .percent(40))
    #expect(sections[1].accounts[0].limits[0].resetsAt == (try internetDate("2026-12-30T12:00:00Z")))
    #expect(sections[2].accounts[0].limits[0].value(now) == .unlimited)
    #expect(sections[2].accounts[0].state(now) == .available)
}

@Test func accountsWithTheSameNameKeepOneOrder() throws {
    let (a, b) = (#"{"provider":"claude","alias":"Account A","pin":"claude/1","windows":[]}"#, #"{"provider":"claude","alias":"Account A","pin":"claude/2","windows":[]}"#)
    #expect(try reply("\(a),\(b)").sections()[0].accounts.map(\.id) == ["claude/1", "claude/2"])
    #expect(try reply("\(b),\(a)").sections()[0].accounts.map(\.id) == ["claude/1", "claude/2"])
    #expect(Set(try reply("\(a),\(a)").accounts.map(\.id)).count == 2)
}

@Test func anAccountHasNoPinWhenItsCardHasNone() throws {
    let r = try reply(#"{"provider":"claude","user":"a@example.com"},{"provider":"claude","pin":"claude/2"}"#, accounts: #"""
        {"provider":"claude","pin":"claude/1","kind":"account","user":"a@example.com","on":true},
        {"provider":"claude","pin":"claude/3","kind":"account","user":"c@example.com","on":true}
        """#)
    #expect(r.accounts.map(\.id) == ["claude/1", "claude/2", "claude/3"])
    #expect(r.accounts.map(\.pin) == [nil, "claude/2", "claude/3"])
}

@Test func aHiddenAccountKeepsItsPlaceAndGivesNoColumn() throws {
    func card(_ n: Int, _ limits: String...) -> String {
        #"{"provider":"claude","pin":"claude/\#(n)","alias":"Account \#(n)","windows":[\#(limits.map { #"{"name":"\#($0)","remaining":1}"# }.joined(separator: ","))]}"#
    }
    let r = try reply([card(1, "5 hours", "7 days"), card(2, "Month", "7 days", "5 hours", "Images"), card(3, "7 days", "Credits")].joined(separator: ","))
    let s = r.sections(hidden: ["claude/2", "codex/1"])[0]
    #expect(s.columns == ["5 hours", "7 days", "Credits"])
    #expect(s.accounts.map(\.id) == ["claude/1", "claude/2", "claude/3"])
    #expect(s.shown.map(\.id) == ["claude/1", "claude/3"] && s.hidden == ["claude/2"])
}

@Test func aLimitNotReadSinceItsResetHasNoValue() throws {
    let limit = #"{"name":"5 hours","remaining":100,"notReadSince":"2026-12-30T09:00:00Z",\#(later)}"#
    let a = try account(limit)
    #expect(a.limits[0].isUnread(now) && a.limits[0].value(now) == nil && a.limits[0].level(now) == nil)
    #expect(a.state(now) == .unread)
    #expect(try state(limit + #",{"name":"7 days","remaining":0}"#) == .empty)
}

@Test(arguments: [("\"soon\"", true), ("\"\"", true), ("5", true), ("null", false)])
func aNotReadSinceThatIsNotADateStillCounts(since: String, isUnread: Bool) throws {
    let limit = try account(#"{"name":"5 hours","remaining":100,"notReadSince":\#(since)}"#).limits[0]
    #expect(limit.value(now) == (isUnread ? nil : .percent(100)))
}

@Test func aLimitIsUnreadFromTheMomentOfItsReset() throws {
    let a = try account(#"{"name":"5 hours","remaining":0,"resetsAt":"2026-12-30T10:00:00Z"}"#)
    #expect(a.state(now) == .unread && a.limits[0].value(now) == nil)
    #expect(a.state(now - 1) == .empty && a.limits[0].value(now - 1) == .percent(0))
}

@Test(arguments: [
    #""name":"7 days · Fable""#, #""name":"Usage credits","aside":true"#, #""name":"Images","lane":"image""#,
    #""name":"Month","unlimited":true"#, #""name":"Extra usage","text":true,"display":"$0.00""#,
]) func aLimitThatDoesNotStopTheAccountDecidesNothing(fields: String) throws {
    #expect(try state(#"{"remaining":0,\#(fields)},{"name":"5 hours","remaining":60}"#) == .available)
    #expect(try state(#"{"remaining":0,\#(fields)}"#) == .available)
    #expect(try state(#"{"remaining":0,\#(fields)},{"name":"5 hours","remaining":0}"#) == .empty)
}

@Test func theWorstDecidingLimitGivesTheState() throws {
    #expect(try state(#"{"name":"5 hours","remaining":20}"#) == .available)
    #expect(try state(#"{"name":"5 hours","remaining":90},{"name":"7 days","remaining":19.9}"#) == .low)
    #expect(try state(#"{"name":"5 hours","remaining":10},{"name":"7 days","remaining":0}"#) == .empty)
    #expect(try state(#"{"name":"5 hours","remaining":0},{"name":"7 days","remaining":90}"#) == .empty)
    #expect(try state(#"{"name":"5 hours","remaining":10},{"name":"7 days","remaining":90}"#) == .low)
    #expect(try state(#"{"name":"5 hours","remaining":0,"credits":true}"#) == .low)
}

@Test func percentStaysInRange() throws {
    let limits = try account(#"{"name":"A","remaining":-3},{"name":"B","remaining":120}"#).limits
    #expect(limits.map { $0.value(now) } == [.percent(0), .percent(100)])
}

@Test func brokenItemsAreSkipped() throws {
    let r = try reply(#"""
        7, {"name":"No provider","windows":[]}, {"provider":5,"windows":[]},
        {"provider":"claude","windows":[{"remaining":1},{"name":3,"remaining":1},"x",{"name":"No value"},{"name":"5 hours","remaining":50}]}
        """#, accounts: #"null,{"kind":"account"},{"provider":"claude","kind":"account","label":"Account B","on":true}"#)
    #expect(r.accounts.map(\.name) == ["Claude", "Account B"])
    #expect(r.accounts[0].limits.map(\.name) == ["5 hours"])
}

@Test(arguments: ["[]", #"{"error":"x"}"#, #"{"data":{}}"#, "<html>"]) func aBodyThatIsNotAListThrows(body: String) {
    let good = Data(#"{"data":[]}"#.utf8)
    #expect(throws: (any Error).self) { try QuotaReply(quotas: Data(body.utf8), accounts: good) }
    #expect(throws: (any Error).self) { try QuotaReply(quotas: good, accounts: Data(body.utf8)) }
}

@Test func theNameIsTheAliasThenTheLabelThenTheEmail() throws {
    let listed = #"{"provider":"claude","pin":"claude/1","kind":"account","label":"Label A","user":"a@example.com","on":true}"#
    func name(_ fields: String, listed: String = "") throws -> String {
        try #require(try reply(#"{"provider":"claude","name":"Claude Code"\#(fields)}"#, accounts: listed).accounts.first).name
    }
    #expect(try name(#","alias":"Alias A","user":"a@example.com","pin":"claude/1""#, listed: listed) == "Alias A")
    #expect(try name(#","user":"a@example.com","pin":"claude/1""#, listed: listed) == "Label A")
    #expect(try name(#","user":"a@example.com""#, listed: listed) == "Label A")
    #expect(try name(#","alias":" ","user":"a@example.com","seat":"Seat A""#) == "a@example.com")
    #expect(try name(#","seat":"Seat A""#) == "Seat A")
    #expect(try name("") == "Claude")
}

@Test func accountsOfTheListGiveOffAndNoValue() throws {
    let empty = #""windows":[{"name":"5 hours","remaining":0}]"#
    let r = try reply(#"{"provider":"claude","user":"a@example.com","pin":"claude/1",\#(empty)},{"provider":"codex","user":"a@example.com",\#(empty)},{"provider":"grok",\#(empty)}"#, accounts: #"""
        {"provider":"codex","pin":"codex/1","kind":"account","label":"Account C","user":"a@example.com","on":true},
        {"provider":"claude","pin":"claude/1","kind":"account","label":"Account A","user":"a@example.com","on":false},
        {"provider":"claude","pin":"claude/2","kind":"account","label":"Account B","user":"b@example.com","plan":"Pro","on":true},
        {"provider":"deepseek","pin":"deepseek/k","kind":"key","label":"Key","on":true}
        """#)
    #expect(r.accounts.map(\.name) == ["Account A", "Account C", "Grok", "Account B"])
    #expect(r.accounts.map { $0.state(now) } == [.off, .empty, .empty, .noValue])
    #expect(r.accounts[3].plan == "Pro")
}

@Test func signInAndReadErrors() throws {
    let limit = #"{"name":"5 hours","remaining":50}"#
    #expect(try state(limit, more: #","signInEnds":"2026-12-30T10:00:00Z""#) == .signedOut)
    #expect(try state(limit, more: #","signInEnds":"2026-12-30T10:00:01Z""#) == .available)
    for words in ["Claude Code is Signed Out", "please sign in", "Sign-in expired", "run claude auth login", "Log in again"] {
        #expect(try state(limit, more: #","error":"\#(words)""#) == .signedOut)
        #expect(try state(limit, more: #","readError":"\#(words)""#) == .signedOut)
    }
    #expect(try state(limit, more: #","error":"timeout""#) == .failed)
    #expect(try state(limit, more: #","readError":"timeout""#) == .failed)
    #expect(try state(limit, more: #","readError":"still being read: this is the reading kept from before""#) == .available)
    let a = try account(limit, more: #","alias":"Account A","error":"timeout for a@example.com""#)
    #expect(!String(reflecting: a).contains("@example.com"))
}

@Test(arguments: [("$0.00", QuotaState.empty), ("-$3.20", .empty), ("$0.50", .available), ("¥1,234.50 left", .available), ("Unknown", .available)])
func aBalanceStopsTheAccountAtZero(balance: String, expected: QuotaState) throws {
    let a = try #require(try reply(#"{"provider":"deepseek","name":"DeepSeek","kind":"balance","windows":[],"balance":"\#(balance)"}"#).accounts.first)
    #expect(a.state(now) == expected)
    #expect(a.limits.map(\.name) == ["Balance"])
    guard case .text(balance, _) = a.limits[0].value(now) else { Issue.record("The words of magpie are lost."); return }
}

@Test(arguments: [
    ("$-2.76", "-$2.76", QuotaState.empty), ("-$2.76", "-$2.76", .empty), ("$12.40", "$12.40", .available), ("5-10 left", "5-10 left", .available),
    ("€-3", "-€3", .empty), ("HK$-3.50", "-HK$3.50", .empty), ("USD-2.76", "-USD2.76", .empty), ("GPT-5 left", "GPT-5 left", .empty),
    ("≈$-2.76", "≈-$2.76", .empty), ("≈$12.34", "≈$12.34", .available),
]) func theMinusComesBeforeTheCurrency(words: String, shown: String, state expected: QuotaState) throws {
    let balance = try #require(try reply(#"{"provider":"deepseek","kind":"balance","windows":[],"balance":"\#(words)"}"#).accounts.first)
    let limit = try account(#"{"name":"Wallet","remaining":100,"balance":-2.76,"balanceText":"\#(words)"}"#)
    for value in [balance, limit].map({ $0.limits[0].value(now) }) {
        guard case .text(shown, _) = value else { Issue.record("\(String(describing: value))"); continue }
    }
    #expect(balance.state(now) == expected && limit.state(now) == .empty)
}

@Test func extraCreditsOfASubscriptionDoNotEmptyIt() throws {
    #expect(try state(#"{"name":"5 hours","remaining":60}"#, more: #","balance":"0 credits""#) == .available)
}

@Test func aBalanceNumberIsShownInWords() throws {
    let a = try account(#"{"name":"Points","remaining":100,"balance":6291.456,"unit":"points"},{"name":"Wallet","remaining":100,"balance":0,"balanceText":"Nothing left"}"#)
    #expect(a.limits.map { $0.value(now) } == [.text("6,291.46 points", amount: 6291.456), .text("Nothing left", amount: 0)])
    #expect(a.limits.map { $0.level(now) } == [.available, .empty])
}

@Test(arguments: ["2026-12-30T10:00:00.123456789Z", "2026-12-30T18:00:00.123456789+08:00", "2026-12-30T04:30:00.123-05:30"])
func datesOfGoAreRead(stamp: String) throws {
    let date = try #require(try account(#"{"name":"5 hours","remaining":1,"resetsAt":"\#(stamp)"}"#).limits[0].resetsAt)
    #expect(abs(date.timeIntervalSince(now) - 0.123) < 0.001)
}

@Test(arguments: [
    (" magpie.example ", nil), ("https://magpie.example", "https://magpie.example"), ("HTTPS://magpie.example:8443/", "https://magpie.example:8443"),
    ("http://magpie.example", nil), ("localhost:3000", "http://localhost:3000"), ("127.0.0.1:3000", "http://127.0.0.1:3000"),
    ("10.1.2.3", "http://10.1.2.3"), ("172.16.0.1", "http://172.16.0.1"), ("172.31.0.1", "http://172.31.0.1"), ("172.15.0.1", nil), ("172.32.0.1", nil),
    ("192.168.1.1", "http://192.168.1.1"), ("192.169.1.1", nil), ("100.64.0.1:3000", "http://100.64.0.1:3000"), ("100.127.0.1", "http://100.127.0.1"),
    ("100.63.0.1", nil), ("100.128.0.1", nil), ("8.8.8.8", nil), ("https://8.8.8.8", "https://8.8.8.8"), ("10.0.0.1.magpie.example", nil), ("010.0.0.1", nil),
    ("ftp://localhost", nil), ("https://", nil), ("", nil), ("https://user@magpie.example", nil), ("https://user:pw@magpie.example", nil),
    ("https://magpie.example?a=1", nil), ("https://magpie.example#a", nil), ("https://magpie.example/v1", nil), ("localhost:99999", nil), ("https://magpie example", nil),
] as [(String, String?)])
func magpieAddressRules(text: String, url: String?) {
    #expect((try? MagpieAddress(text))?.url.absoluteString == url)
}

@Test func aPublicHostNeedsHTTPS() {
    #expect(throws: MagpieInputError(text: "Use https for this address. http works only for localhost, a private network address or a Tailscale address (100.64.0.0/10).")) {
        try MagpieAddress("magpie.example")
    }
}

@Test func magpieTellsWhichKeyCanOnlyRead() throws {
    let kind = try MagpieConnection(address: MagpieAddress("https://magpie.example"), key: "test-key").kind
    #expect(kind.httpMethod == "GET" && kind.url?.absoluteString == "https://magpie.example/v1/magpie/quotas/refresh")
    for (status, body, isReadOnly) in [
        (403, #"{"error":{"code":"gateway_key_read_only"}}"#, true), (404, "{}", false), (405, "", false),
        (403, #"{"error":{"code":"gateway_key_browser_only"}}"#, nil), (403, "", nil), (200, "{}", nil), (500, "", nil),
    ] as [(Int, String, Bool?)] {
        #expect(MagpieConnection.isReadOnly(status: status, body: Data(body.utf8)) == isReadOnly, "\(status) \(body)")
    }
}

@Test func magpieRequests() throws {
    let connection = try MagpieConnection(address: MagpieAddress("100.64.0.1:3000/"), key: " test-key\n")
    #expect(connection.quotas.url?.absoluteString == "http://100.64.0.1:3000/v1/magpie/quotas?kept=1&holds=0")
    #expect(connection.accounts.url?.absoluteString == "http://100.64.0.1:3000/v1/magpie/accounts")
    #expect(connection.plainQuotas.url?.absoluteString == "http://100.64.0.1:3000/v1/magpie/quotas")
    let refresh = connection.refresh()
    #expect(refresh.url?.absoluteString == "http://100.64.0.1:3000/v1/magpie/quotas/refresh")
    for (request, method, timeout) in [(connection.quotas, "GET", 15.0), (connection.accounts, "GET", 15), (connection.plainQuotas, "GET", 20), (refresh, "POST", 35)] {
        #expect(request.httpMethod == method && request.timeoutInterval == timeout)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    }
    for key in ["", " ", "test key", "test\r\nkey", "test\u{0}key", "test\u{7F}key"] {
        #expect(throws: MagpieInputError.self) { try MagpieConnection(address: connection.address, key: key) }
    }
}

@Test func eachReservedCharacterOfARefreshIsEncoded() throws {
    let connection = try MagpieConnection(address: MagpieAddress("https://magpie.example"), key: "test-key")
    func query(_ provider: String, _ user: String?) -> String? { connection.refresh(provider: provider, user: user).url?.query() }
    #expect(query("claude", "a+b&c d@example.com") == "provider=claude&user=a%2Bb%26c%20d%40example.com")
    #expect(query("a/b", " é=?#%-._~") == "provider=a%2Fb&user=%20%C3%A9%3D%3F%23%25-._~")
    #expect(query("claude", nil) == "provider=claude")
}

/// The click is at `now`, 10:00.
@Test(arguments: [
    (#""readAt":"2026-12-30T09:00:00Z""#, #""readAt":"2026-12-30T10:00:05Z""#, true, QuotaResult.updated),
    (#""readAt":"2026-12-30T09:59:30Z""#, #""readAt":"2026-12-30T09:59:30Z""#, true, .justUpdated),
    (#""readAt":"2026-12-30T09:59:00Z""#, #""readAt":"2026-12-30T09:59:00Z""#, true, .notUpdated),
    (#""readAt":"2026-12-30T09:00:00Z""#, #""readAt":"2026-12-30T10:00:05Z","error":"timeout""#, true, .notUpdated),
    (#""readAt":"2026-12-30T09:00:00Z""#, #""readAt":"2026-12-30T09:00:00Z""#, false, .notAsked),
    (#""readAt":"2026-12-30T09:00:00Z""#, #""readAt":"2026-12-30T09:00:00Z","readError":"timeout""#, false, .notUpdated),
    (#""readAt":"2026-12-30T09:00:00Z""#, #""readAt":"2026-12-30T10:00:05Z""#, false, .updated),
    // An `asOf` is not a read.
    (#""asOf":"2026-12-30T09:00:00Z""#, #""asOf":"2026-12-30T10:00:05Z""#, true, .notUpdated),
    (#""asOf":"2026-12-30T09:00:00Z""#, #""readAt":"2026-12-30T10:00:05Z""#, true, .updated),
    (#""asOf":"2026-12-30T09:00:00Z""#, #""readAt":"2026-12-30T08:00:00Z""#, true, .notUpdated),
]) func aRefreshIsKnownByTheTimeOfTheLastGoodRead(before: String, after: String, isOn: Bool, result: QuotaResult) throws {
    let listed = #"{"provider":"claude","pin":"claude/1","kind":"account","on":\#(isOn)}"#
    let old = try reply(#"{"provider":"claude","pin":"claude/1",\#(before)}"#, accounts: listed), new = try reply(#"{"provider":"claude","pin":"claude/1",\#(after)}"#, accounts: listed)
    #expect(new.results(of: old.accounts, since: old, clicked: now).map(\.result) == [result])
}

@Test func aRefreshMatchesAccountsByWhoTheyAreAndTakesTheWorst() throws {
    func card(_ user: String, _ time: String, pin: String? = nil) -> String {
        #"{"provider":"claude","user":"\#(user)","alias":"Alias","readAt":"2026-12-30T\#(time)Z"\#(pin.map { #","pin":"\#($0)""# } ?? "")}"#
    }
    func results(_ before: [String], _ after: [String]) throws -> [QuotaResult] {
        let old = try reply(before.joined(separator: ","))
        return try reply(after.joined(separator: ",")).results(of: old.accounts, since: old, clicked: now).map(\.result)
    }
    let (a, b) = (card("a", "09:00:00"), card("b", "09:10:00"))
    // The ids are "claude" and "claude#1" by position, so they change here.
    #expect(try results([a, b], [b, card("a", "10:00:05")]) == [.updated, .notUpdated])
    #expect(try results([a, a], [card("a", "10:00:05"), a]) == [.notUpdated, .notUpdated])
    #expect(try results([a, a], [card("a", "10:00:05")]) == [.notUpdated, .notUpdated])
    #expect(try results([a], [card("a", "10:00:05", pin: "claude/1")]) == [.notUpdated])
    #expect(try results([a], [b]) == [.notUpdated])
}

@Test func theUserIsOfTheCardItselfAndInNoPrint() throws {
    let listed = #"{"provider":"claude","pin":"claude/1","kind":"account","user":"a@example.com"},{"provider":"claude","pin":"claude/2","kind":"account","user":" b@example.com "}"#
    let r = try reply(#"{"provider":"claude","pin":"claude/1"},{"provider":"codex","user":" c@example.com","alias":"C"}"#, accounts: listed)
    #expect(r.accounts.map(\.user) == [nil, " c@example.com", " b@example.com "])
    var dumped = ""
    dump(r, to: &dumped)
    #expect(!dumped.contains("example.com") && !String(reflecting: r).contains("example.com"))
}

@Test func aRefreshNamesAnAccountOnlyWhenNoOtherHasItsUser() throws {
    let r = try reply(#"{"provider":"claude","user":"a"},{"provider":"claude","user":"A","pin":"claude/2"},{"provider":"claude","user":"b"},{"provider":"claude"},{"provider":"codex"},{"provider":"grok","user":"b"}"#)
    #expect(r.accounts.map(r.canName) == [false, false, true, false, true, true])
}

@Test func theRefreshKeySeesAnAccountByItsPinElseByItsUser() throws {
    let r = try reply(#"{"provider":"claude","user":"a@example.com","pin":"claude/1"},{"provider":"claude","user":"a@example.com","pin":"claude/2"},{"provider":"claude","user":"A@Example.com"},{"provider":"codex","user":"a@example.com"},{"provider":"claude"}"#)
    let scope = try QuotaScope(accounts: Data(#"{"data":[{"provider":"claude","pin":"claude/1","user":"a@example.com"}]}"#.utf8))
    #expect(r.accounts.map(scope.contains) == [true, false, true, false, false])
    #expect(throws: (any Error).self) { try QuotaScope(accounts: Data("{}".utf8)) }
}
