import XCTest
@testable import Model
@testable import PoseDetection

final class PoseTrackSelectorEdgeTests: XCTestCase {
    private func pose(_ x: Double, _ y: Double, size: Double = 0.2) -> [Landmark] {
        var p = Array(repeating: Landmark(x, y, 0), count: 33)
        p[11] = Landmark(x - 0.03, y - size / 2, 0); p[12] = Landmark(x + 0.03, y - size / 2, 0)
        p[23] = Landmark(x - 0.03, y + size / 2, 0); p[24] = Landmark(x + 0.03, y + size / 2, 0)
        return p
    }

    func testFirstFramePicksTheLargestBodyWhateverTheOrder() {
        let small = pose(0.1, 0.5, size: 0.1), golfer = pose(0.5, 0.5, size: 0.35), mid = pose(0.8, 0.5, size: 0.2)
        for order in [[small, golfer, mid], [golfer, mid, small], [mid, small, golfer]] {
            var sel = PoseTrackSelector()
            XCTAssertEqual(sel.select(order), order.firstIndex(of: golfer))
        }
    }

    func testAPoseWithoutTrunkIsNeverPreferredOnTheFirstFrame() {
        var sel = PoseTrackSelector()
        XCTAssertEqual(sel.select([Array(pose(0.5, 0.5, size: 0.5).prefix(20)), pose(0.2, 0.5, size: 0.1)]), 1)
    }

    func testAnEmptyFrameDoesNotLoseTheGolfer() {
        var sel = PoseTrackSelector()
        let golfer = pose(0.5, 0.5, size: 0.3), bystander = pose(0.1, 0.4, size: 0.1)
        XCTAssertEqual(sel.select([golfer, bystander]), 0)
        XCTAssertNil(sel.select([]))
        XCTAssertEqual(sel.select([bystander, pose(0.51, 0.5, size: 0.3)]), 1)
    }

    func testFollowsTheGolferEvenWhenSomeoneLargerWalksIn() {
        var sel = PoseTrackSelector()
        var x = 0.4
        XCTAssertEqual(sel.select([pose(x, 0.5, size: 0.3)]), 0)
        for _ in 0..<10 {
            x += 0.01
            let walker = pose(0.9, 0.5, size: 0.6)
            XCTAssertEqual(sel.select([walker, pose(x, 0.5, size: 0.3)]), 1)
        }
    }

    func testAPoseWithNoTrunkPointsIsNotPickedOnceTracking() {
        var sel = PoseTrackSelector()
        XCTAssertEqual(sel.select([pose(0.5, 0.5)]), 0)
        XCTAssertEqual(sel.select([[], pose(0.9, 0.5)]), 1)
    }
}

final class PoseSequenceSmootherGateTests: XCTestCase {
    private func frame(_ t: Double, x: Double, wristVisibility: Double) -> PoseFrame {
        var image = Array(repeating: Landmark(0.5, 0.5, 0, visibility: 1), count: 33)
        image[PoseJoint.leftWrist.rawValue] = Landmark(x, 0.5, 0, visibility: wristVisibility)
        let world = (0..<33).map { i in Landmark(i == PoseJoint.leftWrist.rawValue ? x : 0, 0, 0) }
        return PoseFrame(timestampSeconds: t, imageLandmarks: image, worldLandmarks: world, detectedPersonCount: 1)
    }

    func testWorldLandmarksAreGatedByTheImageVisibilityOfTheSameJoint() {
        let frames = [frame(0, x: 0.2, wristVisibility: 1), frame(1.0 / 30, x: 0.3, wristVisibility: 1),
                      frame(2.0 / 30, x: 0.9, wristVisibility: 0.1)]
        let out = PoseSequenceSmoother().smooth(frames)
        let wrist = PoseJoint.leftWrist.rawValue
        XCTAssertEqual(out[2].imageLandmarks[wrist], frames[2].imageLandmarks[wrist])
        XCTAssertEqual(out[2].worldLandmarks?[wrist], frames[2].worldLandmarks?[wrist])
        XCTAssertNotEqual(out[1].worldLandmarks?[wrist], frames[1].worldLandmarks?[wrist], "a seen wrist is smoothed")
    }

    func testFramesKeepTheirOrderAndCount() {
        let frames = (0..<20).map { frame(Double($0) / 60, x: 0.3 + 0.01 * Double($0), wristVisibility: 1) }
        let out = PoseSequenceSmoother(parameters: .slowMotion).smooth(frames)
        XCTAssertEqual(out.map(\.timestampSeconds), frames.map(\.timestampSeconds))
        XCTAssertEqual(out.map(\.imageLandmarks.count), frames.map(\.imageLandmarks.count))
    }
}
