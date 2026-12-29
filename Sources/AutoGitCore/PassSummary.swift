import Foundation

/// One pass of the store and the counts of its actions. A pass-level error counts as one error.
public struct PassSummary: Equatable, Sendable {
    /// What one action adds to the counts.
    public enum Kind: Sendable {
        case approved, wouldApprove, queued, wouldAsk, merged, wouldMerge, closed, skip, error
    }

    public let id: Int64
    public let started: Date
    /// Nil while the pass runs, or when the app quit during it.
    public let finished: Date?
    public let source: PassSource
    public let trigger: PassTrigger?
    public let dryRun: Bool
    /// The error that stopped the pass before any action.
    public let error: String?
    public internal(set) var counts: [Kind: Int]

    /// A pass of the rules that worked: it can prove that an earlier failure is over. A merge or close from My PRs cannot.
    var isGood: Bool { finished != nil && !dryRun && trigger != .manual && error == nil }

    /// The count that one action adds to.
    static func countKind(_ kind: ActionRecord.Kind, ok: Bool, dryRun: Bool) -> Kind {
        guard ok else { return .error }
        return switch kind {
        case .approve: dryRun ? .wouldApprove : .approved
        case .review: dryRun ? .wouldAsk : .queued
        case .merge: dryRun ? .wouldMerge : .merged
        case .close: .closed
        case .skip: .skip
        case .error: .error
        }
    }

    /// For example "2 approved, 5 skipped, 1 error". Kinds with no action are left out.
    public var countsText: String {
        countChips.map(\.text).joined(separator: ", ")
    }

    /// The counts for one line of the session window (ATT-3): what the pass did and its errors ("2 approved, 1 merged").
    /// The skips are left out, because Activity has them; a pass with only skips shows them ("31 skipped").
    public var shortCountsText: String {
        var done = self
        done.counts[.skip] = nil
        return done.counts.isEmpty ? countsText : done.countsText
    }

    /// The counts of `countsText` as chips, in the same order, each with the colour of its outcome (ACT-1): green done
    /// or would be done, purple merged, grey closed or skipped, red an error.
    public var countChips: [Chip] {
        countNames.map { Chip("\($0.count) \($0.name)", tone: $0.tone) }
    }

    var countNames: [(count: Int, name: String, tone: RowMark.Tone)] {
        let names: [(Kind, String, String, RowMark.Tone)] = [
            (.approved, "approved", "approved", .ready), (.wouldApprove, "would approve", "would approve", .ready),
            (.queued, "queued for review", "queued for review", .ready), (.wouldAsk, "would ask to review", "would ask to review", .ready),
            (.merged, "merged", "merged", .merged), (.wouldMerge, "would merge", "would merge", .ready),
            (.closed, "closed", "closed", .muted), (.skip, "skipped", "skipped", .muted), (.error, "error", "errors", .failed),
        ]
        return names.compactMap { kind, one, many, tone in
            counts[kind].map { ($0, $0 == 1 ? one : many, tone) }
        }
    }
}
