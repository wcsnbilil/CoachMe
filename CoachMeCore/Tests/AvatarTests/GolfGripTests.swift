import XCTest
@testable import Model
@testable import Avatar

final class GolfGripTests: XCTestCase {
    static func apart() -> [PoseJoint: Vector3] {
        var p = GolfAvatarPose.rest
        p[.leftElbow] = Vector3(0.45, 1.30, 0.20); p[.leftWrist] = Vector3(0.70, 1.20, 0.25)
        p[.rightElbow] = Vector3(-0.20, 1.10, 0.30); p[.rightWrist] = Vector3(-0.10, 0.90, 0.40)
        p[.leftIndex] = Vector3(0.78, 1.18, 0.26)
        return p
    }

    func testHandsThatWereSeenApartAreHeldTogetherWithoutStretchingTheArms() {
        let before = Self.apart()
        let after = GolfGrip.held(before)
        XCTAssertLessThanOrEqual((after[.leftWrist]! - after[.rightWrist]!).length, GolfGrip.widest + 1e-9, "双手握在一起")
        for side in [BodySide.left, .right] {
            for (a, b) in [(PoseJoint.shoulder(side), PoseJoint.elbow(side)), (.elbow(side), .wrist(side))] {
                XCTAssertEqual((after[b]! - after[a]!).length, (before[b]! - before[a]!).length, accuracy: 1e-9, "\(side) 手臂长度不变")
            }
        }
        XCTAssertEqual(after[.leftIndex]! - after[.leftWrist]!, before[.leftIndex]! - before[.leftWrist]!)
        for joint in [PoseJoint.leftShoulder, .rightShoulder, .leftHip, .rightHip, .nose, .leftAnkle] { XCTAssertEqual(after[joint], before[joint]) }
    }

    func testTheSeenHandHoldsTheGripWhereItWas() {
        var before = Self.apart()
        before[.leftElbow] = Vector3(0.22, 1.15, 0.32); before[.leftWrist] = Vector3(0.05, 1.00, 0.40)
        before[.rightElbow] = Vector3(-0.25, 1.05, 0.30)
        let after = GolfGrip.held(before, leftTrust: 1, rightTrust: 0)
        let grip = (after[.leftWrist]! + after[.rightWrist]!) / 2
        XCTAssertLessThan((grip - before[.leftWrist]!).length, GolfGrip.widest)
    }

    func testHandsOutOfReachStillMeet() {
        var before = Self.apart()
        before[.leftElbow] = Vector3(0.52, 1.43, 0.16); before[.leftWrist] = Vector3(0.78, 1.43, 0.16)
        before[.rightElbow] = Vector3(-0.52, 1.43, 0.16); before[.rightWrist] = Vector3(-0.78, 1.43, 0.16)
        let after = GolfGrip.held(before)
        XCTAssertEqual((after[.leftWrist]! - after[.rightWrist]!).length, GolfGrip.widest, accuracy: 1e-6)
        XCTAssertTrue(after.values.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
    }

    func testHandsAlreadyTogetherAreLeftAlone() {
        XCTAssertEqual(GolfGrip.held(GolfAvatarPose.rest), GolfAvatarPose.rest)
    }

    func testEveryFigureHoldsTheClub() {
        let figure = TwoViewFigure(timestampSeconds: 0, joints: PoseJoint.allCases.map { Self.apart()[$0] ?? Self.apart()[.nose]! })
        let pose = GolfAvatarPose(figure: figure)
        XCTAssertLessThanOrEqual((pose.joints[.leftWrist]! - pose.joints[.rightWrist]!).length, GolfGrip.widest + 1e-9)
        XCTAssertTrue(pose.estimated.isSuperset(of: [.leftWrist, .rightWrist]))
        let template = GolfAvatarPose(frame: nil)
        XCTAssertLessThanOrEqual((template.joints[.leftWrist]! - template.joints[.rightWrist]!).length, GolfGrip.widest + 1e-9)
    }
}
