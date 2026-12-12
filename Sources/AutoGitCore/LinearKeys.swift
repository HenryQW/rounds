import Foundation

/// Finds Linear issue keys (for example ABC-3226) in a PR's title, head branch and body.
public enum LinearKeys {
    /// Empty: no workspace, so My PRs shows no keys until the user sets one.
    public static let defaultWorkspace = ""
    public static let maxPerPR = 3
    /// Prefixes that look like team keys but name standards, hashes or encodings.
    static let deny: Set<String> = ["UTF", "SHA", "ISO", "RFC", "AES", "RSA", "TLS", "SSL", "HTTP", "MD", "CVE", "PEP",
                                    "GPT", "BASE", "IPV", "ES", "ECMA", "ASCII", "WIN", "CP", "COVID", "H", "TOP"]
    static let key = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])[A-Z][A-Z0-9]{1,9}-[0-9]+(?![A-Za-z0-9])"#)
    static let url = try! NSRegularExpression(pattern: #"https?://[^\s)\]>"']+"#)

    /// Keys in order title, branch, body; no duplicates; at most `maxPerPR`.
    /// `teamKeys`, when not empty, keeps only keys of those teams.
    public static func extract(title: String, branch: String, body: String, teamKeys: [String] = []) -> [String] {
        let teams = Set(teamKeys.map { $0.uppercased() })
        var out: [String] = []
        // Branch names are lower case by convention (henry/abc-3226-x).
        for text in [title, branch.uppercased(), body] {
            for k in matches(in: withoutForeignURLs(text)) where !out.contains(k) {
                let team = String(k[..<k.firstIndex(of: "-")!])
                guard !deny.contains(team), teams.isEmpty || teams.contains(team) else { continue }
                out.append(k)
                if out.count == maxPerPR { return out }
            }
        }
        return out
    }

    /// The workspace of the issue links (SET-9): the workspace of the Linear key that is connected on the Tickets page
    /// of Rounds Settings, else the saved `linear_workspace`. One Linear set-up: a connected key needs no second answer.
    public static func workspace(connected: String?, saved: String) -> String {
        connected.flatMap { $0.isEmpty ? nil : $0 } ?? saved
    }

    public static func url(for key: String, workspace: String) -> URL? {
        guard !workspace.isEmpty else { return nil }
        return URL(string: "https://linear.app/\(workspace)/issue/\(key)")
    }

    private static func matches(in s: String) -> [String] {
        key.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    /// Blanks URLs that do not point to linear.app, so a key-like path segment elsewhere does not match.
    private static func withoutForeignURLs(_ s: String) -> String {
        var out = s
        for m in url.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: out) else { continue }
            let host = URL(string: String(out[r]))?.host()?.lowercased() ?? ""
            if host != "linear.app" && !host.hasSuffix(".linear.app") { out.replaceSubrange(r, with: " ") }
        }
        return out
    }
}
