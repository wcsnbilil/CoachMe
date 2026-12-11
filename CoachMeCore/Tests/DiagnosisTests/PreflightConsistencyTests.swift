import XCTest
@testable import Model
@testable import Diagnosis
import DiagnosisTestSupport

/// The retake checks may only refuse what the full analysis refuses, for the same reason.
/// Same cases as tools/preflight/test_preflight.py; the GolfDB 400 version is tools/faults/test_golfdb_invariance.py.
final class PreflightConsistencyTests: XCTestCase {
    typealias P = SwingPathAnalyzer.PathPoint

    private func hiding(_ joints: [Int], in s: ([[P]], Int, Int, Int)) -> ([[P]], Int, Int, Int) {
        var lm = s.0
        for f in lm.indices { for j in joints { lm[f][j].visibility = 0 } }
        return (lm, s.1, s.2, s.3)
    }

    private var cases: [String: ([[P]], Int, Int, Int)] {
        ["clean": SyntheticSwing.make(loop: 0.3),
         "lefty": SyntheticSwing.make(loop: -0.3, lefty: true),
         "camera": SyntheticSwing.make(shoulderWidth: 0.9),
         "wrists": hiding([15, 16], in: SyntheticSwing.make(frames: 120)),
         "trunk": hiding([11, 12, 23, 24], in: SyntheticSwing.make())]
    }

    func testEarlyRefusalIsTheFullAnalysisRefusal() {
        for (name, s) in cases {
            let full = SwingPathAnalyzer().analyze(landmarks: s.0, address: s.1, top: s.2, impact: s.3)
            let early = Preflight.earlySetup(landmarks: s.0, address: s.1, top: s.2, impact: s.3)
            if let early {
                XCTAssertEqual(full.refusal, early, name)
            }
        }
        let c = cases
        XCTAssertNil(Preflight.earlySetup(landmarks: c["clean"]!.0, address: c["clean"]!.1, top: c["clean"]!.2, impact: c["clean"]!.3))
        XCTAssertEqual(Preflight.earlySetup(landmarks: c["camera"]!.0, address: c["camera"]!.1, top: c["camera"]!.2,
                                            impact: c["camera"]!.3), .cameraOffAxis)
        XCTAssertEqual(Preflight.earlySetup(landmarks: c["wrists"]!.0, address: c["wrists"]!.1, top: c["wrists"]!.2,
                                            impact: c["wrists"]!.3), .wristsNotVisible)
        XCTAssertEqual(Preflight.earlySetup(landmarks: c["trunk"]!.0, address: c["trunk"]!.1, top: c["trunk"]!.2,
                                            impact: c["trunk"]!.3), .torsoNotVisible)
    }

    func testEarlyCheckOnlyNeedsTheFramesUpToTheTop() {
        for (name, s) in cases {
            let need = Preflight.earlyFrames(address: s.1, top: s.2, impact: s.3)
            XCTAssertGreaterThan(need, s.2)
            XCTAssertEqual(Preflight.earlySetup(landmarks: Array(s.0.prefix(need)), address: s.1, top: s.2, impact: s.3),
                           Preflight.earlySetup(landmarks: s.0, address: s.1, top: s.2, impact: s.3), name)
        }
    }

    func testNoDecisionBeforeThePosePassReachesTheTop() {
        let s = SyntheticSwing.make(shoulderWidth: 0.9)
        XCTAssertNil(Preflight.earlySetup(landmarks: Array(s.0.prefix(s.2)), address: s.1, top: s.2, impact: s.3))
    }

    func testEarlyPhaseOrder() {
        let s = SyntheticSwing.make()
        XCTAssertEqual(Preflight.earlySetup(landmarks: s.0, address: s.2, top: s.2, impact: s.3), .phaseOrder)
        XCTAssertEqual(Preflight.earlySetup(landmarks: s.0, address: s.1, top: s.3, impact: s.3), .phaseOrder)
        XCTAssertEqual(Preflight.earlySetup(landmarks: s.0, address: -1, top: s.2, impact: s.3), .phaseOrder)
    }

    func testQuickCheckOnASwingAgreesWithTheFullAnalysis() {
        for (name, s) in cases {
            let samples = Preflight.sampleIndices(frameCount: s.0.count).map { s.0[$0] }
            let quick = Preflight.quick(samples: samples, duration: 2)
            let full = SwingPathAnalyzer().analyze(landmarks: s.0, address: s.1, top: s.2, impact: s.3)
            if let reason = quick.reason {
                XCTAssertEqual(full.verdict, .cannotJudge, name)
                if let mapped = Preflight.refusal(for: reason) { XCTAssertEqual(full.refusal, mapped, name) }
            }
        }
        let camera = cases["camera"]!
        XCTAssertEqual(Preflight.quick(samples: Preflight.sampleIndices(frameCount: camera.0.count).map { camera.0[$0] },
                                       duration: 2).reason, .camera)
        let clean = cases["clean"]!
        XCTAssertTrue(Preflight.quick(samples: Preflight.sampleIndices(frameCount: clean.0.count).map { clean.0[$0] },
                                      duration: 2).ok)
    }

    func testQuickReasonsMapToTheRefusalsTheUserSees() {
        XCTAssertEqual(Preflight.refusal(for: .camera), .cameraOffAxis)
        XCTAssertEqual(Preflight.refusal(for: .body), .torsoNotVisible)
        XCTAssertNil(Preflight.refusal(for: .person))
        XCTAssertNil(Preflight.refusal(for: .duration))
    }

    func testQuickWidthDoesNotDependOnResolution() throws {
        let s = SyntheticSwing.make(shoulderWidth: 0.3)
        let samples = Preflight.sampleIndices(frameCount: s.0.count).map { s.0[$0] }
        let big = samples.map { $0.map { P(x: $0.x * 3 + 50, y: $0.y * 3 - 20, visibility: $0.visibility) } }
        let a = try XCTUnwrap(Preflight.quick(samples: samples, duration: 2).width)
        let b = try XCTUnwrap(Preflight.quick(samples: big, duration: 2).width)
        XCTAssertEqual(a, b, accuracy: 1e-9)
    }

    func testPosePointsMatchWhatTheAnalyzerUses() {
        let s = SyntheticSwing.make(loop: 0.6)
        let frames = s.0.enumerated().map { i, pts in
            PoseFrame(timestampSeconds: Double(i) / 30,
                      imageLandmarks: pts.map { Landmark($0.x / 720, $0.y / 1280, 0, visibility: $0.visibility) },
                      worldLandmarks: nil, detectedPersonCount: 1)
        }
        let viaPoints = SwingPathAnalyzer().analyze(landmarks: Preflight.points(frames, imageWidth: 720, imageHeight: 1280),
                                                    address: s.1, top: s.2, impact: s.3)
        let viaFrames = SwingPathAnalyzer().analyze(frames: frames, address: Double(s.1) / 30, top: Double(s.2) / 30,
                                                    impact: Double(s.3) / 30, imageWidth: 720, imageHeight: 1280)
        XCTAssertEqual(viaPoints, viaFrames)
    }
}
