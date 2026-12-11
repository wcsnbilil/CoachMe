import XCTest
@testable import Model
@testable import Diagnosis

/// A standing body with known angles, in metres around the hip centre:
/// left arm hangs straight down then bends the forearm forward (elbow 90°), right arm hangs straight (180°),
/// left leg straight (180°), right shin forward (knee 90°). Both upper arms lie along the trunk (0°).
final class SwingMetricsCalculatorTests: XCTestCase {

    static func body() -> [Vector3] {
        var p = Array(repeating: Vector3(0, 0.7, 0.05), count: 33)
        p[PoseJoint.leftHip.rawValue] = Vector3(-0.1, 0, 0)
        p[PoseJoint.rightHip.rawValue] = Vector3(0.1, 0, 0)
        p[PoseJoint.leftShoulder.rawValue] = Vector3(-0.2, 0.5, 0)
        p[PoseJoint.rightShoulder.rawValue] = Vector3(0.2, 0.5, 0)
        p[PoseJoint.leftElbow.rawValue] = Vector3(-0.2, 0.2, 0)
        p[PoseJoint.rightElbow.rawValue] = Vector3(0.2, 0.2, 0)
        p[PoseJoint.leftWrist.rawValue] = Vector3(-0.2, 0.2, 0.3)
        p[PoseJoint.rightWrist.rawValue] = Vector3(0.2, -0.1, 0)
        p[PoseJoint.leftKnee.rawValue] = Vector3(-0.1, -0.4, 0)
        p[PoseJoint.rightKnee.rawValue] = Vector3(0.1, -0.4, 0)
        p[PoseJoint.leftAnkle.rawValue] = Vector3(-0.1, -0.8, 0)
        p[PoseJoint.rightAnkle.rawValue] = Vector3(0.1, -0.4, 0.4)
        return p
    }

    static func frame(_ points: [Vector3] = SwingMetricsCalculatorTests.body(), t: Double = 0, world: Bool = true, people: Int = 1,
                      visibility: [PoseJoint: Double] = [:], presence: [PoseJoint: Double] = [:]) -> PoseFrame {
        let image = points.enumerated().map { i, p in
            Landmark(position: p,
                     visibility: PoseJoint(rawValue: i).flatMap { visibility[$0] } ?? 1,
                     presence: PoseJoint(rawValue: i).flatMap { presence[$0] } ?? 1)
        }
        return PoseFrame(timestampSeconds: t, imageLandmarks: image,
                         worldLandmarks: world ? points.map { Landmark(position: $0) } : nil,
                         detectedPersonCount: people)
    }

    static func rotatedAboutUp(_ points: [Vector3], shoulders: Double, hips: Double) -> [Vector3] {
        func turn(_ p: Vector3, _ degrees: Double) -> Vector3 {
            let a = degrees * .pi / 180
            return Vector3(p.x * cos(a) + p.z * sin(a), p.y, -p.x * sin(a) + p.z * cos(a))
        }
        var out = points
        for j in [PoseJoint.leftShoulder, .rightShoulder] { out[j.rawValue] = turn(points[j.rawValue], shoulders) }
        for j in [PoseJoint.leftHip, .rightHip] { out[j.rawValue] = turn(points[j.rawValue], hips) }
        return out
    }

    let calculator = SwingMetricsCalculator(handedness: .rightHanded, cameraView: .downTheLine)

    private func value(_ m: FrameMetrics, _ id: MetricID, _ side: BodySide? = nil,
                       file: StaticString = #filePath, line: UInt = #line) -> Double {
        guard let v = m.outcome(id, side).value else {
            XCTFail("\(id) \(String(describing: side)) is \(m.outcome(id, side))", file: file, line: line)
            return .nan
        }
        return v
    }

    // MARK: - Group 1

    func testJointAnglesOfAKnownPose() {
        let m = calculator.metrics(for: Self.frame(), address: nil)
        XCTAssertEqual(value(m, .elbowInteriorAngle, .left), 90, accuracy: 1e-9)
        XCTAssertEqual(value(m, .elbowInteriorAngle, .right), 180, accuracy: 1e-9)
        XCTAssertEqual(value(m, .kneeInteriorAngle, .left), 180, accuracy: 1e-9)
        XCTAssertEqual(value(m, .kneeInteriorAngle, .right), 90, accuracy: 1e-9)
        XCTAssertEqual(value(m, .upperArmToTorsoAngle, .left), 0, accuracy: 1e-5)
        XCTAssertEqual(value(m, .upperArmToTorsoAngle, .right), 0, accuracy: 1e-5)
        XCTAssertEqual(value(m, .betweenUpperArmsAngle), 0, accuracy: 1e-5)
    }

    func testLeadAndTrailFollowHandedness() {
        let m = calculator.metrics(for: Self.frame(), address: nil)
        XCTAssertEqual(m.outcome(.elbowInteriorAngle, arm: .lead, handedness: .rightHanded), m.outcome(.elbowInteriorAngle, .left))
        XCTAssertEqual(m.outcome(.elbowInteriorAngle, arm: .trail, handedness: .rightHanded), m.outcome(.elbowInteriorAngle, .right))
        XCTAssertEqual(m.outcome(.elbowInteriorAngle, arm: .lead, handedness: .leftHanded), m.outcome(.elbowInteriorAngle, .right))
    }

    func testAnglesDoNotDependOnWhereTheBodyIsOrHowBigItIs() {
        let base = calculator.metrics(for: Self.frame(), address: nil)
        let moved = Self.body().map { $0 * 1.7 + Vector3(0.4, -1.2, 2.5) }
        let m = calculator.metrics(for: Self.frame(moved), address: nil)
        for (key, outcome) in base.outcomes {
            guard let v = outcome.value else { continue }
            XCTAssertEqual(m.outcomes[key]?.value ?? .nan, v, accuracy: 1e-5, "\(key)")
        }
    }

    // MARK: - Spaces

    func testNoWorldLandmarksMeansNoSilentFallbackToTheImage() {
        let m = calculator.metrics(for: Self.frame(world: false), address: nil)
        XCTAssertEqual(m.outcome(.elbowInteriorAngle, .left), .unavailable(.worldLandmarksMissing))
        XCTAssertEqual(m.outcome(.betweenUpperArmsAngle), .unavailable(.worldLandmarksMissing))
        XCTAssertTrue(m.wristBodyReferenced.isEmpty)
        XCTAssertEqual(m.wristImagePath.count, 2, "the on-screen path only needs the image")
    }

    func testImageSpaceWhenAskedFor() {
        let image = SwingMetricsCalculator(handedness: .rightHanded, cameraView: .downTheLine, space: .imagePlane2D)
        let m = image.metrics(for: Self.frame(world: false), address: nil)
        XCTAssertEqual(value(m, .elbowInteriorAngle, .right), 180, accuracy: 1e-9)
    }

    // MARK: - Quality gates

    func testLowVisibilityBlocksOnlyTheMetricsThatUseThatJoint() {
        let m = calculator.metrics(for: Self.frame(visibility: [.leftWrist: 0.2]), address: nil)
        XCTAssertEqual(m.outcome(.elbowInteriorAngle, .left), .unavailable(.lowVisibility))
        XCTAssertNotNil(m.outcome(.elbowInteriorAngle, .right).value)
        XCTAssertNotNil(m.outcome(.upperArmToTorsoAngle, .left).value)
        XCTAssertNil(m.wristBodyReferenced[.left])
        XCTAssertNil(m.wristImagePath[.left])
        XCTAssertNotNil(m.wristImagePath[.right])
    }

    func testVisibilityExactlyAtTheGatePasses() {
        let gate = QualityPolicy.default.minVisibility
        let m = calculator.metrics(for: Self.frame(visibility: [.leftWrist: gate]), address: nil)
        XCTAssertNotNil(m.outcome(.elbowInteriorAngle, .left).value)
    }

    func testPresenceIsOnlyCheckedWhenThePolicyAsks() {
        let f = Self.frame(presence: [.rightWrist: 0.1])
        XCTAssertNotNil(calculator.metrics(for: f, address: nil).outcome(.elbowInteriorAngle, .right).value)
        let strict = SwingMetricsCalculator(handedness: .rightHanded, cameraView: .downTheLine,
                                            policy: QualityPolicy(minPresence: 0.5))
        XCTAssertEqual(strict.metrics(for: f, address: nil).outcome(.elbowInteriorAngle, .right), .unavailable(.lowVisibility))
    }

    func testMissingLandmarkIsNotDegenerate() {
        let short = Array(Self.body().prefix(PoseJoint.leftAnkle.rawValue))
        let m = calculator.metrics(for: Self.frame(short), address: nil)
        XCTAssertEqual(m.outcome(.kneeInteriorAngle, .left), .unavailable(.missingLandmark))
        XCTAssertNotNil(m.outcome(.elbowInteriorAngle, .left).value)
    }

    func testCoincidentJointsAreDegenerateNotZero() {
        var p = Self.body()
        p[PoseJoint.leftElbow.rawValue] = p[PoseJoint.leftShoulder.rawValue]
        let m = calculator.metrics(for: Self.frame(p), address: nil)
        XCTAssertEqual(m.outcome(.elbowInteriorAngle, .left), .unavailable(.degenerateGeometry))
        XCTAssertEqual(m.outcome(.upperArmToTorsoAngle, .left), .unavailable(.degenerateGeometry))
    }

    func testAMissingOutcomeReadsAsMissingLandmark() {
        let m = calculator.metrics(for: Self.frame(), address: nil)
        XCTAssertEqual(m.outcome(.wristPathBodyReferenced, .left), .unavailable(.missingLandmark))
    }

    func testNobodyOrSeveralPeopleBlockEveryMetricWithOneReason() {
        for (people, reason) in [(0, MetricUnavailableReason.noPersonDetected), (2, .multiplePeople)] {
            let m = calculator.metrics(for: Self.frame(people: people), address: nil)
            XCTAssertEqual(m.quality.blockingReason, reason)
            for id in MetricID.allCases where id != .wristPathBodyReferenced {
                if MetricCatalog.isBilateral(id) {
                    XCTAssertEqual(m.outcome(id), .unavailable(reason), "\(id)")
                } else {
                    for side in BodySide.allCases { XCTAssertEqual(m.outcome(id, side), .unavailable(reason), "\(id) \(side)") }
                }
            }
            XCTAssertTrue(m.wristBodyReferenced.isEmpty)
            XCTAssertTrue(m.wristImagePath.isEmpty)
        }
        let empty = PoseFrame(timestampSeconds: 0, imageLandmarks: [], worldLandmarks: nil, detectedPersonCount: 1)
        XCTAssertEqual(calculator.metrics(for: empty, address: nil).quality.blockingReason, .noPersonDetected)
    }

    func testSeveralPeopleCanBeAllowedByPolicy() {
        let lenient = SwingMetricsCalculator(handedness: .rightHanded, cameraView: .downTheLine,
                                             policy: QualityPolicy(rejectMultiplePeople: false))
        let m = lenient.metrics(for: Self.frame(people: 2), address: nil)
        XCTAssertNil(m.quality.blockingReason)
        XCTAssertNotNil(m.outcome(.elbowInteriorAngle, .left).value)
    }

    func testFrameQualityReportsVisibleShareAndWorldData() {
        var vis: [PoseJoint: Double] = [:]
        for j in PoseJoint.allCases.prefix(11) { vis[j] = 0.1 }
        let q = FrameQuality.evaluate(frame: Self.frame(visibility: vis), policy: .default)
        XCTAssertEqual(q.visibleLandmarkFraction, 22.0 / 33.0, accuracy: 1e-12)
        XCTAssertTrue(q.hasWorldLandmarks)
        XCTAssertEqual(q.detectedPersonCount, 1)
        XCTAssertFalse(FrameQuality.evaluate(frame: Self.frame(world: false), policy: .default).hasWorldLandmarks)

        let unscored = PoseFrame(timestampSeconds: 0, imageLandmarks: Self.body().map { Landmark(position: $0) },
                                 worldLandmarks: nil, detectedPersonCount: 1)
        XCTAssertEqual(FrameQuality.evaluate(frame: unscored, policy: .default).visibleLandmarkFraction, 1)
    }

    // MARK: - Group 2

    func testRotationsNeedAnAddressReference() {
        let m = calculator.metrics(for: Self.frame(), address: nil)
        for id in [MetricID.shoulderLineRotation, .hipLineRotation, .shoulderHipSeparation] {
            XCTAssertEqual(m.outcome(id), .unavailable(.addressReferenceMissing))
        }
    }

    func testRotationsNeedWorldLandmarksEvenInImageSpace() throws {
        let address = try XCTUnwrap(AddressReference(frame: Self.frame(), space: .worldEstimate3D))
        let image = SwingMetricsCalculator(handedness: .rightHanded, cameraView: .downTheLine, space: .imagePlane2D)
        let m = image.metrics(for: Self.frame(world: false), address: address)
        XCTAssertEqual(m.outcome(.shoulderLineRotation), .unavailable(.worldLandmarksMissing))
        XCTAssertEqual(m.outcome(.shoulderHipSeparation), .unavailable(.worldLandmarksMissing))
    }

    func testAddressFrameIsZeroRotation() throws {
        let address = try XCTUnwrap(AddressReference(frame: Self.frame(), space: .worldEstimate3D))
        let m = calculator.metrics(for: Self.frame(), address: address)
        XCTAssertEqual(value(m, .shoulderLineRotation), 0, accuracy: 1e-9)
        XCTAssertEqual(value(m, .hipLineRotation), 0, accuracy: 1e-9)
        XCTAssertEqual(value(m, .shoulderHipSeparation), 0, accuracy: 1e-9)
    }

    func testTurnFromAddressAndSeparation() throws {
        let address = try XCTUnwrap(AddressReference(frame: Self.frame(), space: .worldEstimate3D))
        for (s, h) in [(30.0, 10.0), (-75.0, -40.0), (95.0, 45.0)] {
            let turned = Self.frame(Self.rotatedAboutUp(Self.body(), shoulders: s, hips: h), t: 1)
            let m = calculator.metrics(for: turned, address: address)
            XCTAssertEqual(value(m, .shoulderLineRotation), s, accuracy: 1e-6)
            XCTAssertEqual(value(m, .hipLineRotation), h, accuracy: 1e-6)
            XCTAssertEqual(value(m, .shoulderHipSeparation), s - h, accuracy: 1e-6)
        }
    }

    func testSeparationTakesTheReasonOfTheMissingLine() throws {
        let address = try XCTUnwrap(AddressReference(frame: Self.frame(), space: .worldEstimate3D))
        let m = calculator.metrics(for: Self.frame(visibility: [.leftHip: 0.1]), address: address)
        XCTAssertNotNil(m.outcome(.shoulderLineRotation).value)
        XCTAssertEqual(m.outcome(.hipLineRotation), .unavailable(.lowVisibility))
        XCTAssertEqual(m.outcome(.shoulderHipSeparation), .unavailable(.lowVisibility))
    }

    func testAddressReferenceNeedsTheTrunk() {
        let short = Array(Self.body().prefix(PoseJoint.leftHip.rawValue))
        XCTAssertNil(AddressReference(frame: Self.frame(short), space: .worldEstimate3D))
        XCTAssertNil(AddressReference(frame: Self.frame(world: false), space: .worldEstimate3D))
        XCTAssertNotNil(AddressReference(frame: Self.frame(world: false), space: .imagePlane2D))
    }

    // MARK: - Wrist paths

    func testBodyReferencedWristIgnoresWherePersonStandsButImagePathDoesNot() {
        let base = calculator.metrics(for: Self.frame(), address: nil)
        let moved = calculator.metrics(for: Self.frame(Self.body().map { $0 * 2 + Vector3(0.3, 0.1, -0.5) }), address: nil)
        for side in BodySide.allCases {
            let a = base.wristBodyReferenced[side]!, b = moved.wristBodyReferenced[side]!
            XCTAssertEqual(a.x, b.x, accuracy: 1e-9)
            XCTAssertEqual(a.y, b.y, accuracy: 1e-9)
            XCTAssertEqual(a.z, b.z, accuracy: 1e-9)
            XCTAssertNotEqual(base.wristImagePath[side], moved.wristImagePath[side])
        }
    }

    func testBilateralMetricsAreKeyedWithoutSide() {
        XCTAssertEqual(MetricID.allCases.filter(MetricCatalog.isBilateral),
                       [.betweenUpperArmsAngle, .shoulderLineRotation, .hipLineRotation, .shoulderHipSeparation])
        let m = calculator.metrics(for: Self.frame(), address: nil)
        XCTAssertNil(m.outcomes[MetricKey(.betweenUpperArmsAngle, .left)])
        XCTAssertNil(m.outcomes[MetricKey(.elbowInteriorAngle, nil)])
    }
}
