import Foundation
import Diagnosis

/// The retest list under a beta report: the judged analyses up to and including this one,
/// oldest first, each with its downswing offset. Numbers only, no "better" or "worse".
public enum RecentSwings {
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var date: Date
        public var offset: Double
        public var isCurrent: Bool

        public init(id: UUID, date: Date, offset: Double, isCurrent: Bool) {
            self.id = id; self.date = date; self.offset = offset; self.isCurrent = isCurrent
        }
    }

    /// This swing plus the five retake swings the drill asks for.
    public static let limit = 6

    /// Empty when there is nothing to compare with (fewer than two judged swings).
    public static func rows(_ records: [BetaRecord], current: BetaRecord) -> [Row] {
        let rows = records
            .filter { $0.verdict != .cannotJudge && $0.offset != nil && $0.createdAt <= current.createdAt }
            .sorted { $0.createdAt < $1.createdAt }
            .suffix(limit)
            .compactMap { r in r.offset.map { Row(id: r.id, date: r.createdAt, offset: $0, isCurrent: r.id == current.id) } }
        return rows.count >= 2 ? Array(rows) : []
    }
}
