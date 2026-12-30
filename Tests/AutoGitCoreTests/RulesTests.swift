import Foundation
import Testing
@testable import AutoGitCore

@Test func ciBlockRules() {
    #expect(CI.block(rollup: "SUCCESS", allowWithoutChecks: false) == nil)
    #expect(CI.block(rollup: "PENDING", allowWithoutChecks: true) == .ciRunning)
    #expect(CI.block(rollup: "ERROR", allowWithoutChecks: true) == .ciFailing)
    #expect(CI.block(rollup: nil, allowWithoutChecks: false) == .noChecks)
    #expect(CI.block(rollup: nil, allowWithoutChecks: true) == nil)
    #expect(CIState(rollup: "ERROR") == .failing && CIState(rollup: "EXPECTED") == .pending && CIState(rollup: nil) == .none)
}

// MARK: Approve

private func candidate(isDraft: Bool = false, base: String = "dev", rollup: String? = "SUCCESS", title: String = "",
                       body: String = "") -> ApproveCandidate {
    ApproveCandidate(number: 1, url: URL(string: "https://github.com/o/r/pull/1")!, repo: "o/r", author: "alice",
                     isDraft: isDraft, base: base, rollupState: rollup, title: title, body: body)
}

private var approveSettings: ApproveSettings {
    var s = ApproveSettings()
    s.excludeBases = ["master"]
    return s
}

@Test func onlyAListedRepositoryPasses() {
    var s = approveSettings
    for (repos, passes) in [([], true), (["O/R"], true), (["O/*"], true), (["x/y", "o/r"], true), (["o/r2"], false), (["ox/*"], false)] {
        s.repos = repos
        #expect(ApproveRules.decide(candidate(), settings: s) == (passes ? nil : "repository not in the list"), "\(repos)")
    }
}

@Test func greenPRIsApproved() {
    #expect(ApproveRules.decide(candidate(), settings: approveSettings) == nil)
}

@Test func skipKeywordsMatchTitleOrBodyInAnyCase() {
    var s = approveSettings
    s.skipKeywords = ["wip", "Do Not Approve"]
    #expect(ApproveRules.decide(candidate(title: "[WIP] Add export"), settings: s) == "title has \"wip\"")
    #expect(ApproveRules.decide(candidate(body: "Hold on.\nDO NOT APPROVE yet"), settings: s)
            == "body has \"Do Not Approve\"")
    #expect(ApproveRules.decide(candidate(title: "Add export", body: "Ready for review"), settings: s) == nil)
    // Without keywords, the same text approves.
    #expect(ApproveRules.decide(candidate(title: "[WIP] Add export"), settings: approveSettings) == nil)
}

@Test func everyApproveSkipReason() {
    #expect(ApproveRules.decide(candidate(isDraft: true), settings: approveSettings) == "draft")
    #expect(ApproveRules.decide(candidate(base: "master"), settings: approveSettings) == "base master excluded")
    #expect(ApproveRules.decide(candidate(rollup: "PENDING"), settings: approveSettings) == "CI running")
    #expect(ApproveRules.decide(candidate(rollup: "ERROR"), settings: approveSettings) == "CI failing")
    #expect(ApproveRules.decide(candidate(rollup: nil), settings: approveSettings) == "no checks")
}

@Test func approveSettingsRelaxRules() {
    var s = approveSettings
    s.skipDrafts = false
    s.approveWithoutChecks = true
    #expect(ApproveRules.decide(candidate(isDraft: true, rollup: nil), settings: s) == nil)
    s.requireCIGreen = false
    #expect(ApproveRules.decide(candidate(rollup: "FAILURE"), settings: s) == nil)
}

// MARK: Merge

func mergeablePR() -> PullRequest {
    PullRequest(repo: "o/r", number: 7, title: "fix", url: URL(string: "https://github.com/o/r/pull/7")!, base: "dev",
                isDraft: false, updatedAt: Date(timeIntervalSince1970: 0), reviewDecision: "APPROVED", approvals: 1,
                rollupState: "SUCCESS", linearKeys: [], headOid: "abc123", mergeStateStatus: "CLEAN",
                unresolvedThreads: 0, labels: ["automerge"], defaultMergeMethod: "SQUASH")
}

@Test func mergeablePRMergesWithRepoDefault() {
    let pr = mergeablePR()
    #expect(MergeRules.blocks(pr, settings: MergeSettings()).first == nil)
    #expect(MergeRules.ghArguments(pr, settings: MergeSettings())
        == ["pr", "merge", "7", "-R", "o/r", "--squash", "--match-head-commit", "abc123"])
}

@Test func eachMergeConditionAloneBlocks() {
    let s = MergeSettings()
    var pr = mergeablePR(); pr.isDraft = true
    #expect(MergeRules.blocks(pr, settings: s).first == .draft)
    pr = mergeablePR(); pr.base = "staging"
    #expect(MergeRules.blocks(pr, settings: s).first == .base("staging"))
    pr = mergeablePR(); pr.base = "main"
    #expect(MergeRules.blocks(pr, settings: s).first == .base("main"))
    pr = mergeablePR(); pr.rollupState = "FAILURE"
    #expect(MergeRules.blocks(pr, settings: s).first == .ciFailing)
    pr = mergeablePR(); pr.rollupState = "ERROR"
    #expect(MergeRules.blocks(pr, settings: s).first == .ciFailing)
    pr = mergeablePR(); pr.rollupState = "PENDING"
    #expect(MergeRules.blocks(pr, settings: s).first == .ciRunning)
    pr = mergeablePR(); pr.rollupState = "EXPECTED"
    #expect(MergeRules.blocks(pr, settings: s).first == .ciRunning)
    pr = mergeablePR(); pr.rollupState = nil
    #expect(MergeRules.blocks(pr, settings: s).first == .noChecks)
    #expect([MergeBlock.ciFailing, .ciRunning, .noChecks].map(\.text) == ["CI failing", "CI running", "no checks"])
    pr = mergeablePR(); pr.reviewDecision = "REVIEW_REQUIRED"
    #expect(MergeRules.blocks(pr, settings: s).first == .notApproved("REVIEW_REQUIRED"))
    pr = mergeablePR(); pr.reviewDecision = nil
    #expect(MergeRules.blocks(pr, settings: s).first == .notApproved(nil))
    pr = mergeablePR(); pr.mergeStateStatus = "BEHIND"
    #expect(MergeRules.blocks(pr, settings: s).first == .mergeState("BEHIND"))
    pr = mergeablePR(); pr.mergeStateStatus = "BLOCKED"
    #expect(MergeRules.blocks(pr, settings: s).first == .mergeState("BLOCKED"))
    pr = mergeablePR(); pr.unresolvedThreads = 2
    #expect(MergeRules.blocks(pr, settings: s).first == .unresolvedThreads(2))
    var labelled = s; labelled.requireLabel = "ready"
    #expect(MergeRules.blocks(mergeablePR(), settings: labelled).first == .missingLabel("ready"))
    pr = mergeablePR(); pr.defaultMergeMethod = "FAST_FORWARD"
    #expect(MergeRules.blocks(pr, settings: s).first == .unknownMethod("FAST_FORWARD"))
}

@Test func baseLabelBlocksOnlyItsBase() {
    var s = MergeSettings()
    s.branches = [MergeBranch(base: "dev"), MergeBranch(base: "staging", label: "merge-now")]
    var staging = mergeablePR(); staging.base = "staging"
    let missing = MergeBlock.missingBaseLabel(label: "merge-now", base: "staging")
    #expect(MergeRules.blocks(staging, settings: s) == [missing])
    #expect(missing.text == "label merge-now missing for staging")
    #expect(RowMark.Tone(reason: missing.text) == .needsUser)
    staging.labels.append("merge-now")
    #expect(MergeRules.blocks(staging, settings: s).isEmpty)
    var dev = mergeablePR(); dev.labels = []
    #expect(MergeRules.blocks(dev, settings: s).isEmpty)
}

@Test func globalAndBaseLabelsAreBothRequired() {
    var s = MergeSettings()
    s.branches = [MergeBranch(base: "staging", label: "merge-now")]
    s.requireLabel = "automerge"
    var pr = mergeablePR(); pr.base = "staging"; pr.labels = []
    #expect(MergeRules.blocks(pr, settings: s) == [.missingLabel("automerge"), .missingBaseLabel(label: "merge-now", base: "staging")])
    pr.labels = ["merge-now"]
    #expect(MergeRules.blocks(pr, settings: s) == [.missingLabel("automerge")])
    s.setLabel("automerge", for: "staging")
    pr.labels = []
    #expect(MergeRules.blocks(pr, settings: s) == [.missingLabel("automerge")])
}

@Test func aLabelOfTheOldShapeAllowsNoNewMerge() throws {
    func settings(_ merge: String) throws -> MergeSettings { try ConfigDocument(data: Data(#"{"merge": \#(merge)}"#.utf8)).fields.merge }
    var staging = mergeablePR(); staging.base = "staging"
    let orphan = try settings(#"{"bases": ["dev"], "require_label_by_base": {"staging": "merge-now"}}"#)
    #expect(MergeRules.blocks(staging, settings: orphan) == [.base("staging")])
    let otherCase = try settings(#"{"bases": ["dev", "staging"], "require_label_by_base": {"Staging": "merge-now"}}"#)
    #expect(MergeRules.blocks(staging, settings: otherCase) == [.missingBaseLabel(label: "merge-now", base: "staging")])
    staging.labels = ["merge-now"]
    #expect(MergeRules.blocks(staging, settings: otherCase).isEmpty)
}

@Test func handWrittenBranchesNeverMergeWithALooserRule() throws {
    func settings(_ merge: String) throws -> MergeSettings { try ConfigDocument(data: Data(#"{"merge": \#(merge)}"#.utf8)).fields.merge }
    var staging = mergeablePR(); staging.base = "staging"
    for merge in [#"{"branches": [{"base": "staging"}, {"base": "staging", "label": "merge-now"}]}"#,
                  #"{"branches": [{"base": "staging"}], "require_label_by_base": {"staging": "merge-now"}}"#,
                  #"{"branches": [{"base": "staging"}, {"base": "Staging"}], "require_label_by_base": {"STAGING": "merge-now"}}"#] {
        #expect(try MergeRules.blocks(staging, settings: settings(merge)) == [.missingBaseLabel(label: "merge-now", base: "staging")])
    }
    let twoLabels = try settings(#"{"branches": [{"base": "staging", "label": "a"}, {"base": "staging", "label": "b"}]}"#)
    staging.labels = ["a", "b"]
    #expect(MergeRules.blocks(staging, settings: twoLabels) == [.base("staging")])
}

@Test func mergeSettingsRelaxOnlyWhatTheyName() {
    var s = MergeSettings()
    s.allowWithoutChecks = true
    var pr = mergeablePR(); pr.rollupState = nil
    #expect(MergeRules.blocks(pr, settings: s).first == nil)
    pr.rollupState = "FAILURE"
    #expect(MergeRules.blocks(pr, settings: s).first == .ciFailing)
    s.bases.append("staging")
    pr = mergeablePR(); pr.base = "staging"
    #expect(MergeRules.blocks(pr, settings: s).first == nil)
}

@Test func methodChoice() {
    var s = MergeSettings()
    #expect(MergeRules.methodFlag(mergeablePR(), settings: s) == "--squash")
    s.method = ["o/r": "rebase"]
    #expect(MergeRules.methodFlag(mergeablePR(), settings: s) == "--rebase")
    s.method = ["other/repo": "merge"]
    #expect(MergeRules.methodFlag(mergeablePR(), settings: s) == "--squash")
    var pr = mergeablePR(); pr.defaultMergeMethod = "MERGE"
    #expect(MergeRules.methodFlag(pr, settings: MergeSettings()) == "--merge")
    s = MergeSettings(); s.deleteBranch = true
    #expect(MergeRules.ghArguments(mergeablePR(), settings: s)?.last == "--delete-branch")
    #expect(!(MergeRules.ghArguments(mergeablePR(), settings: s) ?? []).contains("--admin"))
}

@Test func updateBranchMergesTheBaseAndNeverRebases() {
    #expect(MergeRules.updateBranchArguments(mergeablePR()) == ["pr", "update-branch", "7", "-R", "o/r"])
}

@Test func theBlockThatTheUserMustActOnComesFirst() {
    let s = MergeSettings()
    // Conflicts (red) before a missing review (waiting on others).
    var pr = mergeablePR(); pr.reviewDecision = "REVIEW_REQUIRED"; pr.mergeStateStatus = "DIRTY"
    #expect(MergeRules.blocks(pr, settings: s).first == .mergeState("DIRTY"))
    // Behind base (the user's move) before CI that still runs.
    pr = mergeablePR(); pr.rollupState = "PENDING"; pr.mergeStateStatus = "BEHIND"
    #expect(MergeRules.blocks(pr, settings: s).first == .mergeState("BEHIND"))
    // Same urgency: the order of the rule list decides, so CI failing stays before conflicts.
    pr = mergeablePR(); pr.rollupState = "FAILURE"; pr.mergeStateStatus = "DIRTY"
    #expect(MergeRules.blocks(pr, settings: s).first == .ciFailing)
    // BLOCKED says nothing that "needs approval" does not; alone it stays.
    pr = mergeablePR(); pr.reviewDecision = "REVIEW_REQUIRED"; pr.mergeStateStatus = "BLOCKED"
    #expect(MergeRules.blocks(pr, settings: s) == [.notApproved("REVIEW_REQUIRED")])
    pr = mergeablePR(); pr.mergeStateStatus = "BLOCKED"
    #expect(MergeRules.blocks(pr, settings: s) == [.mergeState("BLOCKED")])
    // A draft is always a draft: its row is in Drafts and shows no reason.
    pr = mergeablePR(); pr.isDraft = true; pr.mergeStateStatus = "DIRTY"
    #expect(MergeRules.blocks(pr, settings: s).first == .draft)
}

/// Passes, notices and the record read the first reason, so a new colour must not move one.
@Test func theReasonsKeepTheirOrder() {
    var s = MergeSettings()
    s.branches = [MergeBranch(base: "dev"), MergeBranch(base: "staging", label: "go")]
    (s.stagingPaused, s.requireLabel) = (true, "ready")
    let order: [[String]] = [
        ["CI failing", "merge conflicts", "a check is not green"],
        ["changes requested", "behind base", "2 unresolved review threads", "label ready missing", "label go missing for staging", "unknown merge method X"],
        ["CI running", "merge state not known yet"],
        ["staging automatic merges paused", "no Auto Merge into main", "no checks", "needs approval", "blocked by branch protection", "merge state HAS_HOOKS"],
    ]
    var seen: Set<String> = []
    for base in ["dev", "staging", "main"] {
        for rollup in ["SUCCESS", "PENDING", "FAILURE", nil] {
            for review in ["APPROVED", "CHANGES_REQUESTED", "REVIEW_REQUIRED"] {
                for state in ["CLEAN", "BLOCKED", "UNKNOWN", "DIRTY", "UNSTABLE", "BEHIND", "HAS_HOOKS"] {
                    for (threads, labels, method) in [(0, ["ready", "go"], "SQUASH"), (2, [], "X")] {
                        var pr = mergeablePR()
                        (pr.base, pr.rollupState, pr.reviewDecision, pr.mergeStateStatus) = (base, rollup, review, state)
                        (pr.unresolvedThreads, pr.labels, pr.defaultMergeMethod) = (threads, labels, method)
                        let reasons = MergeRules.blocks(pr, settings: s).map(\.text)
                        #expect(reasons == order.flatMap(\.self).filter(reasons.contains))
                        seen.formUnion(reasons)
                    }
                }
            }
        }
    }
    #expect(seen == Set(order.flatMap(\.self)))
}

// MARK: Skip paths

@Test func pathGlobMatchesFoldersNamesAndAnyCase() {
    let migrations = PathGlob("**/Migrations/**")
    #expect(migrations.matches("Migrations/001.sql") && migrations.matches("src/Db/migrations/001_init.cs"))
    #expect(!migrations.matches("src/MigrationsHelper.cs"))
    let sql = PathGlob("*.sql")
    #expect(sql.matches("schema.sql") && sql.matches("db/up/001.SQL") && !sql.matches("db/sql.md"))
    let pulumi = PathGlob("infra/Pulumi.*.yaml")
    #expect(pulumi.matches("infra/Pulumi.prod.yaml") && !pulumi.matches("infra/stacks/Pulumi.prod.yaml"))
    #expect(PathGlob("gateway/config.json").matches("gateway/config.json") && !PathGlob("gateway/config.json").matches("x/gateway/config.json"))
    #expect(PathGlob("a?c.txt").matches("abc.txt") && !PathGlob("a?c.txt").matches("a/c.txt"))
    // As in .gitignore: a trailing / is the folder, a leading / or ./ is the root.
    #expect(PathGlob("db/Migrations/").matches("db/migrations/001.cs") && PathGlob("/db/**").matches("db/x.cs"))
    #expect(PathGlob(" ./db/** ").matches("db/x.cs") && PathGlob("Migrations/").matches("Migrations/a/b.cs"))
    // A leading / keeps a bare name in the root; without it the name matches in any folder.
    #expect(PathGlob("/schema.sql").matches("schema.sql") && !PathGlob("/schema.sql").matches("db/schema.sql"))
    #expect(PathGlob("./schema.sql").matches("schema.sql") && !PathGlob("./schema.sql").matches("db/schema.sql"))
    // Regex characters in a name are plain text.
    #expect(PathGlob("api(v2).json").matches("api(v2).json") && !PathGlob("api(v2).json").matches("apiv2.json"))
}

@Test func skipPathsFailClosed() {
    var s = approveSettings
    s.skipPaths = ["**/Migrations/**"]
    var pr = candidate()
    #expect(ApproveRules.decide(pr, settings: s) == "changed files not known")
    pr.files = ["src/App.cs", "db/Migrations/002_add_index.cs"]
    pr.changedFiles = 2
    #expect(ApproveRules.decide(pr, settings: s) == "changes db/Migrations/002_add_index.cs")
    pr.files = ["src/App.cs"]
    pr.changedFiles = 1
    #expect(ApproveRules.decide(pr, settings: s) == nil)
    pr.changedFiles = 150
    #expect(ApproveRules.decide(pr, settings: s) == "more than 1 changed files")
    // An exception for a file in the root does not let the same name in a folder through.
    s.skipPaths = ["*.sql", "!/schema.sql"]
    pr.files = ["db/schema.sql"]
    pr.changedFiles = 1
    #expect(ApproveRules.decide(pr, settings: s) == "changes db/schema.sql")
    pr.files = ["schema.sql"]
    #expect(ApproveRules.decide(pr, settings: s) == nil)
    // An exception takes test files out; a real migration in the same PR still skips it.
    s.skipPaths = ["**/Migrations/**", "!**/*.Tests/**"]
    pr.files = ["App.Tests/Migrations/MigrationTests.cs"]
    pr.changedFiles = 1
    #expect(ApproveRules.decide(pr, settings: s) == nil)
    pr.files = ["App.Tests/Migrations/MigrationTests.cs", "App/Migrations/003.cs"]
    pr.changedFiles = 2
    #expect(ApproveRules.decide(pr, settings: s) == "changes App/Migrations/003.cs")
    // Without patterns, unknown files do not matter.
    #expect(ApproveRules.decide(candidate(), settings: approveSettings) == nil)
}

@Test func pathRisksListEachHitUpToTwenty() {
    func risks(_ files: [String]?, count: Int? = nil, patterns: [String] = ["db/**"]) -> [String] {
        var pr = candidate()
        pr.files = files
        pr.changedFiles = count ?? files?.count
        return ApproveRules.pathRisks(pr, patterns: patterns)
    }
    func hits(_ n: Int) -> [String] { (0..<n).map { "db/\($0).sql" } }
    #expect(risks(["src/App.cs"]) == [])
    #expect(risks(["src/App.cs", "db/0.sql"]) == ["changes db/0.sql"])
    #expect(risks(hits(20)) == (0..<20).map { "changes db/\($0).sql" })
    #expect(risks(hits(21)) == (0..<20).map { "changes db/\($0).sql" } + ["and 1 more risk paths"])
    let clean = (0..<100).map { "src/\($0).cs" }
    #expect(risks(clean, count: 100) == [])
    #expect(risks(clean, count: 101) == ["more than 100 changed files"])
    #expect(risks(["db/0.sql"] + clean.dropLast(), count: 101) == ["changes db/0.sql", "more than 100 changed files"])
    #expect(risks(nil) == ["changed files not known"])
    #expect(risks(nil, patterns: []) == [])
}
