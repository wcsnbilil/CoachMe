import XCTest
import AVFoundation
import SwiftUI
import AICoach
import AppPolicy
import Beta
import Model
import Avatar
@testable import CoachMe

/// Beta build acceptance: AI and the other metrics cannot be reached, nothing
/// goes to the network, and the export carries every field.
@MainActor
final class BetaModeAppTests: XCTestCase {

    // MARK: AI and other metrics are not reachable

    func testBetaBuildShowsTheBetaRoot() {
        XCTAssertEqual(AppRoot.choose(betaMode: true), .beta)
        XCTAssertEqual(AppRoot.choose(betaMode: false), .fullCoach)
        XCTAssertEqual(BetaMode.parse("YES"), true)
        XCTAssertEqual(BetaMode.parse("NO"), false)
        XCTAssertEqual(BetaMode.parse(true), true)
        // The shipped Info.plist turns the beta on.
        XCTAssertEqual(BetaMode.parse(Bundle.main.object(forInfoDictionaryKey: BetaMode.defaultsKey) as Any), true)
    }

    func testEveryBetaScreenIsABetaSurface() {
        let routes: [BetaRoute] = [.guide, .result(UUID()), .replay3D(UUID())]
        let features = routes.map(\.feature) + BetaRoute.rootFeatures + BetaRoute.resultFeatures
        for f in features {
            XCTAssertTrue(f.isBetaSurface, "\(f) 不应出现在内测版")
            XCTAssertFalse(f.usesNetwork)
        }
        let blocked: [AppFeature] = [.aiCoachChat, .aiSettings, .jointAngleMetrics, .angleCurve, .coachRules, .keyframeWorkbench,
                                     .avatar3D, .skeletonPlayback]
        XCTAssertTrue(Set(features).isDisjoint(with: blocked))
    }

    /// From one camera the 3D replay stays at the filming angle: no rotation, no view presets.
    /// Only a figure measured from two cameras may be turned.
    @MainActor
    func testBeta3DReplayTurnsOnlyWhenMeasuredFromTwoCameras() {
        XCTAssertEqual(BetaRoute.replay3D(UUID()).feature, .avatarReplay)
        let scene = BetaReplay3DView.scene(frame: nil)
        XCTAssertFalse(scene.orbit, "单机位的 3D 回放不能拖动换视角")
        XCTAssertEqual(scene.angle, 0, "单机位的 3D 回放只用原机位")
        XCTAssertNil(scene.figure)
        let turnable = BetaReplay3DView.turnable(figure: TwoViewFigure(timestampSeconds: 0, joints: []))
        XCTAssertTrue(turnable.orbit)
        XCTAssertNil(turnable.frame, "可旋转的小人不用单机位的深度估计")
        XCTAssertNotNil(turnable.figure)
    }

    /// One video is enough for a figure that can be turned, once all seven phases are known; it opens at the filming angle.
    @MainActor
    func testOneVideoWithAllPhasesGivesAFigureThatOpensAtTheFilmingAngle() async throws {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "swing3s", withExtension: "mp4"))
        let asset = AVURLAsset(url: url)
        let analyzer = SwingAnalyzer(detector: MediaPipePoseDetector(), phaseDetector: SwingNetPhaseDetector())
        let frames = try await analyzer.analyse(asset: asset, timeRange: nil) { _ in }
        let size = try await BetaAnalysisRunner.presentedSize(asset)
        let start = try XCTUnwrap(frames.first).timestampSeconds, end = try XCTUnwrap(frames.last).timestampSeconds
        let phases = SwingPhase.allCases.enumerated().map {
            Keyframe(phase: $1, timestampSeconds: start + (end - start) * Double($0) / Double(SwingPhase.allCases.count - 1))
        }
        let filmed = TwoViewReplay.Filmed(frames: frames, keyframes: phases, aspect: size.width / size.height)
        let learned = try XCTUnwrap(TwoViewReplay.learned(filmed, camera: .downTheLine, handedness: .rightHanded))
        XCTAssertGreaterThan(learned.figures.count, 10)
        XCTAssertEqual(abs(learned.cameraYaw), .pi / 2, accuracy: 1e-9)
        let scene = BetaReplay3DView.turnable(figure: learned.figures[0], yaw: learned.cameraYaw)
        XCTAssertTrue(scene.orbit)
        XCTAssertEqual(scene.angle, learned.cameraYaw)
        XCTAssertNil(TwoViewReplay.learned(TwoViewReplay.Filmed(frames: frames, keyframes: Array(phases.dropLast()), aspect: filmed.aspect),
                                           camera: .downTheLine, handedness: .rightHanded))
    }

    @MainActor
    func testFaceOnAndDownTheLineSwingsAreLinedUpAtTheirSharedPhases() throws {
        func filmed(faceOn: Bool, phases: [(SwingPhase, Double)]) -> TwoViewReplay.Filmed {
            var points = Array(repeating: Vector3(0, 1.6, 0.1), count: 33)
            for (joint, p) in GolfAvatarPose.rest { points[joint.rawValue] = p }
            for (heel, toe, x) in [(PoseJoint.leftHeel, PoseJoint.leftFootIndex, 0.23), (.rightHeel, .rightFootIndex, -0.23)] {
                points[heel.rawValue] = Vector3(x, 0, -0.05)
                points[toe.rawValue] = Vector3(x, 0, 0.15)
            }
            let aspect = faceOn ? 16.0 / 9 : 9.0 / 16
            let frames: [PoseFrame] = (0..<60).map { i in
                let lift = 0.3 * sin(Double(i) / 59 * .pi)
                var image: [Landmark] = [], world: [Landmark] = []
                for (j, p) in points.enumerated() {
                    let y = j == PoseJoint.leftWrist.rawValue ? p.y + lift : p.y
                    let right = faceOn ? p.x : p.z
                    image.append(Landmark(0.5 + right * 0.4 / aspect, 0.9 - y * 0.4, 0, visibility: 1, presence: 1))
                    world.append(Landmark(right, -y, 0, visibility: 1, presence: 1))
                }
                return PoseFrame(timestampSeconds: Double(i) / 30, imageLandmarks: image, worldLandmarks: world, detectedPersonCount: 1)
            }
            return TwoViewReplay.Filmed(frames: frames, keyframes: phases.map { Keyframe(phase: $0.0, timestampSeconds: $0.1) },
                                        aspect: aspect)
        }
        let line = filmed(faceOn: false, phases: [(.address, 0.2), (.top, 1.0), (.impact, 1.4), (.finish, 1.9)])
        let face = filmed(faceOn: true, phases: [(.address, 0.1), (.takeaway, 0.4), (.top, 1.0), (.impact, 1.5)])
        let figures = try XCTUnwrap(TwoViewReplay.fuse(faceOn: face, downTheLine: line))
        XCTAssertEqual(try XCTUnwrap(figures.first).timestampSeconds, 0.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(figures.last).timestampSeconds, 1.4, accuracy: 1e-9)
        let hips = figures[0].joints[PoseJoint.leftHip.rawValue]
        XCTAssertEqual(hips.x, 0.15, accuracy: 0.01)
        XCTAssertEqual(hips.y, 0.96, accuracy: 0.01)
        XCTAssertGreaterThan(figures[0].joints[PoseJoint.leftFootIndex.rawValue].z, figures[0].joints[PoseJoint.leftHeel.rawValue].z)
        let noShared = filmed(faceOn: true, phases: [(.takeaway, 0.4)])
        XCTAssertNil(TwoViewReplay.fuse(faceOn: noShared, downTheLine: line))
    }

    // MARK: Zero network requests (URLProtocol interception)

    final class CountingProtocol: URLProtocol {
        static var count = 0
        override class func canInit(with request: URLRequest) -> Bool { count += 1; return true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)) }
        override func stopLoading() {}
    }

    private func fetch() async -> Error? {
        do { _ = try await URLSession.shared.data(from: URL(string: "https://example.com/coachme-probe")!); return nil }
        catch { return error }
    }

    func testBetaModeBlocksRequestsBeforeTheyReachTheNetworkLayer() async {
        URLProtocol.registerClass(CountingProtocol.self)
        defer { URLProtocol.unregisterClass(CountingProtocol.self) }

        CountingProtocol.count = 0
        _ = await fetch()
        XCTAssertGreaterThan(CountingProtocol.count, 0, "对照组：拦截器应能看到请求")

        BetaMode.enforceOffline()
        defer { BetaMode.liftOffline() }
        CountingProtocol.count = 0
        let error = await fetch()
        XCTAssertNotNil(error)
        XCTAssertEqual(CountingProtocol.count, 0, "内测模式下请求不应到达网络层")

        // The AI coach service is refused too, whatever session it would use.
        var c = LLMConfiguration(); c.provider = .deepSeek; c.baseURL = LLMProvider.deepSeek.baseURL; c.model = "m"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CountingProtocol.self]
        let service = LLMChatService(configuration: c, apiKey: "k", session: URLSession(configuration: config))
        let ctx = SwingAnalysisContext(swingID: UUID(), analysisVersion: 1, handedness: .rightHanded, club: .iron,
            cameraView: .downTheLine, markedPhases: [], selectedPhase: nil, selectedTimestampSeconds: 0, readings: [],
            quality: .init(framesAnalysed: 1, framesWithNoPerson: 0, framesWithMultiplePeople: 0,
                           metricsUnavailable: [], statedLimitationsZH: []), comparison: nil)
        do {
            for try await _ in service.send(message: ChatMessage(role: .user, content: "hi"),
                                            conversation: Conversation(swingID: UUID()), context: ctx, options: .init()) {}
            XCTFail("内测模式下 AI 请求应被拒绝")
        } catch {}
        XCTAssertEqual(CountingProtocol.count, 0)
    }

    /// The beta analysis itself (decode → pose → path) never touches the network.
    func testBetaAnalysisPipelineMakesNoRequests() async throws {
        URLProtocol.registerClass(CountingProtocol.self)
        defer { URLProtocol.unregisterClass(CountingProtocol.self) }
        CountingProtocol.count = 0

        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "swing3s", withExtension: "mp4"))
        let asset = AVURLAsset(url: url)
        let analyzer = SwingAnalyzer(detector: MediaPipePoseDetector(), phaseDetector: SwingNetPhaseDetector())
        let frames = try await analyzer.analyse(asset: asset, timeRange: nil) { _ in }
        let keyframes = await analyzer.keyframes
        let size = try await BetaAnalysisRunner.presentedSize(asset)
        let evidence = BetaAnalysisRunner.pathEvidence(frames: frames, keyframes: keyframes,
                                                       imageWidth: size.width, imageHeight: size.height)
        XCTAssertGreaterThan(frames.count, 10)
        _ = evidence
        // Test-log fields come from the same asset.
        let info = try await BetaAnalysisRunner.videoInfo(asset)
        XCTAssertGreaterThan(info.durationSeconds, 1)
        XCTAssertGreaterThan(info.width, 0)
        XCTAssertGreaterThan(info.height, 0)
        XCTAssertGreaterThan(info.frameRate, 1)
        XCTAssertFalse(info.codec.isEmpty)
        XCTAssertNotEqual(info.codec, "unknown")
        XCTAssertFalse(BetaMode.deviceModel.isEmpty)
        print("FIXTURE_VIDEO \(info) device=\(BetaMode.deviceModel)")
        XCTAssertEqual(CountingProtocol.count, 0, "本机分析不应发出网络请求")
    }

    // MARK: Export

    func testExportFileHasEveryField() throws {
        let records = [
            BetaRecord(appVersion: BetaMode.appVersion, build: BetaMode.build, verdict: .withinProRange,
                       refusal: nil, offset: -0.1, swingID: UUID(), evidence: nil),
            BetaRecord(appVersion: BetaMode.appVersion, build: BetaMode.build, verdict: .cannotJudge,
                       refusal: .wristsNotVisible, offset: nil, swingID: UUID(), evidence: nil),
        ]
        let url = try XCTUnwrap(BetaRootView.writeExport(records))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(root["appVersion"] as? String, BetaMode.appVersion)
        XCTAssertEqual(root["build"] as? String, BetaMode.build)
        let entries = try XCTUnwrap(root["records"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        for e in entries { XCTAssertEqual(Set(e.keys), Set(BetaExport.requiredEntryKeys)) }
        XCTAssertNotEqual(BetaMode.appVersion, "?")
        XCTAssertNotEqual(BetaMode.build, "?")
    }
}
