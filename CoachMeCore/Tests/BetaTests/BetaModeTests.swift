import XCTest
@testable import Model
@testable import Diagnosis
@testable import AICoach
@testable import AppPolicy
@testable import Beta
import DiagnosisTestSupport

final class BetaModeTests: XCTestCase {

    // MARK: Beta surfaces: AI and other metrics are not reachable

    func testBetaModeOnlyExposesBetaSurfaces() {
        let reachable = AppFeature.allCases.filter { $0.isAvailable(betaMode: true) }
        XCTAssertEqual(Set(reachable), [.shootingGuide, .pathReport, .refusalHelp, .recordList, .exportRecords, .settingsVersion,
                                        .avatarReplay])
        for f in [AppFeature.aiCoachChat, .aiSettings, .jointAngleMetrics, .angleCurve, .coachRules, .keyframeWorkbench,
                  .avatar3D, .skeletonPlayback] {
            XCTAssertFalse(f.isAvailable(betaMode: true), "\(f) 在内测模式下不应可达")
            XCTAssertTrue(f.isAvailable(betaMode: false), "\(f) 在完整版应保留")
        }
        XCTAssertTrue(reachable.allSatisfy { !$0.usesNetwork })
    }

    // MARK: Zero network requests

    final class CountingProtocol: URLProtocol {
        static let lock = NSLock()
        static var count = 0
        override class func canInit(with request: URLRequest) -> Bool {
            lock.lock(); count += 1; lock.unlock()
            return true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }

    private func chatContext() -> SwingAnalysisContext {
        SwingAnalysisContext(swingID: UUID(), analysisVersion: 1, handedness: .rightHanded, club: .iron,
            cameraView: .downTheLine, markedPhases: [], selectedPhase: nil, selectedTimestampSeconds: 0,
            readings: [], quality: .init(framesAnalysed: 10, framesWithNoPerson: 0, framesWithMultiplePeople: 0,
            metricsUnavailable: [], statedLimitationsZH: []), comparison: nil)
    }

    private func sendOnce(offline: Bool) async -> (requests: Int, error: Error?) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CountingProtocol.self]
        let session = URLSession(configuration: config)
        var c = LLMConfiguration(); c.provider = .openAI; c.baseURL = LLMProvider.openAI.baseURL; c.model = "m"
        let service = LLMChatService(configuration: c, apiKey: "k", session: session)
        CountingProtocol.lock.lock(); CountingProtocol.count = 0; CountingProtocol.lock.unlock()
        NetworkGate.shared.isOffline = offline
        defer { NetworkGate.shared.isOffline = false }
        var caught: Error?
        do {
            for try await _ in service.send(message: ChatMessage(role: .user, content: "hi"),
                                            conversation: Conversation(swingID: UUID()),
                                            context: chatContext(), options: .init()) {}
        } catch { caught = error }
        CountingProtocol.lock.lock(); defer { CountingProtocol.lock.unlock() }
        return (CountingProtocol.count, caught)
    }

    func testBetaModeMakesZeroNetworkRequests() async {
        // Control: with the gate open the interceptor does see the request,
        // so a zero below means "blocked", not "interceptor not wired".
        let open = await sendOnce(offline: false)
        XCTAssertGreaterThan(open.requests, 0)

        let beta = await sendOnce(offline: true)
        XCTAssertEqual(beta.requests, 0, "内测模式下不应发出任何网络请求")
        XCTAssertNotNil(beta.error)
    }

    func testNetworkGateCheck() {
        let gate = NetworkGate()
        XCTAssertNoThrow(try gate.check())
        gate.isOffline = true
        XCTAssertThrowsError(try gate.check())
    }

    // MARK: Export

    func testExportJSONHasEveryField() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let records = [
            BetaRecord(createdAt: t0, appVersion: "0.1.0", build: "7", verdict: .overTheTop, refusal: nil,
                       offset: 0.3, swingID: UUID(), evidence: nil),
            BetaRecord(createdAt: t0.addingTimeInterval(60), appVersion: "0.1.0", build: "7", verdict: .cannotJudge,
                       refusal: .cameraOffAxis, offset: nil, swingID: UUID(), evidence: nil),
            BetaRecord(createdAt: t0.addingTimeInterval(120), appVersion: "0.1.0", build: "8", verdict: .cannotJudge,
                       refusal: nil, swingNotFound: true, offset: nil, swingID: nil, evidence: nil),
        ]
        let data = try BetaExport(records: records, appVersion: "0.1.0", build: "8", now: t0).jsonData()
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in BetaExport.requiredRootKeys {
            XCTAssertNotNil(root[key], "缺少 \(key)")
        }
        XCTAssertEqual(root["recordCount"] as? Int, 3)
        let entries = try XCTUnwrap(root["records"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 3)
        for e in entries {
            XCTAssertEqual(Set(e.keys), Set(BetaExport.requiredEntryKeys))
        }
        XCTAssertEqual(entries[0]["verdict"] as? String, "overTheTop")
        XCTAssertTrue(entries[0]["refusalReason"] is NSNull)
        XCTAssertEqual(entries[1]["refusalReason"] as? String, "cameraOffAxis")
        XCTAssertEqual(entries[2]["refusalReason"] as? String, "swingNotFound")
        XCTAssertEqual(entries[2]["build"] as? String, "8")
        XCTAssertNotNil(ISO8601DateFormatter().date(from: try XCTUnwrap(entries[0]["time"] as? String)))
        // Nothing about the video or landmarks leaks into the export.
        let text = String(decoding: data, as: UTF8.self)
        for banned in ["swingID", "evidence", "landmark", "videoFilename", "downswing", ".mov", ".mp4"] {
            XCTAssertFalse(text.contains(banned), "导出不应包含 \(banned)")
        }
    }

    func testReplayOpensAreLoggedAndExported() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BetaRecordStore(directory: dir)
        let swing = UUID(), t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try store.append(BetaRecord(createdAt: t0, appVersion: "0.1.0", build: "9", verdict: .withinProRange, refusal: nil,
                                    offset: 0, swingID: swing, evidence: nil))
        try store.append(BetaRecord(createdAt: t0.addingTimeInterval(5), appVersion: "0.1.0", build: "9", verdict: .overTheTop,
                                    refusal: nil, offset: 0.3, swingID: UUID(), evidence: nil))
        try store.logReplayOpen(swingID: swing, at: t0.addingTimeInterval(30))
        try store.logReplayOpen(swingID: swing, at: t0.addingTimeInterval(90))
        try store.logReplayOpen(swingID: UUID(), at: t0)  // unknown swing: ignored
        let records = store.load()
        XCTAssertEqual(records.first { $0.swingID == swing }?.replayOpens?.count, 2)
        let data = try BetaExport(records: records, appVersion: "0.1.0", build: "9", now: t0).jsonData()
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try XCTUnwrap(root["records"] as? [[String: Any]])
        XCTAssertEqual((entries[0]["replay3DOpens"] as? [String])?.count, 2)
        XCTAssertEqual((entries[1]["replay3DOpens"] as? [String])?.count, 0)
        // Records saved before the field existed still load.
        let old = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","createdAt":0,"appVersion":"0.1.0","build":"1","verdict":"withinProRange","swingNotFound":false}]"#
        XCTAssertNoThrow(try JSONDecoder().decode([BetaRecord].self, from: Data(old.utf8)))
    }

    func testUnreadableRecordFileIsMovedAsideNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = BetaRecordStore(directory: dir)
        let unreadable = Data(#"[{"verdict":"fromAFutureBuild"}]"#.utf8)
        try unreadable.write(to: store.fileURL)
        XCTAssertEqual(store.load(), [])
        XCTAssertEqual(try Data(contentsOf: store.fileURL), unreadable)
        try store.append(BetaRecord(appVersion: "0.1.0", build: "1", verdict: .overTheTop, refusal: nil,
                                    offset: 0.3, swingID: nil, evidence: nil))
        XCTAssertEqual(store.load().count, 1)
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("beta_records.unreadable-") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(kept[0])), unreadable)
    }

    func testRecordStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BetaRecordStore(directory: dir)
        XCTAssertEqual(store.load(), [])
        let ev = PathEvidence(verdict: .withinProRange, refusal: nil, offset: 0, side: 1, imageWidth: 720, imageHeight: 1280,
                              downswing: [.init(x: 1, y: 2)], referenceLine: [.init(x: 0, y: 10), .init(x: 5, y: 0)],
                              torsoPixels: 100, evidenceSeconds: 1.2)
        try store.append(BetaRecord(appVersion: "0.1.0", build: "1", verdict: .withinProRange, refusal: nil,
                                    offset: 0, swingID: nil, evidence: ev))
        try store.append(BetaRecord(appVersion: "0.1.0", build: "1", verdict: .cannotJudge, refusal: .downswingGap,
                                    offset: nil, swingID: nil, evidence: nil))
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first?.refusal, .downswingGap, "最新的在前")
        XCTAssertEqual(loaded.last?.evidence, ev)
    }

    // MARK: Strings and refusal guidance

    func testLanguageFollowsSystem() {
        XCTAssertEqual(BetaLanguage.from(preferredLanguages: ["zh-Hans-CN", "en"]), .zh)
        XCTAssertEqual(BetaLanguage.from(preferredLanguages: ["zh-Hant-TW"]), .zh)
        XCTAssertEqual(BetaLanguage.from(preferredLanguages: ["en-US", "zh-Hans"]), .en)
        XCTAssertEqual(BetaLanguage.from(preferredLanguages: ["ja-JP"]), .en)
        XCTAssertEqual(BetaLanguage.from(preferredLanguages: []), .en)
    }

    func testEveryRefusalHasReasonAndRetakeStepsInBothLanguages() {
        let refusals: [SwingPathAnalyzer.Refusal?] = [nil, .phaseOrder, .torsoNotVisible, .cameraOffAxis, .wristsNotVisible,
            .sideUnclear, .backswingTooSmall, .shouldersNotAboveHands, .referenceNearVertical,
            .tooFewDownswingSamples, .trackingJumps, .downswingGap]
        var seen = Set<RefusalGuidance.Category>()
        for r in refusals {
            for lang in BetaLanguage.allCases {
                let g = RefusalGuidance(refusal: r, language: lang)
                XCTAssertFalse(g.reason.isEmpty)
                XCTAssertGreaterThanOrEqual(g.retakeSteps.count, 2)
                seen.insert(g.category)
            }
        }
        XCTAssertEqual(seen, Set(RefusalGuidance.Category.allCases))
        XCTAssertEqual(RefusalGuidance.category(for: .cameraOffAxis), .cameraOffLine)
        XCTAssertEqual(RefusalGuidance.category(for: .downswingGap), .trackingLost)
        XCTAssertEqual(RefusalGuidance.category(for: .wristsNotVisible), .wristsHidden)
        XCTAssertTrue(RefusalGuidance(refusal: .cameraOffAxis, language: .zh).reason.contains("机位偏离目标线"))
        XCTAssertTrue(RefusalGuidance(refusal: .trackingJumps, language: .zh).reason.contains("手部跟踪丢失"))
        XCTAssertTrue(RefusalGuidance(refusal: .wristsNotVisible, language: .zh).reason.contains("手腕可见帧太少"))
    }

    /// The hand path can look clean while the club comes over the top (Niko's clips), so no beta
    /// text may tell the user the swing is fine.
    func testBetaWordingNeverSaysTheSwingIsFine() {
        let banned = ["范围内", "没问题", "正常", "within range", "within the range", "in range", "no problem", "normal", "nothing wrong"]
        for lang in [BetaLanguage.zh, .en] {
            let s = BetaStrings(lang)
            var texts = [s.evidenceNote, s.uncertainty, s.reportTitle]
            for v in [SwingPathAnalyzer.Verdict.withinProRange, .overTheTop, .tooInside, .cannotJudge] {
                texts += [s.verdictTitle(v), s.verdictSummary(v, leftHanded: false),
                          s.verdictSummary(v, leftHanded: true), s.practicePlaceholder(v)]
                // The three soft wordings (near boundary, low tracking, low camera) and every headline they produce.
                for c in [SwingPathAnalyzer.Confidence?.none] + SwingPathAnalyzer.Confidence.allCases.map(Optional.some) {
                    for outside in [true, false] {
                        texts.append(s.headline(v, confidence: c, nearOutside: outside))
                        if let note = s.confidenceNote(c, nearOutside: outside) { texts.append(note) }
                    }
                }
            }
            texts += [s.nearBoundaryTitle(outside: true), s.nearBoundaryTitle(outside: false),
                      s.nearBoundaryNote(outside: true), s.nearBoundaryNote(outside: false),
                      s.lowConfidenceTitle, s.lowTrackingNote, s.lowCameraNote,
                      s.recentTitle, s.thisSwing, s.recentNote(inside: -0.505, outside: 0.148)]
            for text in texts {
                for word in banned {
                    XCTAssertFalse(text.lowercased().contains(word), "\(lang)：「\(text)」含有「\(word)」")
                }
            }
        }
        XCTAssertTrue(BetaStrings(.zh).verdictSummary(.withinProRange, leftHanded: false).contains("看不到球杆的路线"))
    }

    /// Only the hands are tracked (owner's decision 2026-11-23): every title and headline that states a
    /// verdict names the hand path, and none of them claims a club path.
    func testBetaHeadlinesNameTheHandPathNotTheClubPath() {
        for (lang, hand) in [(BetaLanguage.zh, "手部路径"), (.en, "hand path")] {
            let s = BetaStrings(lang)
            var texts = [s.reportTitle, s.nearBoundaryTitle(outside: true), s.nearBoundaryTitle(outside: false)]
            for v in [SwingPathAnalyzer.Verdict.withinProRange, .overTheTop, .tooInside] {
                texts.append(s.verdictTitle(v))
                for c in [SwingPathAnalyzer.Confidence?.none] + SwingPathAnalyzer.Confidence.allCases.map(Optional.some) {
                    for outside in [true, false] { texts.append(s.headline(v, confidence: c, nearOutside: outside)) }
                }
            }
            for text in texts {
                XCTAssertTrue(text.lowercased().contains(hand), "\(lang)：「\(text)」没有写明是手部路径")
                for word in ["杆头路径", "球杆路径", "club path", "clubhead path"] {
                    XCTAssertFalse(text.lowercased().contains(word), "\(lang)：「\(text)」含有「\(word)」")
                }
            }
        }
    }

    func testStringsDifferByLanguageAndAreNonEmpty() {
        let zh = BetaStrings(.zh), en = BetaStrings(.en)
        XCTAssertEqual(zh.guideItems.count, 5)
        XCTAssertEqual(en.guideItems.count, 5)
        XCTAssertNotEqual(zh.uncertainty, en.uncertainty)
        for (z, e) in [(zh.analysisNoFrames, en.analysisNoFrames), (zh.analysisUnsupportedCodec, en.analysisUnsupportedCodec),
                       (zh.analysisFailedDetail, en.analysisFailedDetail)] {
            XCTAssertNotEqual(z, e)
            XCTAssertNil(e.range(of: "\\p{Han}", options: .regularExpression), "英文界面不应出现中文：\(e)")
        }
        for s in [zh, en] {
            XCTAssertFalse(s.replay3D.isEmpty)
            XCTAssertFalse(s.replay3DNote.contains("°"))
        }
        XCTAssertTrue(zh.replay3DNote.contains("不能转视角"))
        for (z, e) in [(zh.replay3DTurnable, en.replay3DTurnable), (zh.replay3DAddFaceOn, en.replay3DAddFaceOn),
                       (zh.replay3DAddFaceOnHint, en.replay3DAddFaceOnHint), (zh.replay3DAdding, en.replay3DAdding),
                       (zh.replay3DAddFailed, en.replay3DAddFailed), (zh.replay3DTurnNote, en.replay3DTurnNote),
                       (zh.replay3DTwoSwings, en.replay3DTwoSwings), (zh.replay3DFront, en.replay3DFront),
                       (zh.replay3DLearned, en.replay3DLearned), (zh.replay3DLearnedNote, en.replay3DLearnedNote),
                       (zh.replay3DFilmedAngle, en.replay3DFilmedAngle)] {
            XCTAssertNotEqual(z, e)
            XCTAssertNil(e.range(of: "\\p{Han}", options: .regularExpression), "英文界面不应出现中文：\(e)")
            XCTAssertFalse(z.contains("°"))
        }
        XCTAssertTrue(zh.replay3DTwoSwings.contains("两次挥杆"))
        XCTAssertTrue(zh.replay3DLearned.contains("不是这一杆的测量结果"))
        XCTAssertEqual(zh.uncertainty, "参照职业球员的路径范围，对业余球手的准确度正在测试中。")
        XCTAssertEqual(zh.pendingCoach, "待教练确认")
        XCTAssertTrue(zh.verdictSummary(.overTheTop, leftHanded: false).contains("还取决于杆面"))
        XCTAssertTrue(zh.verdictSummary(.tooInside, leftHanded: false).contains("常和左曲或推右"))
        for v in [SwingPathAnalyzer.Verdict.withinProRange, .overTheTop, .tooInside, .cannotJudge] {
            XCTAssertEqual(zh.practicePlaceholder(v), PracticeTips.zh[v])
            XCTAssertEqual(en.practicePlaceholder(v), PracticeTips.en[v])
        }
        for v in [SwingPathAnalyzer.Verdict.withinProRange, .overTheTop, .tooInside, .cannotJudge] {
            for s in [zh, en] {
                XCTAssertFalse(s.verdictTitle(v).isEmpty)
                XCTAssertFalse(s.verdictSummary(v, leftHanded: false).isEmpty)
                XCTAssertFalse(s.practicePlaceholder(v).isEmpty)
            }
        }
    }

    // MARK: Evidence geometry

    func testEvidenceBandSurroundsReferenceLine() {
        let s = SyntheticSwing.make(loop: 0.6, frames: 60)
        let r = SwingPathAnalyzer().analyze(landmarks: s.0, address: s.1, top: s.2, impact: s.3)
        XCTAssertEqual(r.verdict, .overTheTop)
        let torso = r.torsoPixels
        XCTAssertEqual(torso ?? 0, 100, accuracy: 15)
        let ev = PathEvidence(result: r, top: s.2, impact: s.3, frameSeconds: (0..<60).map { Double($0) / 30 },
                              imageWidth: 400, imageHeight: 400)
        XCTAssertFalse(ev.downswing.isEmpty)
        XCTAssertEqual(ev.evidenceSeconds ?? -1, Double((s.2 + s.3) / 2) / 30, accuracy: 1e-9)
        let band = ev.rangeBand()
        XCTAssertNotNil(band)
        if let band, let y = band.inside.first?.y, let x = ev.referenceX(atY: y) {
            // Right-handed: ball side is +x, so the outside edge sits right of the line.
            XCTAssertGreaterThan(band.outside[0].x, x)
            XCTAssertLessThan(band.inside[0].x, x)
        }
        XCTAssertNil(PathEvidence.swingNotFound(imageWidth: 1, imageHeight: 1).rangeBand())
    }

    // MARK: Log schema 2 (video, timing, device), 3 (swings found / chosen), 4 (preflight)

    func testExportCarriesVideoTimingRefusalAndDevice() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let video = VideoInfo(durationSeconds: 3.2104, width: 1080, height: 1920, frameRate: 239.87, codec: "HEVC")
        let rec = BetaRecord(createdAt: t0, appVersion: "0.1.0", build: "9", verdict: .cannotJudge,
                             refusal: .downswingGap, offset: nil, swingID: UUID(), evidence: nil,
                             video: video, analysisMilliseconds: 8421, deviceModel: "iPhone15,2",
                             swingsFound: 4, swingChosen: 4, preflight: "early:cameraOffAxis", preflightMilliseconds: 3100)
        let data = try BetaExport(records: [rec], appVersion: "0.1.0", build: "9", deviceModel: "iPhone15,2", now: t0).jsonData()
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(root.keys), Set(BetaExport.requiredRootKeys))
        XCTAssertEqual(root["schema"] as? Int, 6)
        XCTAssertEqual(root["deviceModel"] as? String, "iPhone15,2")
        let e = try XCTUnwrap((root["records"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(e.keys), Set(BetaExport.requiredEntryKeys))
        XCTAssertEqual(e["videoDurationSeconds"] as? Double, 3.21)
        XCTAssertEqual(e["videoWidth"] as? Int, 1080)
        XCTAssertEqual(e["videoHeight"] as? Int, 1920)
        XCTAssertEqual(e["videoFrameRate"] as? Double, 239.87)
        XCTAssertEqual(e["videoCodec"] as? String, "HEVC")
        XCTAssertEqual(e["videoOrientation"] as? String, "portrait")
        XCTAssertEqual(e["analysisMs"] as? Int, 8421)
        XCTAssertEqual(e["swingsFound"] as? Int, 4)
        XCTAssertEqual(e["swingChosen"] as? Int, 4)
        XCTAssertEqual(e["preflight"] as? String, "early:cameraOffAxis")
        XCTAssertEqual(e["preflightMs"] as? Int, 3100)
        XCTAssertEqual(e["refusalReason"] as? String, "downswingGap")
        XCTAssertEqual(e["refusalCategory"] as? String, "trackingLost")
        XCTAssertEqual(e["deviceModel"] as? String, "iPhone15,2")
        XCTAssertEqual(e["appVersion"] as? String, "0.1.0")
        XCTAssertEqual(e["build"] as? String, "9")
    }

    func testJudgedRecordHasNoRefusalCategory() {
        let r = BetaRecord(appVersion: "0.1.0", build: "1", verdict: .overTheTop, refusal: nil, offset: 0.3,
                           swingID: nil, evidence: nil)
        XCTAssertNil(r.refusalCategory)
        let n = BetaRecord(appVersion: "0.1.0", build: "1", verdict: .cannotJudge, refusal: nil, swingNotFound: true,
                           offset: nil, swingID: nil, evidence: nil)
        XCTAssertEqual(n.refusalCategory, "swingNotFound")
        XCTAssertEqual(n.refusalCode, "swingNotFound")
    }

    /// A records file written by build 0.1.0 (schema 1, before these fields) still loads and exports.
    func testOldRecordsFileStillLoadsAndExports() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacy = """
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","createdAt":784111777.5,"appVersion":"0.1.0","build":"1",
          "verdict":"withinProRange","swingNotFound":false,"offset":-0.12},
         {"id":"7F9619FF-8B86-D011-B42D-00C04FC964FF","createdAt":784111800.25,"appVersion":"0.1.0","build":"1",
          "verdict":"cannotJudge","refusal":"cameraOffAxis","swingNotFound":false}]
        """
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("beta_records.json"))
        let loaded = BetaRecordStore(directory: dir).load()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertNil(loaded[0].video)
        XCTAssertNil(loaded[0].analysisMilliseconds)
        let data = try BetaExport(records: loaded, appVersion: "0.2.0", build: "2").jsonData()
        let entries = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["records"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        for e in entries {
            XCTAssertEqual(Set(e.keys), Set(BetaExport.requiredEntryKeys))
            XCTAssertTrue(e["videoCodec"] is NSNull)
            XCTAssertTrue(e["analysisMs"] is NSNull)
            XCTAssertTrue(e["swingsFound"] is NSNull)
            XCTAssertTrue(e["preflight"] is NSNull)
            XCTAssertTrue(e["deviceModel"] is NSNull)
        }
        XCTAssertEqual(entries[1]["refusalCategory"] as? String, "cameraOffLine")
    }

    // MARK: Soft wording (schema 5 confidence)

    func testExportCarriesConfidenceOnlyForJudgedRecords() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var records: [BetaRecord] = SwingPathAnalyzer.Confidence.allCases.enumerated().map { i, c in
            BetaRecord(createdAt: t0.addingTimeInterval(Double(i)), appVersion: "0.1.0", build: "9", verdict: .withinProRange,
                       refusal: nil, offset: -0.1, swingID: nil, evidence: nil, confidence: c)
        }
        records.append(BetaRecord(createdAt: t0.addingTimeInterval(10), appVersion: "0.1.0", build: "9", verdict: .cannotJudge,
                                  refusal: .downswingGap, offset: nil, swingID: nil, evidence: nil, confidence: .lowTracking))
        records.append(BetaRecord(createdAt: t0.addingTimeInterval(11), appVersion: "0.1.0", build: "9", verdict: .overTheTop,
                                  refusal: nil, offset: 0.3, swingID: nil, evidence: nil))
        let data = try BetaExport(records: records, appVersion: "0.1.0", build: "9", now: t0).jsonData()
        let entries = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["records"] as? [[String: Any]])
        XCTAssertEqual(entries.compactMap { $0["confidence"] as? String },
                       ["normal", "near_boundary", "low_tracking", "low_camera"])
        XCTAssertTrue(entries[4]["confidence"] is NSNull, "拒判不带 confidence")
        XCTAssertTrue(entries[5]["confidence"] is NSNull, "schema 5 之前的记录导出 null")
    }

    func testSoftWordingTextsInBothLanguages() {
        let zh = BetaStrings(.zh), en = BetaStrings(.en)
        XCTAssertEqual(zh.nearBoundaryNote(outside: true), "这一杆手的路线接近外下的边界，结果可能来回变。建议多拍几杆，看多数结果。")
        XCTAssertEqual(zh.nearBoundaryNote(outside: false), "这一杆手的路线接近内下的边界，结果可能来回变。建议多拍几杆，看多数结果。")
        XCTAssertEqual(zh.lowTrackingNote, "这段视频下杆时手的追踪不太稳定，下面的结果仅供参考。可以换个光线、穿和背景对比明显的衣服再拍一次。")
        XCTAssertEqual(zh.lowCameraNote, "机位离后方正中稍有偏差，下面的结果仅供参考。下次把手机放在你身后、对准目标再拍。")
        for s in [zh, en] {
            XCTAssertNil(s.confidenceNote(.normal, nearOutside: true))
            XCTAssertNil(s.confidenceNote(nil, nearOutside: true))
            for c in SwingPathAnalyzer.Confidence.allCases where c.isSoft {
                XCTAssertFalse((s.confidenceNote(c, nearOutside: true) ?? "").isEmpty)
            }
        }
        XCTAssertNotEqual(zh.lowCameraNote, en.lowCameraNote)
        // near_boundary replaces the verdict title, also for a verdict inside the pro range
        XCTAssertEqual(zh.headline(.withinProRange, confidence: .nearBoundary, nearOutside: true), "手部路径接近外下边界")
        XCTAssertEqual(zh.headline(.tooInside, confidence: .nearBoundary, nearOutside: false), "手部路径接近内下边界")
        XCTAssertEqual(zh.headline(.overTheTop, confidence: .lowTracking, nearOutside: true), zh.verdictTitle(.overTheTop))
        XCTAssertEqual(zh.headline(.cannotJudge, confidence: .nearBoundary, nearOutside: true), zh.verdictTitle(.cannotJudge))
    }

    /// The retest list: judged swings up to this one, oldest first, at most six, and nothing to show alone.
    func testRecentSwingsListsJudgedSwingsUpToThisOne() {
        let base = Date(timeIntervalSince1970: 1_794_143_400)
        func rec(_ minutes: Double, _ v: SwingPathAnalyzer.Verdict, _ offset: Double?) -> BetaRecord {
            BetaRecord(createdAt: base.addingTimeInterval(minutes * 60), appVersion: "1", build: "1", verdict: v,
                       refusal: v == .cannotJudge ? .cameraOffAxis : nil, offset: offset, swingID: nil, evidence: nil)
        }
        let first = rec(0, .overTheTop, 0.34)
        let refused = rec(1, .cannotJudge, nil)
        let retakes = (2...7).map { rec(Double($0), $0 % 2 == 0 ? .overTheTop : .withinProRange, 0.30 - Double($0) * 0.03) }
        let later = rec(20, .tooInside, -0.6)
        let all = ([first, refused, later] + retakes).shuffled()

        let current = retakes[3]
        let rows = RecentSwings.rows(all, current: current)
        XCTAssertEqual(rows.map(\.id), [first.id, retakes[0].id, retakes[1].id, retakes[2].id, retakes[3].id])
        XCTAssertEqual(rows.filter(\.isCurrent).map(\.id), [current.id])
        XCTAssertEqual(rows.last?.offset, current.offset)

        let newest = RecentSwings.rows(all, current: later)
        XCTAssertEqual(newest.count, RecentSwings.limit)
        XCTAssertEqual(newest.last?.id, later.id)
        XCTAssertFalse(newest.contains { $0.id == first.id })
        XCTAssertEqual(newest.map(\.date), newest.map(\.date).sorted())

        XCTAssertTrue(RecentSwings.rows([first, refused], current: first).isEmpty)
        XCTAssertTrue(RecentSwings.rows([first, refused], current: refused).isEmpty)
    }

    func testRecentSwingsTextInBothLanguages() {
        let zh = BetaStrings(.zh), en = BetaStrings(.en)
        XCTAssertEqual(zh.recentTitle, "最近几杆")
        XCTAssertNotEqual(zh.recentTitle, en.recentTitle)
        XCTAssertTrue(zh.recentNote(inside: -0.505, outside: 0.148).contains("-0.505 – +0.148"))
        XCTAssertTrue(en.recentNote(inside: -0.505, outside: 0.148).contains("-0.505 – +0.148"))
        for word in ["进步", "退步", "打分", "得分", "better", "worse", "score"] {
            for text in [zh.recentTitle, zh.thisSwing, zh.recentNote(inside: -0.505, outside: 0.148),
                         en.recentTitle, en.thisSwing, en.recentNote(inside: -0.505, outside: 0.148)] {
                XCTAssertFalse(text.lowercased().contains(word), "「\(text)」含有「\(word)」")
            }
        }
    }

    /// Soft states show filming advice, never a practice tip (the report hides the tip when isSoft).
    func testSoftStatesHideThePracticeTip() {
        func ev(_ c: SwingPathAnalyzer.Confidence?, offset: Double = 0.12) -> PathEvidence {
            PathEvidence(verdict: .withinProRange, refusal: nil, offset: offset, side: 1, imageWidth: 720, imageHeight: 1280,
                         downswing: [], referenceLine: [], torsoPixels: 100, evidenceSeconds: nil, confidence: c)
        }
        XCTAssertFalse(ev(.normal).isSoft)
        XCTAssertFalse(ev(nil).isSoft)
        for c in [SwingPathAnalyzer.Confidence.nearBoundary, .lowTracking, .lowCamera] { XCTAssertTrue(ev(c).isSoft) }
        XCTAssertTrue(ev(.nearBoundary, offset: 0.12).nearOutside)
        XCTAssertFalse(ev(.nearBoundary, offset: -0.5).nearOutside)
    }

    func testCodecNamesAndOrientation() {
        func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
        XCTAssertEqual(VideoInfo.codecName(fourCC: fourCC("hvc1")), "HEVC")
        XCTAssertEqual(VideoInfo.codecName(fourCC: fourCC("avc1")), "H.264")
        XCTAssertEqual(VideoInfo.codecName(fourCC: fourCC("mp4v")), "mp4v")
        XCTAssertEqual(VideoInfo(durationSeconds: 1, width: 1920, height: 1080, frameRate: 30, codec: "H.264").orientation, "landscape")
        XCTAssertEqual(VideoInfo(durationSeconds: 1, width: 720, height: 720, frameRate: 30, codec: "H.264").orientation, "square")
    }
}
