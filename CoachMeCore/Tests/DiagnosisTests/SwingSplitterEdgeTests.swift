import XCTest
@testable import Model
@testable import Diagnosis

/// Same cases as tools/split/test_swing_split.py.
final class SwingSplitterEdgeTests: XCTestCase {
    typealias P = SwingPathAnalyzer.PathPoint

    private func threeSwings() -> [[P]] {
        SwingSplitterTests.swing() + SwingSplitterTests.lowering() + SwingSplitterTests.swing()
            + SwingSplitterTests.lowering() + SwingSplitterTests.swing()
    }

    func testTooShortOrNoTrunkIsNoSwing() {
        XCTAssertTrue(SwingSplitter().findSwings(landmarks: Array(SwingSplitterTests.swing().prefix(9)), fps: 30).isEmpty)
        let noTrunk = SwingSplitterTests.swing().map { frame -> [P] in
            var f = frame
            for j in [11, 12, 23, 24] { f[j].visibility = 0 }
            return f
        }
        XCTAssertTrue(SwingSplitter().findSwings(landmarks: noTrunk, fps: 30).isEmpty)
    }

    func testSwingsComeOutInTimeOrder() {
        let found = SwingSplitter().findSwings(landmarks: threeSwings(), fps: 30)
        XCTAssertEqual(found.count, 3)
        for s in found {
            XCTAssertLessThan(s.address, s.top)
            XCTAssertLessThan(s.top, s.impact)
        }
        for (a, b) in zip(found, found.dropFirst()) { XCTAssertLessThan(a.impact, b.address) }
    }

    func testPositionInThePictureDoesNotMatter() {
        let moved = threeSwings().map { $0.map { P(x: $0.x + 123, y: $0.y - 45, visibility: $0.visibility) } }
        XCTAssertEqual(SwingSplitter().findSwings(landmarks: moved, fps: 30),
                       SwingSplitter().findSwings(landmarks: threeSwings(), fps: 30))
    }

    func testDoubleFrameRateFindsTheSameSwings() {
        let lm = threeSwings()
        let at30 = SwingSplitter().findSwings(landmarks: lm, fps: 30)
        let at60 = SwingSplitter().findSwings(landmarks: lm.flatMap { [$0, $0] }, fps: 60)
        XCTAssertEqual(at60.count, at30.count)
        for (a, b) in zip(at30, at60) {
            XCTAssertEqual(Double(b.address) / 2, Double(a.address), accuracy: 2)
            XCTAssertEqual(Double(b.top) / 2, Double(a.top), accuracy: 2)
            XCTAssertEqual(Double(b.impact) / 2, Double(a.impact), accuracy: 2)
        }
    }

    func testOneMissingWristAtTheTopDoesNotMoveTheSwing() {
        var lm = SwingSplitterTests.swing()
        let base = SwingSplitter().findSwings(landmarks: lm, fps: 30)
        for f in 40..<50 { lm[f][16] = .missing }
        XCTAssertEqual(SwingSplitter().findSwings(landmarks: lm, fps: 30), base)
    }

    func testPoseFramesGiveTheSameSwingsAsPixels() {
        let lm = threeSwings()
        let frames = lm.enumerated().map { i, pts in
            PoseFrame(timestampSeconds: Double(i) / 30,
                      imageLandmarks: pts.map { Landmark($0.x / 640, $0.y / 480, 0, visibility: $0.visibility) },
                      worldLandmarks: nil, detectedPersonCount: 1)
        }
        XCTAssertEqual(SwingSplitter().findSwings(frames: frames, imageWidth: 640, imageHeight: 480),
                       SwingSplitter().findSwings(landmarks: lm, fps: 30))
    }

    // MARK: - Frame rate

    func testFrameRateIsOneOverTheMedianStep() {
        func frames(_ times: [Double]) -> [PoseFrame] {
            times.map { PoseFrame(timestampSeconds: $0, imageLandmarks: [], worldLandmarks: nil, detectedPersonCount: 0) }
        }
        XCTAssertEqual(SwingSplitter.frameRate([]), 30)
        XCTAssertEqual(SwingSplitter.frameRate(frames([1])), 30)
        XCTAssertEqual(SwingSplitter.frameRate(frames([1, 1, 1])), 30)
        XCTAssertEqual(SwingSplitter.frameRate(frames((0..<10).map { Double($0) / 60 })), 60, accuracy: 1e-6)
        XCTAssertEqual(SwingSplitter.frameRate(frames([0, 0.01, 0.02, 0.03, 0.5, 0.51])), 100, accuracy: 1e-6)
    }

    // MARK: - Windows

    func testFewerThanTwoSwingsIsAnalysedWhole() {
        let one = [SwingSplitter.Swing(address: 20, top: 45, impact: 55)]
        XCTAssertTrue(SwingSplitter.windows([], frameCount: 90, fps: 30).isEmpty)
        XCTAssertTrue(SwingSplitter.windows(one, frameCount: 90, fps: 30).isEmpty)
        XCTAssertEqual(SwingSplitter.windows(one, frameCount: 90, fps: 30, single: true).count, 1)
        XCTAssertTrue(SwingSplitter.windows([], frameCount: 90, fps: 30, single: true).isEmpty)
    }

    func testWindowsHoldTheirSwingStayInTheClipAndNeverOverlap() {
        let lm = threeSwings()
        let found = SwingSplitter().findSwings(landmarks: lm, fps: 30)
        let windows = SwingSplitter.windows(found, frameCount: lm.count, fps: 30)
        XCTAssertEqual(windows.count, 3)
        for (s, w) in zip(found, windows) {
            XCTAssertTrue(0 <= w.start && w.start <= s.address)
            XCTAssertTrue(s.impact < w.end && w.end <= lm.count)
        }
        for (a, b) in zip(windows, windows.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
    }

    func testSlowMotionSwingGetsWiderPadding() {
        let fps = 30.0
        let real = SwingSplitter.windows([.init(address: 100, top: 120, impact: 130)], frameCount: 10_000, fps: fps, single: true)[0]
        let took = Int(SwingSplitter.slowSwingSeconds * 3 * fps)
        let slow = SwingSplitter.windows([.init(address: 100, top: 100 + took * 2 / 3, impact: 100 + took)],
                                         frameCount: 10_000, fps: fps, single: true)[0]
        XCTAssertGreaterThan(100 - slow.start, 100 - real.start)
        XCTAssertGreaterThan(slow.end - (100 + took), real.end - 130)
    }

    func testPaddingIsClippedAtBothEnds() {
        XCTAssertEqual(SwingSplitter.windows([.init(address: 0, top: 5, impact: 8)], frameCount: 9, fps: 30, single: true),
                       [.init(start: 0, end: 9)])
    }
}
