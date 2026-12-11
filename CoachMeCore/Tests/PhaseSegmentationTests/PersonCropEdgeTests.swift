import XCTest
@testable import Model
@testable import PhaseSegmentation

final class PersonCropEdgeTests: XCTestCase {
    private static let bodyJoints: [PoseJoint] = [.nose, .leftShoulder, .rightShoulder, .leftHip, .rightHip,
                                                  .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]

    /// Nose at `top`, ankles at `bottom`, shoulders to ankles spread ±halfWidth around cx.
    private func person(cx: Double = 0.5, top: Double = 0.3, bottom: Double = 0.7, halfWidth: Double = 0.05,
                        presence: Double = 1) -> [Landmark] {
        var marks = Array(repeating: Landmark(cx, (top + bottom) / 2, 0, visibility: 1, presence: presence), count: 33)
        marks[PoseJoint.nose.rawValue].position.y = top
        for j in [PoseJoint.leftShoulder, .leftHip, .leftKnee, .leftAnkle] { marks[j.rawValue].position.x = cx - halfWidth }
        for j in [PoseJoint.rightShoulder, .rightHip, .rightKnee, .rightAnkle] { marks[j.rawValue].position.x = cx + halfWidth }
        for j in [PoseJoint.leftAnkle, .rightAnkle] { marks[j.rawValue].position.y = bottom }
        return marks
    }

    private func frames(_ marks: [Landmark], count: Int = 15, people: Int = 1) -> [PoseFrame] {
        (0..<count).map { PoseFrame(timestampSeconds: Double($0) / 30, imageLandmarks: marks, worldLandmarks: nil,
                                    detectedPersonCount: people) }
    }

    func testCropIsCentredOnTheBodyWithFixedProportions() throws {
        let crop = try XCTUnwrap(PersonCrop.estimate(from: frames(person())))
        XCTAssertEqual(crop.width, 0.4 * 1.1, accuracy: 1e-9)
        XCTAssertEqual(crop.height, 0.4 * 1.4, accuracy: 1e-9)
        XCTAssertEqual(crop.x + crop.width / 2, 0.5, accuracy: 1e-9)
        XCTAssertEqual(crop.y + crop.height / 2, 0.5, accuracy: 1e-9)
    }

    func testCropIsClampedAtThePictureEdge() throws {
        let crop = try XCTUnwrap(PersonCrop.estimate(from: frames(person(cx: 0.08))))
        XCTAssertEqual(crop.x, 0)
        XCTAssertLessThan(crop.width, 0.4 * 1.1)
        XCTAssertLessThanOrEqual(crop.x + crop.width, 1)
    }

    func testNeedsTwelveSinglePersonFrames() {
        XCTAssertNil(PersonCrop.estimate(from: frames(person(), count: 11)))
        XCTAssertNotNil(PersonCrop.estimate(from: frames(person(), count: 12)))
        XCTAssertNil(PersonCrop.estimate(from: frames(person(), count: 11) + frames(person(), count: 30, people: 2)))
    }

    func testLowPresenceOrOffPictureJointsDoNotCount() {
        XCTAssertNil(PersonCrop.estimate(from: frames(person(presence: 0.3))))
        var offPicture = person()
        for j in [PoseJoint.leftKnee, .rightKnee, .leftAnkle] { offPicture[j.rawValue].position.y = 1.2 }
        XCTAssertNil(PersonCrop.estimate(from: frames(offPicture)), "6 of 9 body joints is too few")
        var nonFinite = person()
        for j in [PoseJoint.leftKnee, .rightKnee, .leftAnkle] { nonFinite[j.rawValue].position.x = .nan }
        XCTAssertNil(PersonCrop.estimate(from: frames(nonFinite)))
    }

    func testTwoMissingJointsStillMakeABox() {
        var marks = person()
        for j in [PoseJoint.leftKnee, .rightKnee] { marks[j.rawValue].position.y = -0.1 }
        XCTAssertNotNil(PersonCrop.estimate(from: frames(marks)))
    }

    func testTinyPersonGivesNoCrop() {
        XCTAssertNil(PersonCrop.estimate(from: frames(person(top: 0.5, bottom: 0.57))))
    }

    func testAFewOddFramesDoNotMoveTheCrop() throws {
        let clean = try XCTUnwrap(PersonCrop.estimate(from: frames(person())))
        let waggle = frames(person()) + frames(person(cx: 0.8, top: 0.1, bottom: 0.9), count: 4)
        XCTAssertEqual(PersonCrop.estimate(from: waggle), clean)
    }
}
