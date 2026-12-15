import Foundation

/// A Skip paths pattern (D40), matched against a file path in the repo, in any case:
/// - `*` is any text in one folder or file name, `?` is one character;
/// - `**/` is any number of folders, none included, and a trailing `/**` is everything in a folder;
/// - a pattern with no `/` matches a file name in any folder, so `*.sql` finds `db/up/001.sql`;
/// - a trailing `/` is the whole folder, and a leading `/` or `./` is the repo root, as in `.gitignore`: `/schema.sql`
///   matches only the file in the root.
public struct PathGlob: Sendable {
    public let pattern: String
    private let regex: NSRegularExpression

    public init(_ pattern: String) {
        self.pattern = pattern
        // Here, not only in Settings: the settings can hold a pattern that the Settings window never cleaned.
        var p = pattern.trimmingCharacters(in: .whitespaces)
        let rooted = p.hasPrefix("./") || p.hasPrefix("/")
        while p.hasPrefix("./") || p.hasPrefix("/") { p.removeFirst(p.hasPrefix("./") ? 2 : 1) }
        if p.hasSuffix("/") { p += "**" }
        let full = rooted || p.contains("/") ? p : "**/" + p
        var out = "^"
        var i = full.startIndex
        while i < full.endIndex {
            let rest = full[i...]
            if rest.hasPrefix("**/") {
                out += "(?:.*/)?"; i = full.index(i, offsetBy: 3)
            } else if rest == "/**" {
                out += "(?:/.*)?"; i = full.endIndex
            } else if rest.hasPrefix("**") {
                out += ".*"; i = full.index(i, offsetBy: 2)
            } else {
                switch full[i] {
                case "*": out += "[^/]*"
                case "?": out += "[^/]"
                default: out += NSRegularExpression.escapedPattern(for: String(full[i]))
                }
                i = full.index(after: i)
            }
        }
        // The pattern is escaped except for the parts above, so it always compiles.
        regex = try! NSRegularExpression(pattern: out + "$", options: [.caseInsensitive])
    }

    public func matches(_ path: String) -> Bool {
        regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
    }
}
