import XCTest
@testable import Model
@testable import Diagnosis
@testable import Beta
import DiagnosisTestSupport

final class PathEvidenceTests: XCTestCase {
    private func evidence(_ s: ([[SwingPathAnalyzer.PathPoint]], Int, Int, Int)) -> (SwingPathAnalyzer.Result, PathEvidence) {
        let r = SwingPathAnalyzer().analyze(landmarks: s.0, address: s.1, top: s.2, impact: s.3)
        let ev = PathEvidence(result: r, top: s.2, impact: s.3, frameSeconds: s.0.indices.map { Double($0) / 30 },
                              imageWidth: 400, imageHeight: 400)
        return (r, ev)
    }

    func testDownswingIsEveryFrameFromTopToImpact() {
        let s = SyntheticSwing.make(loop: 0.6)
        let (r, ev) = evidence(s)
        XCTAssertEqual(ev.downswing.count, s.3 - s.2 + 1)
        XCTAssertEqual(ev.downswing.first, PathEvidence.Point(x: r.hands[s.2].x, y: r.hands[s.2].y))
        XCTAssertEqual(ev.referenceLine.count, 2)
        XCTAssertEqual(ev.verdict, r.verdict)
        XCTAssertEqual(ev.confidence, r.confidence)
        XCTAssertTrue(ev.isJudged)
    }

    func testRefusedResultDrawsNothing() {
        let (r, ev) = evidence(SyntheticSwing.make(shoulderWidth: 0.9))
        XCTAssertEqual(ev.refusal, r.refusal)
        XCTAssertFalse(ev.isJudged)
        XCTAssertTrue(ev.downswing.isEmpty)
        XCTAssertNil(ev.rangeBand())
        XCTAssertNil(ev.confidence)
    }

    func testOutOfRangePhasesGiveNoDownswingInsteadOfCrashing() {
        let s = SyntheticSwing.make(loop: 0.6)
        let r = SwingPathAnalyzer().analyze(landmarks: s.0, address: s.1, top: s.2, impact: s.3)
        for (top, impact) in [(s.3, s.2), (-1, s.3), (s.2, s.0.count + 5)] {
            let ev = PathEvidence(result: r, top: top, impact: impact, frameSeconds: [], imageWidth: 400, imageHeight: 400)
            XCTAssertTrue(ev.downswing.isEmpty, "\(top) \(impact)")
            XCTAssertNil(ev.evidenceSeconds)
        }
    }

    func testBandIsMirroredForALeftHandedGolfer() throws {
        let (r, ev) = evidence(SyntheticSwing.make(loop: 0.6, lefty: true))
        XCTAssertEqual(r.side, -1)
        let band = try XCTUnwrap(ev.rangeBand())
        let x = try XCTUnwrap(ev.referenceX(atY: band.inside[0].y))
        XCTAssertLessThan(band.outside[0].x, x)
        XCTAssertGreaterThan(band.inside[0].x, x)
    }

    func testBandHasConstantWidthAndRequestedSteps() throws {
        let (_, ev) = evidence(SyntheticSwing.make(loop: 0))
        let band = try XCTUnwrap(ev.rangeBand(steps: 6))
        XCTAssertEqual(band.inside.count, 7)
        XCTAssertEqual(band.outside.count, 7)
        let torso = try XCTUnwrap(ev.torsoPixels)
        for (i, o) in zip(band.inside, band.outside) {
            XCTAssertEqual(i.y, o.y)
            XCTAssertEqual(o.x - i.x, (ev.calibration.outside - ev.calibration.inside) * torso, accuracy: 1e-9)
        }
        XCTAssertEqual(band.inside[0].y, ev.referenceLine[0].y, accuracy: 1e-9)
        XCTAssertTrue(zip(band.inside, band.inside.dropFirst()).allSatisfy { $0.y > $1.y }, "band runs upward")
    }

    func testReferenceLineGeometry() {
        func ev(_ line: [PathEvidence.Point]) -> PathEvidence {
            PathEvidence(verdict: .withinProRange, refusal: nil, offset: 0, side: 1, imageWidth: 100, imageHeight: 100,
                         downswing: [], referenceLine: line, torsoPixels: 50, evidenceSeconds: nil)
        }
        let line = ev([.init(x: 10, y: 90), .init(x: 30, y: 10)])
        XCTAssertEqual(line.referenceX(atY: 90), 10)
        XCTAssertEqual(line.referenceX(atY: 10), 30)
        XCTAssertEqual(line.referenceX(atY: 50) ?? .nan, 20, accuracy: 1e-12)
        XCTAssertNil(ev([.init(x: 10, y: 50), .init(x: 30, y: 50)]).referenceX(atY: 50), "horizontal line")
        XCTAssertNil(ev([.init(x: 10, y: 50)]).referenceX(atY: 50))
        XCTAssertNil(ev([]).rangeBand())
    }

    func testEvidenceSurvivesCoding() throws {
        let (_, ev) = evidence(SyntheticSwing.make(loop: -0.4))
        XCTAssertEqual(try JSONDecoder().decode(PathEvidence.self, from: JSONEncoder().encode(ev)), ev)
        let none = PathEvidence.swingNotFound(imageWidth: 720, imageHeight: 1280)
        XCTAssertEqual(try JSONDecoder().decode(PathEvidence.self, from: JSONEncoder().encode(none)), none)
    }
}
