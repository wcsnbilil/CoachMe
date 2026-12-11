import XCTest
@testable import Model

final class PoseFrameTests: XCTestCase {

    private func frame(count: Int = 33, world: Bool = true) -> PoseFrame {
        let image = (0..<count).map { Landmark(Double($0) / 100, 0.5, 0, visibility: 0.9) }
        let worldMarks = world ? (0..<count).map { Landmark(Double($0), 1, 2) } : nil
        return PoseFrame(timestampSeconds: 1.25, imageLandmarks: image, worldLandmarks: worldMarks, detectedPersonCount: 1)
    }

    // MARK: - Landmark access

    func testLandmarksAreLookedUpByModelIndex() {
        let f = frame()
        XCTAssertEqual(f.imageLandmark(.rightWrist)?.position.x ?? -1, 0.16, accuracy: 1e-12)
        XCTAssertEqual(f.worldLandmark(.leftHip)?.position.x, 23)
        XCTAssertEqual(f.landmark(.leftHip, in: .imagePlane2D), f.imageLandmark(.leftHip))
        XCTAssertEqual(f.landmark(.leftHip, in: .worldEstimate3D), f.worldLandmark(.leftHip))
    }

    func testMissingIndicesAndMissingWorldGiveNil() {
        let short = frame(count: 20)
        XCTAssertNotNil(short.imageLandmark(.leftIndex))
        XCTAssertNil(short.imageLandmark(.rightIndex))
        XCTAssertNil(short.worldLandmark(.leftHip))
        let noWorld = frame(world: false)
        XCTAssertNil(noWorld.worldLandmark(.nose))
        XCTAssertNil(noWorld.landmark(.nose, in: .worldEstimate3D))
        XCTAssertNotNil(noWorld.landmark(.nose, in: .imagePlane2D))
    }

    func testPoseFrameRoundTripsThroughCoding() throws {
        let f = frame()
        let back = try JSONDecoder().decode(PoseFrame.self, from: JSONEncoder().encode(f))
        XCTAssertEqual(back.timestampSeconds, f.timestampSeconds)
        XCTAssertEqual(back.imageLandmarks, f.imageLandmarks)
        XCTAssertEqual(back.worldLandmarks, f.worldLandmarks)
        XCTAssertEqual(back.detectedPersonCount, 1)
        let noWorld = try JSONDecoder().decode(PoseFrame.self, from: JSONEncoder().encode(frame(world: false)))
        XCTAssertNil(noWorld.worldLandmarks)
    }

    // MARK: - Torso frame

    func testTorsoFrameNeedsAllFourTrunkLandmarks() {
        XCTAssertNil(frame(count: PoseJoint.rightHip.rawValue).torsoFrame(in: .imagePlane2D))
        XCTAssertNil(frame(world: false).torsoFrame(in: .worldEstimate3D))
    }

    func testTorsoFrameIsNilWhenTheTrunkCollapses() {
        let p = Vector3(0.5, 0.5, 0)
        XCTAssertNil(TorsoFrame.make(leftHip: p, rightHip: p, leftShoulder: p, rightShoulder: p))
        XCTAssertNil(TorsoFrame.make(leftHip: Vector3(0, 0, 0), rightHip: Vector3(0, 1, 0),
                                     leftShoulder: Vector3(0, 2, 0), rightShoulder: Vector3(0, 2, 0)),
                     "hip line along the trunk axis gives no lateral direction")
    }

    func testLocalisedTrunkPointsAreUnitsOfTorsoLength() throws {
        let torso = try XCTUnwrap(TorsoFrame.make(leftHip: Vector3(-1, 0, 0), rightHip: Vector3(1, 0, 0),
                                                  leftShoulder: Vector3(-1, 3, 0), rightShoulder: Vector3(1, 3, 0)))
        XCTAssertEqual(torso.torsoLength, 3, accuracy: 1e-12)
        XCTAssertEqual(torso.localise(Vector3(0, 0, 0)), Vector3(0, 0, 0))
        let shoulder = try XCTUnwrap(torso.localise(Vector3(0, 3, 0)))
        XCTAssertEqual(shoulder.x, 0, accuracy: 1e-12)
        XCTAssertEqual(shoulder.y, 0, accuracy: 1e-12)
        XCTAssertEqual(shoulder.z, 1, accuracy: 1e-12)
        let rightHip = try XCTUnwrap(torso.localise(Vector3(1, 0, 0)))
        XCTAssertEqual(rightHip.x, 1.0 / 3, accuracy: 1e-12)
    }

    // MARK: - Vector3

    func testCrossProductIsRightHanded() {
        XCTAssertEqual(Vector3(1, 0, 0).cross(Vector3(0, 1, 0)), Vector3(0, 0, 1))
        XCTAssertEqual(Vector3(0, 1, 0).cross(Vector3(1, 0, 0)), Vector3(0, 0, -1))
    }

    func testDegenerateVectorsGiveNilNotNaN() {
        XCTAssertNil(Vector3.zero.normalized())
        XCTAssertNil(Vector3(1e-9, 0, 0).normalized())
        XCTAssertNil(Vector3(0, 2, 0).projectedOntoPlane(normal: Vector3(0, 1, 0)))
        XCTAssertNil(Vector3(1, 0, 0).projectedOntoPlane(normal: .zero))
        let p = Vector3(3, 4, 5).projectedOntoPlane(normal: Vector3(0, 0, 2))
        XCTAssertEqual(p, Vector3(3, 4, 0))
    }

    // MARK: - Phases and keyframes

    /// Saved swings store these strings; renaming a case would make old records unreadable.
    func testPersistedRawValuesAreStable() {
        XCTAssertEqual(SwingPhase.allCases.map(\.rawValue),
                       ["address", "takeaway", "midBackswing", "top", "midDownswing", "impact", "finish"])
        XCTAssertEqual(CameraView.allCases.map(\.rawValue), ["faceOn", "downTheLine", "unknown"])
        XCTAssertEqual(ClubType.allCases.map(\.rawValue), ["driver", "wood", "hybrid", "iron", "wedge", "putter", "unknown"])
        XCTAssertEqual(Handedness.allCases.map(\.rawValue), ["rightHanded", "leftHanded"])
        XCTAssertEqual(MeasurementSpace.imagePlane2D.rawValue, "imagePlane2D")
        XCTAssertEqual(MeasurementSpace.worldEstimate3D.rawValue, "worldEstimate3D")
    }

    func testPhaseOrderIsSwingOrder() {
        XCTAssertEqual(SwingPhase.allCases.map(\.order), Array(0..<7))
        XCTAssertEqual(Set(SwingPhase.allCases.map(\.nameZH)).count, 7)
    }

    func testKeyframeLookupAndOrdering() {
        let marks = [Keyframe(phase: .impact, timestampSeconds: 2.0),
                     Keyframe(phase: .address, timestampSeconds: 0.5),
                     Keyframe(phase: .top, timestampSeconds: 1.6)]
        XCTAssertEqual(marks.keyframe(for: .top)?.timestampSeconds, 1.6)
        XCTAssertNil(marks.keyframe(for: .finish))
        XCTAssertEqual(marks.orderedPhases, [.address, .top, .impact])
    }

    func testCommonPhasesAreSharedOnesInSwingOrder() {
        let a = [Keyframe(phase: .finish, timestampSeconds: 3), Keyframe(phase: .top, timestampSeconds: 1),
                 Keyframe(phase: .address, timestampSeconds: 0)]
        let b = [Keyframe(phase: .top, timestampSeconds: 9), Keyframe(phase: .impact, timestampSeconds: 9.3),
                 Keyframe(phase: .finish, timestampSeconds: 10)]
        XCTAssertEqual(a.commonPhases(with: b), [.top, .finish])
        XCTAssertEqual(b.commonPhases(with: a), [.top, .finish])
        XCTAssertEqual(a.commonPhases(with: []), [])
    }

    func testKeyframeDefaultsAndCoding() throws {
        let k = Keyframe(phase: .top, timestampSeconds: 1.5)
        XCTAssertTrue(k.markedByCoach)
        XCTAssertEqual(k.note, "")
        let auto = Keyframe(phase: .impact, timestampSeconds: 1.9, markedByCoach: false, note: "SwingNet")
        XCTAssertEqual(try JSONDecoder().decode(Keyframe.self, from: JSONEncoder().encode(auto)), auto)
    }

    func testRolesMapToSidesForBothHands() {
        for h in Handedness.allCases {
            XCTAssertEqual(h.side(for: .lead), h.leadSide)
            XCTAssertEqual(h.side(for: .trail), h.trailSide)
            XCTAssertEqual(h.leadSide.opposite, h.trailSide)
        }
        XCTAssertEqual(PoseJoint.wrist(.left), .leftWrist)
        XCTAssertEqual(PoseJoint.ankle(.right), .rightAnkle)
        XCTAssertEqual(PoseJoint.hip(.left).rawValue, 23)
    }
}
