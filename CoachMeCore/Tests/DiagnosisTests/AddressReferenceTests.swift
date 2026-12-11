import XCTest
@testable import Model
@testable import Diagnosis

final class AddressReferenceTests: XCTestCase {
    let calculator = SwingMetricsCalculator(handedness: .rightHanded, cameraView: .downTheLine)

    func frame(visibility: [PoseJoint: Double] = [:], people: Int = 1) -> PoseFrame {
        var world = [Landmark](repeating: Landmark(0, 0, 0, visibility: 0.9), count: 33)
        world[PoseJoint.leftShoulder.rawValue] = Landmark(0.2, -0.5, 0.05, visibility: 0.9)
        world[PoseJoint.rightShoulder.rawValue] = Landmark(-0.2, -0.5, -0.05, visibility: 0.9)
        world[PoseJoint.leftHip.rawValue] = Landmark(0.15, 0, 0, visibility: 0.9)
        world[PoseJoint.rightHip.rawValue] = Landmark(-0.15, 0, 0, visibility: 0.9)
        var image = world.map { Landmark($0.position.x + 0.5, $0.position.y + 0.6, 0, visibility: 0.9) }
        for (joint, v) in visibility {
            image[joint.rawValue] = Landmark(position: image[joint.rawValue].position, visibility: v)
        }
        return PoseFrame(timestampSeconds: 0, imageLandmarks: image, worldLandmarks: world, detectedPersonCount: people)
    }

    func testReliableAddressFrameGivesZeroRotationOnTheSamePose() throws {
        let reference = calculator.addressReference(from: frame())
        XCTAssertNotNil(try? reference.get())
        let metrics = calculator.metrics(for: frame(), addressReference: reference)
        XCTAssertEqual(try XCTUnwrap(metrics.outcome(.shoulderLineRotation).value), 0, accuracy: 1e-9)
    }

    func testAddressFrameWithHiddenShoulderIsNotUsedAsReference() {
        let reference = calculator.addressReference(from: frame(visibility: [.leftShoulder: 0.2]))
        guard case .failure(let reason) = reference else { return XCTFail("看不清的准备姿势不应作为参照") }
        XCTAssertEqual(reason, .addressReferenceUnreliable)
        let metrics = calculator.metrics(for: frame(), addressReference: reference)
        for id in [MetricID.shoulderLineRotation, .hipLineRotation, .shoulderHipSeparation] {
            XCTAssertEqual(metrics.outcome(id), .unavailable(.addressReferenceUnreliable))
        }
    }

    func testAddressFrameWithTwoPeopleIsNotUsedAsReference() {
        if case .success = calculator.addressReference(from: frame(people: 2)) { XCTFail("多人画面不应作为参照") }
    }

    func testNoAddressKeyframeStillSaysItIsMissing() {
        let metrics = calculator.metrics(for: frame(), addressReference: nil)
        XCTAssertEqual(metrics.outcome(.shoulderLineRotation), .unavailable(.addressReferenceMissing))
    }
}
