import XCTest
@testable import Model
@testable import Avatar

final class SwingPriorTests: XCTestCase {
    static func frames() -> [PoseFrame] {
        let data = SwingPriorCheckData.self
        return data.seconds.indices.map { f in
            let image = (0..<33).map { j in
                Landmark(data.image[(f * 33 + j) * 2], data.image[(f * 33 + j) * 2 + 1], 0, visibility: 1, presence: 1)
            }
            let world = (0..<33).map { j in
                Landmark(data.world[(f * 33 + j) * 3], data.world[(f * 33 + j) * 3 + 1], data.world[(f * 33 + j) * 3 + 2],
                         visibility: 1, presence: 1)
            }
            return PoseFrame(timestampSeconds: data.seconds[f], imageLandmarks: image, worldLandmarks: world, detectedPersonCount: 1)
        }
    }

    /// The same swing through `tools/avatar/prior.py` and through Swift, joint by joint.
    func testSwiftMatchesThePythonReference() throws {
        let data = SwingPriorCheckData.self
        let cases: [(SwingPrior.Camera, Bool)] = [(.downTheLine, false), (.downTheLine, true), (.faceOn, false), (.faceOn, true)]
        for (number, (camera, leftHanded)) in cases.enumerated() {
            let figures = try XCTUnwrap(SwingPrior.figures(frames: Self.frames(), aspect: data.aspect, phaseSeconds: data.phaseSeconds,
                                                           camera: camera, leftHanded: leftHanded))
            let expected = data.expected[number]
            XCTAssertEqual(figures.count * 33 * 3, expected.count)
            for (f, figure) in figures.enumerated() where expected.count == figures.count * 99 {
                for j in 0..<33 {
                    XCTAssertEqual(figure.joints[j].x, expected[(f * 33 + j) * 3], accuracy: 1e-5, "case \(number) frame \(f) joint \(j) x")
                    XCTAssertEqual(figure.joints[j].y, expected[(f * 33 + j) * 3 + 1], accuracy: 1e-5, "case \(number) frame \(f) joint \(j) y")
                    XCTAssertEqual(figure.joints[j].z, expected[(f * 33 + j) * 3 + 2], accuracy: 1e-5, "case \(number) frame \(f) joint \(j) z")
                }
            }
        }
    }

    /// What the camera filmed is never changed: only the direction it cannot see is filled in.
    func testTheFilmedDirectionsStayExactlyAsFilmed() throws {
        let data = SwingPriorCheckData.self
        let frames = Self.frames()
        let fit = try XCTUnwrap(GolfAvatarFit(frames: frames, aspect: data.aspect))
        let line = try XCTUnwrap(SwingPrior.figures(frames: frames, aspect: data.aspect, phaseSeconds: data.phaseSeconds, camera: .downTheLine))
        let face = try XCTUnwrap(SwingPrior.figures(frames: frames, aspect: data.aspect, phaseSeconds: data.phaseSeconds, camera: .faceOn))
        for (f, frame) in frames.enumerated() {
            for joint in GolfAvatarPose.rest.keys {
                let filmed = fit.point(image: frame.imageLandmarks[joint.rawValue].position, depth: 0)
                XCTAssertEqual(abs(line[f].joints[joint.rawValue].z), abs(filmed.x), accuracy: 1e-9)
                XCTAssertEqual(line[f].joints[joint.rawValue].y, filmed.y, accuracy: 1e-9)
                XCTAssertEqual(face[f].joints[joint.rawValue].x, filmed.x, accuracy: 1e-9)
                XCTAssertEqual(face[f].joints[joint.rawValue].y, filmed.y, accuracy: 1e-9)
            }
            XCTAssertTrue(GolfAvatarPose(figure: line[f]).hasObservation)
        }
    }

    /// Near the finish the average has both shoulders at one place; the body must keep its width.
    func testTheBodyNeverGoesFlat() {
        var frames: [[Vector3]] = (0..<20).map { _ in
            (0..<33).map { j in Vector3(Double(j) / 32, 1 - Double(j) / 32, sin(Double(j))) }
        }
        for f in frames.indices {
            frames[f][PoseJoint.rightShoulder.rawValue] = frames[f][PoseJoint.leftShoulder.rawValue] + Vector3(0.3, 0, 0)
            frames[f][PoseJoint.rightHip.rawValue] = frames[f][PoseJoint.leftHip.rawValue] + Vector3(0.3, 0, 0)
        }
        let rest = frames[0]
        for f in 15..<20 {
            frames[f][PoseJoint.rightShoulder.rawValue].x = frames[f][PoseJoint.leftShoulder.rawValue].x
            frames[f][PoseJoint.rightHip.rawValue].x = frames[f][PoseJoint.leftHip.rawValue].x
        }
        let wide = SwingPrior.widened(frames, along: \.x)
        for (a, b) in SwingPrior.across {
            let full = (rest[b.rawValue] - rest[a.rawValue]).length
            for f in wide.indices {
                let between = wide[f][b.rawValue] - wide[f][a.rawValue]
                XCTAssertGreaterThan(between.length, SwingPrior.narrowest * full - 1e-9)
                XCTAssertGreaterThan(between.x, 0, "谁在前面不变")
                XCTAssertEqual(wide[f][b.rawValue].y, frames[f][b.rawValue].y)
                XCTAssertEqual(wide[f][b.rawValue].z, frames[f][b.rawValue].z)
            }
        }
    }

    func testTheTableIsARightHandedSwingSeenFromTheFront() {
        let table = SwingPriorTable.line
        XCTAssertEqual(table.count, (SwingPriorTable.phases - 1) * SwingPriorTable.perSegment + 1)
        XCTAssertEqual(SwingPriorTable.face.count, table.count)
        let column = Dictionary(uniqueKeysWithValues: SwingPriorTable.joints.enumerated().map { ($1, $0) })
        let top = 3 * SwingPriorTable.perSegment
        let wrist = column[PoseJoint.leftWrist.rawValue]!
        XCTAssertLessThan(table[top][wrist], table[0][wrist] - 0.1, "上杆时双手去正面画面的左边")
        XCTAssertGreaterThan(table[0][column[PoseJoint.leftShoulder.rawValue]!], table[0][column[PoseJoint.rightShoulder.rawValue]!])
        XCTAssertGreaterThan(SwingPriorTable.face[0][column[PoseJoint.leftFootIndex.rawValue]!],
                             SwingPriorTable.face[0][column[PoseJoint.leftHeel.rawValue]!])
    }

    func testAVideoWithoutAllPhasesGivesNothing() {
        let data = SwingPriorCheckData.self
        XCTAssertNil(SwingPrior.figures(frames: Self.frames(), aspect: data.aspect, phaseSeconds: [0, 0.6, 1.2], camera: .downTheLine))
        XCTAssertNil(SwingPrior.figures(frames: Self.frames(), aspect: data.aspect, phaseSeconds: [0, 0.2, 0.4, 0.3, 0.8, 1.0, 1.2], camera: .downTheLine))
        XCTAssertNil(SwingPrior.figures(frames: [], aspect: data.aspect, phaseSeconds: data.phaseSeconds, camera: .faceOn))
    }
}
