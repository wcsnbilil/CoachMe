import XCTest
@testable import Model
@testable import Diagnosis
import DiagnosisTestSupport

/// The verdict must not depend on where the golfer stands in the picture, on the video's resolution, on which
/// way the picture faces, or on which arm the pose model calls left. Same properties as
/// tools/faults/test_golfdb_invariance.py.
final class SwingPathInvarianceTests: XCTestCase {
    typealias P = SwingPathAnalyzer.PathPoint
    typealias R = SwingPathAnalyzer.Result

    static let leftRight = [(1, 4), (2, 5), (3, 6), (7, 8), (9, 10), (11, 12), (13, 14), (15, 16), (17, 18), (19, 20),
                            (21, 22), (23, 24), (25, 26), (27, 28), (29, 30), (31, 32)]

    static func moved(_ lm: [[P]], dx: Double, dy: Double, scale: Double = 1) -> [[P]] {
        lm.map { $0.map { P(x: $0.x * scale + dx, y: $0.y * scale + dy, visibility: $0.visibility) } }
    }

    static func mirrored(_ lm: [[P]], width: Double) -> [[P]] {
        lm.map { $0.map { P(x: width - $0.x, y: $0.y, visibility: $0.visibility) } }
    }

    static func swapped(_ lm: [[P]]) -> [[P]] {
        lm.map { frame in
            var f = frame
            for (a, b) in leftRight where f.indices.contains(b) { f.swapAt(a, b) }
            return f
        }
    }

    static func same(_ a: R, _ b: R, flippedSide: Bool = false) -> Bool {
        let offsets: Bool
        switch (a.offset, b.offset) {
        case (nil, nil): offsets = true
        case let (x?, y?): offsets = abs(x - y) < 1e-9
        default: offsets = false
        }
        let sides = flippedSide ? a.side.map { -$0 } == b.side : a.side == b.side
        return a.verdict == b.verdict && a.refusal == b.refusal && a.confidence == b.confidence && offsets && sides
    }

    private func analyze(_ s: ([[P]], Int, Int, Int), _ lm: [[P]]? = nil) -> R {
        SwingPathAnalyzer().analyze(landmarks: lm ?? s.0, address: s.1, top: s.2, impact: s.3)
    }

    private var swings: [([[P]], Int, Int, Int)] {
        [SyntheticSwing.make(loop: 0.6), SyntheticSwing.make(loop: -0.4), SyntheticSwing.make(loop: 0),
         SyntheticSwing.make(loop: 0.25, frames: 120, noise: 1.5, seed: 3), SyntheticSwing.make(shoulderWidth: 0.9),
         SyntheticSwing.make(loop: 0.3, lefty: true)]
    }

    // MARK: - Synthetic swings

    func testMovingTheGolferInThePictureChangesNothing() {
        for s in swings {
            let base = analyze(s)
            XCTAssertTrue(Self.same(base, analyze(s, Self.moved(s.0, dx: 137.25, dy: -58.5))), "\(base.verdict)")
        }
    }

    func testAHigherResolutionCopyGivesTheSameResult() {
        for s in swings {
            let base = analyze(s)
            XCTAssertTrue(Self.same(base, analyze(s, Self.moved(s.0, dx: 0, dy: 0, scale: 2.5))), "\(base.verdict)")
        }
    }

    func testAMirroredPictureIsTheSameSwingFromTheOtherSide() {
        for s in swings {
            let base = analyze(s)
            XCTAssertTrue(Self.same(base, analyze(s, Self.mirrored(s.0, width: 400)), flippedSide: true), "\(base.verdict)")
        }
    }

    func testLeftRightLabelsFromTheModelDoNotMatter() {
        for s in swings {
            let base = analyze(s)
            XCTAssertTrue(Self.same(base, analyze(s, Self.swapped(s.0))), "\(base.verdict)")
        }
    }

    func testOffsetGrowsWithTheLoopTowardTheBall() throws {
        for frames in [40, 60, 160] {
            var last = -Double.infinity
            for tenth in -5...8 {
                let r = analyze(SyntheticSwing.make(loop: Double(tenth) / 10, frames: frames))
                let offset = try XCTUnwrap(r.offset, "loop \(tenth) frames \(frames)")
                XCTAssertGreaterThan(offset, last, "loop \(tenth) frames \(frames)")
                last = offset
            }
        }
    }

    func testVerdictFollowsTheCalibrationLimits() throws {
        let analyzer = SwingPathAnalyzer()
        for tenth in -6...9 {
            let s = SyntheticSwing.make(loop: Double(tenth) / 10)
            let r = analyzer.analyze(landmarks: s.0, address: s.1, top: s.2, impact: s.3)
            let offset = try XCTUnwrap(r.offset)
            let expected: SwingPathAnalyzer.Verdict = offset > analyzer.calibration.outside ? .overTheTop
                : offset < analyzer.calibration.inside ? .tooInside : .withinProRange
            XCTAssertEqual(r.verdict, expected, "loop \(tenth) offset \(offset)")
        }
    }

    // MARK: - Result shape

    func testPhasesOutOfOrderAreRefused() {
        let s = SyntheticSwing.make()
        let a = SwingPathAnalyzer()
        for (ad, top, imp) in [(-1, s.2, s.3), (s.2, s.2, s.3), (s.1, s.3, s.3), (s.1, s.2, s.0.count), (s.3, s.2, s.1)] {
            let r = a.analyze(landmarks: s.0, address: ad, top: top, impact: imp)
            XCTAssertEqual(r.refusal, .phaseOrder, "\(ad) \(top) \(imp)")
        }
        XCTAssertEqual(a.analyze(frames: [], address: 0, top: 1, impact: 2, imageWidth: 1, imageHeight: 1).refusal, .phaseOrder)
    }

    func testRefusedResultsCarryNoNumbersToShow() {
        let r = analyze(SyntheticSwing.make(shoulderWidth: 0.9))
        XCTAssertEqual(r.verdict, .cannotJudge)
        XCTAssertNotNil(r.refusal)
        XCTAssertNil(r.offset)
        XCTAssertNil(r.confidence)
        XCTAssertTrue(r.hands.isEmpty)
    }

    func testJudgedResultsCarryEverythingTheReportDraws() throws {
        for s in swings where analyze(s).refusal == nil {
            let r = analyze(s)
            XCTAssertNotEqual(r.verdict, .cannotJudge)
            XCTAssertNotNil(r.offset)
            XCTAssertNotNil(r.confidence)
            XCTAssertTrue(r.side == 1 || r.side == -1)
            XCTAssertEqual(r.hands.count, s.0.count)
            XCTAssertEqual(r.referenceLine.count, 2)
            let address = try XCTUnwrap(r.addressFrame)
            XCTAssertTrue((0...s.1).contains(address), "\(address)")
            XCTAssertGreaterThan(try XCTUnwrap(r.torsoPixels), 0)
            XCTAssertLessThan(r.referenceLine[1].y, r.referenceLine[0].y, "line runs from the hands up to the shoulders")
        }
    }

    func testRefusalsAndVerdictsSurviveCoding() throws {
        for s in swings {
            let r = analyze(s)
            XCTAssertEqual(try JSONDecoder().decode(R.self, from: JSONEncoder().encode(Self.finiteHands(r))), Self.finiteHands(r))
        }
    }

    private static func finiteHands(_ r: R) -> R {
        var out = r
        out.hands = r.hands.filter { $0.x.isFinite && $0.y.isFinite }
        return out
    }

    // MARK: - GolfDB 400

    func testGolfDBVerdictsDoNotDependOnPositionMirrorOrLabels() throws {
        typealias G = GolfDB400RegressionTests
        let directory = G.dataDirectory
        let manifest = try JSONDecoder().decode(G.Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("swings.json")))
        let raw = try Data(contentsOf: directory.appendingPathComponent("landmarks.i16"))
        let values: [Int16] = raw.withUnsafeBytes { buffer in
            (0..<raw.count / 2).map { Int16(littleEndian: buffer.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
        let analyzer = SwingPathAnalyzer()
        var differ: [String] = []
        var checked = 0
        for swing in manifest.swings.enumerated().filter({ $0.offset % 4 == 0 }).map(\.element) {
            let lm: [[P]] = (0..<swing.frames).map { frame in
                (0..<manifest.joints).map { joint in
                    let at = swing.offset + (frame * manifest.joints + joint) * 3
                    guard values[at] != manifest.missing else { return .missing }
                    return P(x: Double(values[at]) / manifest.xyScale * swing.width,
                             y: Double(values[at + 1]) / manifest.xyScale * swing.height,
                             visibility: Double(values[at + 2]) / manifest.visibilityScale)
                }
            }
            let (a, t, i) = (swing.events[G.addressEvent], swing.events[G.topEvent], swing.events[G.impactEvent])
            func run(_ x: [[P]]) -> R { analyzer.analyze(landmarks: x, address: a, top: t, impact: i) }
            let base = run(lm)
            if !Self.same(base, run(Self.moved(lm, dx: 137.25, dy: -58.5))) { differ.append("\(swing.name) moved") }
            if !Self.same(base, run(Self.mirrored(lm, width: swing.width)), flippedSide: true) { differ.append("\(swing.name) mirrored") }
            if !Self.same(base, run(Self.swapped(lm))) { differ.append("\(swing.name) swapped") }
            checked += 1
        }
        XCTAssertEqual(checked, 100)
        XCTAssertTrue(differ.isEmpty, "\(differ.count) 处结果变了:\n" + differ.prefix(20).joined(separator: "\n"))
    }
}
