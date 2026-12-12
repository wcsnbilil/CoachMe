import XCTest
@testable import Model
@testable import Avatar

/// Same cases as `python3 tools/avatar/fuse.py selftest`: a known body filmed by two ideal cameras comes back exactly.
final class TwoViewFigureTests: XCTestCase {
    static let count = 40
    static let faceEvents: [Double] = [0, 13, 26, 39]
    static let lineEvents: [Double] = [0, 26, 52, 78]

    static let body: [Vector3] = (0..<33).map { j in
        let k = Double(j)
        var p = Vector3(sin(k * 1.7) * 0.3, 1.0 + cos(k * 2.3) * 0.3, sin(k * 0.9 + 1) * 0.3)
        if j == 29 || j == 30 { p.z -= 0.4 }
        if j == 31 || j == 32 { p.z += 0.4 }
        if j >= 27 { p.y = 0.05 }
        if j == 11 || j == 12 { p.y = 1.4 }
        return p
    }

    /// The body turning steadily; `step` is a frame number of the face-on swing and may fall between frames.
    static func truth(_ step: Double) -> [Vector3] {
        let low = min(Double(count - 2), max(0, step.rounded(.down)))
        let w = step - low
        func turned(_ frame: Double) -> [Vector3] {
            let a = 1.2 * frame / Double(count - 1)
            return body.map { Vector3($0.x * cos(a) + $0.z * sin(a), $0.y, -$0.x * sin(a) + $0.z * cos(a)) }
        }
        return zip(turned(low), turned(low + 1)).map { $0 + ($1 - $0) * w }
    }

    /// An ideal camera. Face-on looks along -z; down the line looks along the x axis, from either side (`flip`).
    /// `compress` is how badly the model's own depth guess is off.
    static func film(_ points: [Vector3], time: Double, faceOn: Bool, flip: Double = 1, scale: Double, centre: Double,
                     aspect: Double, compress: Double) -> PoseFrame {
        var image: [Landmark] = [], world: [Landmark] = []
        for p in points {
            let right = faceOn ? p.x : flip * p.z
            let towards = faceOn ? p.z : -flip * p.x
            image.append(Landmark(centre + right * scale / aspect, 0.9 - p.y * scale, 0, visibility: 1, presence: 1))
            world.append(Landmark(right, -p.y, -towards * compress, visibility: 1, presence: 1))
        }
        return PoseFrame(timestampSeconds: time, imageLandmarks: image, worldLandmarks: world, detectedPersonCount: 1)
    }

    static func faceSwing() -> TwoViewSwing {
        let frames = (0..<count).map {
            film(truth(Double($0)), time: Double($0), faceOn: true, scale: 0.42, centre: 0.45, aspect: 16.0 / 9, compress: 0.5)
        }
        return TwoViewSwing(frames: frames, aspect: 16.0 / 9, phaseSeconds: faceEvents)
    }

    /// The same motion at half speed, so the two videos only agree at the phases.
    static func lineSwing(flip: Double) -> TwoViewSwing {
        let frames: [PoseFrame] = (0..<(2 * count - 1)).map { i in
            film(truth(Double(i) / 2), time: Double(i), faceOn: false, flip: flip, scale: 0.3, centre: 0.6,
                 aspect: 9.0 / 16, compress: 0.3)
        }
        return TwoViewSwing(frames: frames, aspect: 9.0 / 16, phaseSeconds: lineEvents)
    }

    static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func hips(_ points: [Vector3]) -> Vector3 { (points[PoseJoint.leftHip.rawValue] + points[PoseJoint.rightHip.rawValue]) / 2 }

    private func check(_ figures: [TwoViewFigure], steps: [Double], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(figures.count, steps.count, file: file, line: line)
        let originX = Self.median((0..<Self.count).map { Self.hips(Self.truth(Double($0))).x })
        let originZ = Self.median(steps.map { Self.hips(Self.truth($0)).z })
        for (figure, step) in zip(figures, steps) {
            let expected = Self.truth(step)
            XCTAssertEqual(figure.joints.count, 33, file: file, line: line)
            for j in 0..<min(33, figure.joints.count) {
                XCTAssertEqual(figure.joints[j].x, expected[j].x - originX, accuracy: 1e-9, "x \(j) at \(step)", file: file, line: line)
                XCTAssertEqual(figure.joints[j].y, expected[j].y - 0.05, accuracy: 1e-9, "y \(j) at \(step)", file: file, line: line)
                XCTAssertEqual(figure.joints[j].z, expected[j].z - originZ, accuracy: 1e-9, "z \(j) at \(step)", file: file, line: line)
            }
        }
    }

    func testTwoIdealCamerasGiveBackTheBodyOnEitherTimelineFromEitherSide() throws {
        for flip in [1.0, -1.0] {
            let face = Self.faceSwing(), line = Self.lineSwing(flip: flip)
            let onFace = try XCTUnwrap(TwoViewFigure.fuse(faceOn: face, downTheLine: line, timeline: .faceOn, steadyLimbs: false))
            XCTAssertEqual(onFace.map(\.timestampSeconds), (0..<Self.count).map { Double($0) })
            check(onFace, steps: (0..<Self.count).map { Double($0) })
            let onLine = try XCTUnwrap(TwoViewFigure.fuse(faceOn: face, downTheLine: line, steadyLimbs: false))
            XCTAssertEqual(onLine.map(\.timestampSeconds), (0..<(2 * Self.count - 1)).map { Double($0) })
            check(onLine, steps: (0..<(2 * Self.count - 1)).map { Double($0) / 2 })
            let steadied = try XCTUnwrap(TwoViewFigure.fuse(faceOn: face, downTheLine: line, timeline: .faceOn))
            check(steadied, steps: (0..<Self.count).map { Double($0) })
        }
    }

    func testLimbsKeepOneLengthWithoutMovingInThePictureOrFlippingDepth() {
        let rigid = (0..<Self.count).map { Self.truth(Double($0)) }
        for (was, now) in zip(rigid, TwoViewFigure.steadied(rigid)) {
            for j in 0..<33 { XCTAssertEqual(now[j].z, was[j].z, accuracy: 1e-9) }
        }
        let wrist = PoseJoint.leftWrist.rawValue, elbow = PoseJoint.leftElbow.rawValue
        var bent = rigid
        for f in bent.indices {
            for joint in [PoseJoint.leftWrist, .leftPinky, .leftIndex, .leftThumb] { bent[f][joint.rawValue].z += 0.08 * sin(Double(f) / 6) }
        }
        let held = TwoViewFigure.steadied(bent)
        func spread(_ frames: [[Vector3]]) -> Double {
            let lengths = frames.map { ($0[wrist] - $0[elbow]).length }
            let mean = lengths.reduce(0, +) / Double(lengths.count)
            return (lengths.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(lengths.count)).squareRoot()
        }
        XCTAssertLessThan(spread(held), 0.5 * spread(bent))
        for (was, now) in zip(bent, held) {
            for j in 0..<33 {
                XCTAssertEqual(now[j].x, was[j].x)
                XCTAssertEqual(now[j].y, was[j].y)
            }
            XCTAssertGreaterThanOrEqual((now[wrist].z - now[elbow].z) * (was[wrist].z - was[elbow].z), 0)
        }
    }

    func testOnlyThePartBetweenTheFirstAndLastPhaseIsUsed() throws {
        let face = Self.faceSwing()
        let line = TwoViewSwing(frames: Self.lineSwing(flip: 1).frames, aspect: 9.0 / 16, phaseSeconds: [10, 26, 52, 70])
        let figures = try XCTUnwrap(TwoViewFigure.fuse(faceOn: face, downTheLine: line))
        XCTAssertEqual(figures.first?.timestampSeconds, 10)
        XCTAssertEqual(figures.last?.timestampSeconds, 70)
    }

    func testSwingsThatCannotBeMatchedGiveNothing() {
        let face = Self.faceSwing(), line = Self.lineSwing(flip: 1)
        func with(_ phases: [Double]) -> TwoViewSwing { TwoViewSwing(frames: line.frames, aspect: line.aspect, phaseSeconds: phases) }
        XCTAssertNil(TwoViewFigure.fuse(faceOn: face, downTheLine: with([0, 26, 52])))
        XCTAssertNil(TwoViewFigure.fuse(faceOn: face, downTheLine: with([0, 52, 26, 78])))
        XCTAssertNil(TwoViewFigure.fuse(faceOn: face, downTheLine: with([0, 26, .nan, 78])))
        XCTAssertNil(TwoViewFigure.fuse(faceOn: TwoViewSwing(frames: [], aspect: 1, phaseSeconds: Self.faceEvents), downTheLine: line))
        XCTAssertNil(TwoViewFigure.fuse(faceOn: TwoViewSwing(frames: face.frames, aspect: face.aspect, phaseSeconds: [5]),
                                        downTheLine: with([5])))
    }

    func testTheDrawnFigureStandsOnTheMeasuredJoints() throws {
        let figures = try XCTUnwrap(TwoViewFigure.fuse(faceOn: Self.realistic(faceOn: true), downTheLine: Self.realistic(faceOn: false)))
        for figure in figures {
            let pose = GolfAvatarPose(figure: figure)
            XCTAssertTrue(pose.hasObservation)
            XCTAssertTrue(pose.estimated.isSubset(of: [.leftElbow, .leftWrist, .rightElbow, .rightWrist]))
            XCTAssertEqual(pose.bones.count, 15)
            for joint in GolfAvatarPose.rest.keys where !pose.estimated.contains(joint) { XCTAssertEqual(pose.joints[joint], figure.joints[joint.rawValue]) }
            XCTAssertLessThanOrEqual((pose.joints[.leftWrist]! - pose.joints[.rightWrist]!).length, GolfGrip.widest + 1e-9)
            let chest = pose.bones.first { $0.name == "spine" }!
            XCTAssertEqual(chest.lengthScale, 1, accuracy: 0.02)
        }
        XCTAssertEqual(GolfAvatarPose(figure: nil).joints, GolfAvatarPose(frame: nil).joints)
        XCTAssertEqual(GolfAvatarPose(figure: TwoViewFigure(timestampSeconds: 0, joints: [])).joints, GolfAvatarPose(frame: nil).joints)
    }

    /// The avatar's own template standing still, filmed by both cameras.
    static func realistic(faceOn: Bool) -> TwoViewSwing {
        var points = Array(repeating: Vector3(0, 1.6, 0.1), count: 33)
        for (joint, p) in GolfAvatarPose.rest { points[joint.rawValue] = p }
        for (heel, toe, x) in [(PoseJoint.leftHeel, PoseJoint.leftFootIndex, 0.23), (.rightHeel, .rightFootIndex, -0.23)] {
            points[heel.rawValue] = Vector3(x, 0, -0.05)
            points[toe.rawValue] = Vector3(x, 0, 0.15)
        }
        let frames = (0..<6).map {
            film(points, time: Double($0), faceOn: faceOn, scale: 0.4, centre: 0.5, aspect: faceOn ? 16.0 / 9 : 9.0 / 16, compress: 0.4)
        }
        return TwoViewSwing(frames: frames, aspect: faceOn ? 16.0 / 9 : 9.0 / 16, phaseSeconds: [0, 5])
    }
}
