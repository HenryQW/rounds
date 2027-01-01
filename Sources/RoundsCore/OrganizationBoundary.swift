import Darwin
import Foundation

/// One user-defined rule. Directory rules include the directory and its descendants.
public struct OrganizationBoundaryRule: Equatable, Sendable {
    public enum Match: Equatable, Sendable {
        case directory(String)
        case gitRemote(String)
    }

    public let organizationID: String
    public let match: Match

    public init(organizationID: String, match: Match) {
        self.organizationID = organizationID
        self.match = match
    }
}

/// Whether the caller observed all remotes, confirmed there are none, or could not determine them.
public enum OrganizationBoundaryRemote: Equatable, Sendable {
    case observed([String])
    case absent
    case unknown
}

/// Classification alone does not permit remote transmission; the organization's policy must also permit it.
public enum OrganizationBoundaryResult: Equatable, Sendable {
    public enum LocalOnlyReason: Equatable, Sendable {
        case unmatched, conflicting, invalidRule, unknownInput
    }

    case classified(organizationID: String)
    case localOnly(LocalOnlyReason)
}

/// Resolve all rules without reading Git configuration or contacting a remote.
/// Directory paths must be absolute existing directories. A linked Git worktree also matches the directory rules of
/// its repository's main checkout, and a rule on its own directory counts only when the repository or a remote matches
/// too. A worktree with relative links, and a submodule or an unusable `.git` entry in a worktree, need both directory
/// rules, or a remote rule.
/// A worktree whose repository cannot be proved is always local.
/// Remote strings must be canonical URLs or scp-style Git remotes and match byte for byte. The caller must supply all
/// remotes from a trusted checkout. A remote string alone does not prove ownership. A nil directory or unknown remote blocks classification when a rule needs it.
/// The result is a snapshot; resolve again at the point of use if paths or remotes can change.
public func resolveOrganizationBoundary(rules: [OrganizationBoundaryRule], sessionDirectory: String?,
                                        gitRemote: OrganizationBoundaryRemote) -> OrganizationBoundaryResult {
    var directories: [(id: String, path: [UInt8])] = []
    var remotes: [(id: String, remote: [UInt8])] = []
    for rule in rules {
        guard !rule.organizationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !rule.organizationID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return .localOnly(.invalidRule)
        }
        switch rule.match {
        case .directory(let path):
            guard let path = canonicalDirectory(path) else { return .localOnly(.invalidRule) }
            directories.append((rule.organizationID, path))
        case .gitRemote(let remote):
            guard validGitRemote(remote) else { return .localOnly(.invalidRule) }
            remotes.append((rule.organizationID, Array(remote.utf8)))
        }
    }

    let directory: [UInt8]?
    if let sessionDirectory {
        guard let path = canonicalDirectory(sessionDirectory) else { return .localOnly(.unknownInput) }
        directory = path
    } else {
        guard directories.isEmpty else { return .localOnly(.unknownInput) }
        directory = nil
    }

    let observedRemotes: [[UInt8]]
    switch gitRemote {
    case .observed(let values):
        guard !values.isEmpty, values.allSatisfy(validGitRemote) else { return .localOnly(.unknownInput) }
        observedRemotes = values.map { Array($0.utf8) }
    case .absent:
        observedRemotes = []
    case .unknown:
        guard remotes.isEmpty else { return .localOnly(.unknownInput) }
        observedRemotes = []
    }

    let checkout = rules.isEmpty ? .ordinary : directory.map(gitCheckout) ?? .ordinary
    func matches(_ path: [UInt8]) -> [String] { directories.filter { containsDirectory($0.path, path) }.map(\.id) }
    let byFolder = directory.map(matches) ?? []
    let byRemote = remotes.filter { observedRemotes.contains($0.remote) }.map(\.id)
    var byRepository: [String] = []
    if case .worktree(let repository, _) = checkout { byRepository = matches(repository) }

    // Compare bytes: Swift strings that differ only in Unicode form are equal.
    let ids = Set((byFolder + byRemote + byRepository).map { Array($0.utf8) })
    if ids.count > 1 { return .localOnly(.conflicting) }
    guard let id = ids.first else { return .localOnly(.unmatched) }
    switch checkout {
    case .ordinary: break
    case .worktree(_, let inherits):
        guard !byRemote.isEmpty || !byRepository.isEmpty && (inherits || !byFolder.isEmpty) else { return .localOnly(.unmatched) }
    case .unproven: return .localOnly(.unknownInput)
    }
    return .classified(organizationID: String(decoding: id, as: UTF8.self))
}

func canonicalDirectory(_ path: String) -> [UInt8]? {
    guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
    // Resolve symlinks before processing subsequent `..`. Check both paths because realpath can accept `file/..`.
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    var originalInfo = stat(), resolvedInfo = stat()
    guard stat(path, &originalInfo) == 0, stat(resolved, &resolvedInfo) == 0,
          originalInfo.st_mode & S_IFMT == S_IFDIR, resolvedInfo.st_mode & S_IFMT == S_IFDIR,
          originalInfo.st_dev == resolvedInfo.st_dev, originalInfo.st_ino == resolvedInfo.st_ino,
          let value = String(validatingCString: resolved) else { return nil }
    return Array(value.utf8)
}

enum GitCheckout: Equatable {
    /// No Git, a main checkout, or a submodule of one: it needs no proof.
    case ordinary
    /// A linked worktree, or a folder in one that is no repository of its own, such as a submodule. `inherits` is true
    /// when a rule on the repository alone is enough.
    case worktree(repository: [UInt8], inherits: Bool)
    /// A linked worktree whose repository cannot be proved, or Git files that cannot be read.
    case unproven
}

/// What the Git files at or above `directory` say. The `.git` file of a linked worktree points to
/// `<repo>/.git/worktrees/<name>`, and the `gitdir` file in that folder must point back to the same `.git` file.
func gitCheckout(_ directory: [UInt8]) -> GitCheckout {
    var dir = URL(fileURLWithPath: String(decoding: directory, as: UTF8.self))
    var inherits = true
    while dir.path != "/" {
        let git = dir.appending(path: ".git")
        var info = stat()
        if stat(git.path, &info) != 0 {
            // A privacy denial of macOS is not the same as no file.
            guard errno == ENOENT else { return .unproven }
            dir.deleteLastPathComponent()
            continue
        }
        if info.st_mode & S_IFMT == S_IFDIR {
            if exists("commondir", in: git) { return .unproven }
            if isRepository(git) { return .ordinary }
        } else {
            guard let text = try? String(contentsOf: git, encoding: .utf8) else { return .unproven }
            if text.hasPrefix("gitdir:") {
                let target = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                let gitdir = (target.hasPrefix("/") ? URL(fileURLWithPath: target) : dir.appending(path: target)).standardizedFileURL
                let parent = gitdir.deletingLastPathComponent(), common = parent.deletingLastPathComponent()
                let isNamedWorktree = parent.lastPathComponent == "worktrees"
                if isNamedWorktree, common.lastPathComponent == ".git",
                   let back = (try? String(contentsOf: gitdir.appending(path: "gitdir"), encoding: .utf8))?
                       .trimmingCharacters(in: .whitespacesAndNewlines),
                   let linked = resolvedPath(back.hasPrefix("/") ? back : gitdir.path + "/" + back),
                   linked == resolvedPath(git.path),
                   let repository = canonicalDirectory(common.deletingLastPathComponent().path) {
                    // A rule on the repository alone never covered relative links, so it must not start to send them.
                    return .worktree(repository: repository, inherits: inherits && back.hasPrefix("/"))
                }
                // The name alone is not enough: a submodule at `worktrees/foo` has the Git folder `.git/modules/worktrees/foo`.
                if exists("commondir", in: gitdir) || isNamedWorktree && !exists("objects", in: gitdir) { return .unproven }
                // Bytes: a name can start with a mark that joins the slash before it.
                if isRepository(gitdir), !gitdir.path.utf8.contains("/modules/".utf8) { return .ordinary }
            }
        }
        // A submodule, or an entry that is no repository: the checkout above decides. A rule on the repository alone
        // never covered this folder, so it must not start to send it.
        inherits = false
        dir.deleteLastPathComponent()
    }
    return .ordinary
}

private func exists(_ name: String, in folder: URL) -> Bool {
    FileManager.default.fileExists(atPath: folder.appending(path: name).path)
}

/// The check that Git makes: it goes on to the folder above when a `.git` folder fails it.
private func isRepository(_ git: URL) -> Bool {
    guard let head = try? String(contentsOf: git.appending(path: "HEAD"), encoding: .utf8),
          head.hasPrefix("ref: refs/") || head.prefix(while: \.isHexDigit).count >= 40 else { return false }
    return ["objects", "refs"].allSatisfy { FileManager.default.isExecutableFile(atPath: git.appending(path: $0).path) }
}

private func resolvedPath(_ path: String) -> String? {
    guard path.hasPrefix("/"), let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(validatingCString: resolved)
}

private func containsDirectory(_ parent: [UInt8], _ path: [UInt8]) -> Bool {
    parent == path || (parent == [47] ? path.first == 47 : path.starts(with: parent + [47]))
}

private func validGitRemote(_ value: String) -> Bool {
    guard !value.isEmpty, !value.unicodeScalars.contains(where: {
        CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
    }) else { return false }
    if value.contains("://") {
        guard let components = URLComponents(string: value), let roundTrip = components.string,
              value.utf8.elementsEqual(roundTrip.utf8), let scheme = components.scheme,
              let host = components.host, !components.percentEncodedPath.isEmpty,
              components.percentEncodedPath.hasPrefix("/") else { return false }
        return !host.isEmpty || scheme.lowercased() == "file"
    }
    // Git's scp syntax has an optional user, a host and a nonempty path. Brackets permit an IPv6 host.
    return value.range(of: #"^([^@/:\s]+@)?(\[[0-9A-Fa-f:.]+\]|[^@/:\[\]\s]+):[^\s]+$"#,
                       options: .regularExpression) != nil
}
