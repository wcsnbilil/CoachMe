import XCTest
@testable import Model
@testable import PhaseSegmentation

/// Same properties as tools/benchmark/test_selector_properties.py.
final class SwingNetEventSelectorPropertyTests: XCTestCase {
    private static let events = 8
    private static let background = Array(repeating: 0.0, count: 8) + [1.0]

    private struct LCG {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    private static func score(_ rows: [[Double]], _ frames: [Int]) -> Double {
        frames.enumerated().reduce(1.0) { $0 * max(rows[$1.element][$1.offset], SwingPhasesThresholds.probabilityFloor) }
    }

    private static func bruteForce(_ rows: [[Double]]) -> [Int] {
        var best: [Int] = [], bestScore = -1.0
        func walk(_ chosen: [Int], from: Int) {
            if chosen.count == events {
                let s = score(rows, chosen)
                if s > bestScore { best = chosen; bestScore = s }
                return
            }
            guard from < rows.count else { return }
            for f in from..<rows.count where rows.count - f >= events - chosen.count {
                walk(chosen + [f], from: f + 1)
            }
        }
        walk([], from: 0)
        return best
    }

    private func marks(_ rows: [[Double]], start: Double = 0, step: Double = 1) throws -> [Keyframe] {
        var selector = SwingNetEventSelector()
        for (i, row) in rows.enumerated() { try selector.append(probabilities: row, timestamp: start + Double(i) * step) }
        return selector.keyframes()
    }

    func testPicksTheBestIncreasingFramesOnRandomInput() throws {
        var rng = LCG(state: 7)
        for trial in 0..<200 {
            let n = Self.events + Int(rng.next() * 5)
            let rows = (0..<n).map { _ in (0..<Self.events).map { _ in rng.next() } + [0] }
            let picked = try XCTUnwrap(SwingNetEventSelector.ordered(rows))
            XCTAssertEqual(picked.frames, Self.bruteForce(rows), "trial \(trial)")
            XCTAssertEqual(picked.product, Self.score(rows, picked.frames), accuracy: 1e-15)
        }
    }

    func testPicksAreStrictlyIncreasingEvenWithFlooredScores() throws {
        var rng = LCG(state: 11)
        for _ in 0..<100 {
            let n = Self.events + Int(rng.next() * 20)
            let rows = (0..<n).map { _ in (0..<Self.events).map { _ in rng.next() < 0.6 ? 0 : rng.next() } + [0] }
            let frames = try XCTUnwrap(SwingNetEventSelector.ordered(rows)).frames
            XCTAssertEqual(frames.count, Self.events)
            XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0 < $1 }, "\(frames)")
        }
    }

    func testConfidenceLimitIsTheGeometricMeanOfTheEightPicks() throws {
        func diagonal(_ v: Double) -> [[Double]] {
            (0..<Self.events).map { i in (0..<Self.events).map { $0 == i ? v : 0 } + [1 - v] }
        }
        let limit = exp(SwingPhasesThresholds.minMeanLogProbability)
        XCTAssertEqual(try marks(diagonal(limit * 1.01)).count, 7)
        XCTAssertTrue(try marks(diagonal(limit * 0.99)).isEmpty)
    }

    func testEmptySelectorGivesNoMarks() {
        XCTAssertTrue(SwingNetEventSelector().keyframes().isEmpty)
        XCTAssertNil(SwingNetEventSelector.ordered([]))
    }

    func testRejectsScoresOutsideZeroToOne() {
        var selector = SwingNetEventSelector()
        var p = Array(repeating: 0.1, count: 9)
        p[2] = 1.2
        XCTAssertThrowsError(try selector.append(probabilities: p, timestamp: 0))
        p[2] = -0.1
        XCTAssertThrowsError(try selector.append(probabilities: p, timestamp: 0))
        p[2] = .infinity
        XCTAssertThrowsError(try selector.append(probabilities: p, timestamp: 0))
        XCTAssertThrowsError(try selector.append(probabilities: Array(repeating: 0.1, count: 10), timestamp: 0))
        XCTAssertNoThrow(try selector.append(probabilities: Array(repeating: 0.1, count: 9), timestamp: 0))
    }

    func testKeyframesAreInSwingOrderWithIncreasingTimes() throws {
        let rows = (0..<Self.events).map { i in (0..<Self.events).map { $0 == i ? 0.9 : 0.01 } + [0.0] }
        let k = try marks(rows, start: 3, step: 0.04)
        XCTAssertEqual(k.map(\.phase), SwingPhase.allCases)
        XCTAssertTrue(zip(k, k.dropFirst()).allSatisfy { $0.timestampSeconds < $1.timestampSeconds })
        XCTAssertEqual(k.last?.timestampSeconds ?? 0, 3 + 7 * 0.04, accuracy: 1e-12)
    }

    // MARK: - GolfDB split 1

    func testBackgroundBeforeOrAfterOnlyShiftsThePicksOnGolfDB() throws {
        let directory = GolfDBPhaseRegressionTests.directory("golfdb-split1-phases")
        let manifest = try JSONDecoder().decode(GolfDBPhaseRegressionTests.Manifest.self,
                                                from: Data(contentsOf: directory.appendingPathComponent("swings.json")))
        let raw = try Data(contentsOf: directory.appendingPathComponent("probabilities.u16"))
        let values: [UInt16] = raw.withUnsafeBytes { buffer in
            (0..<raw.count / 2).map { UInt16(littleEndian: buffer.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) }
        }
        let entries = manifest.swings ?? []
        XCTAssertEqual(entries.count, 350)
        let pad = Array(repeating: Self.background, count: 10)
        var differ: [String] = []
        for entry in entries {
            let rows = (0..<entry.frames).map { f -> [Double] in
                let start = entry.offset + f * manifest.classes
                return values[start..<start + manifest.classes].map { Double($0) / manifest.scale }
            }
            let base = SwingNetEventSelector.ordered(rows)
            let before = SwingNetEventSelector.ordered(pad + rows)
            let after = SwingNetEventSelector.ordered(rows + pad)
            if before?.frames.map({ $0 - 10 }) != base?.frames || after?.frames != base?.frames
                || before?.product != base?.product || after?.product != base?.product {
                differ.append(entry.key)
            }
        }
        XCTAssertTrue(differ.isEmpty, "\(differ.count) 段的选帧变了: \(differ.prefix(10))")
    }
}
