import Foundation
import Model
import Diagnosis

/// One analysis in the beta build's local history.
public struct BetaRecord: Sendable, Codable, Identifiable, Equatable {
    public var id: UUID
    public var createdAt: Date
    public var appVersion: String
    public var build: String
    public var verdict: SwingPathAnalyzer.Verdict
    public var refusal: SwingPathAnalyzer.Refusal?
    /// Set when no complete swing was found (no analyzer refusal exists for it).
    public var swingNotFound: Bool
    public var offset: Double?
    /// Local SwingRecord holding the video; never exported.
    public var swingID: UUID?
    /// What the report draws; never exported.
    public var evidence: PathEvidence?
    /// Added in log schema 2; nil on records saved before it.
    public var video: VideoInfo?
    public var analysisMilliseconds: Int?
    /// Hardware identifier such as "iPhone15,2". Not tied to a person.
    public var deviceModel: String?
    /// Added in log schema 3: swings the quick first pass found in a long clip (nil when the clip
    /// was short enough to analyse whole) and which one was analysed, counted from 1.
    public var swingsFound: Int?
    public var swingChosen: Int?
    /// Added in log schema 4: which retake check stopped the analysis before it finished
    /// ("quick:camera", "early:cameraOffAxis", ...; nil = it ran to the end) and how long that took.
    public var preflight: String?
    public var preflightMilliseconds: Int?
    /// Added in log schema 5: how sure the report sounded (normal / near_boundary / low_tracking /
    /// low_camera); nil when refused or saved before schema 5.
    public var confidence: SwingPathAnalyzer.Confidence?
    /// Added in log schema 6: each time the tester opened the 3D replay for this analysis; nil on
    /// records saved before it.
    public var replayOpens: [Date]?

    public init(id: UUID = UUID(), createdAt: Date = Date(), appVersion: String, build: String,
                verdict: SwingPathAnalyzer.Verdict, refusal: SwingPathAnalyzer.Refusal?, swingNotFound: Bool = false,
                offset: Double?, swingID: UUID?, evidence: PathEvidence?,
                video: VideoInfo? = nil, analysisMilliseconds: Int? = nil, deviceModel: String? = nil,
                swingsFound: Int? = nil, swingChosen: Int? = nil,
                preflight: String? = nil, preflightMilliseconds: Int? = nil,
                confidence: SwingPathAnalyzer.Confidence? = nil) {
        self.confidence = confidence
        self.swingsFound = swingsFound; self.swingChosen = swingChosen
        self.preflight = preflight; self.preflightMilliseconds = preflightMilliseconds
        self.id = id; self.createdAt = createdAt; self.appVersion = appVersion; self.build = build
        self.verdict = verdict; self.refusal = refusal; self.swingNotFound = swingNotFound
        self.offset = offset; self.swingID = swingID; self.evidence = evidence
        self.video = video; self.analysisMilliseconds = analysisMilliseconds; self.deviceModel = deviceModel
    }

    /// User-actionable refusal group (camera / tracking / wrists / body / no swing), nil when judged.
    public var refusalCategory: String? {
        guard verdict == .cannotJudge else { return nil }
        return RefusalGuidance.category(for: refusal).rawValue
    }

    /// Stable machine name of the refusal for the export.
    public var refusalCode: String? {
        if let refusal { return refusal.rawValue }
        return swingNotFound ? "swingNotFound" : nil
    }
}

/// Video properties for the test log. No pixels, no file name, no location.
public struct VideoInfo: Sendable, Codable, Equatable {
    public var durationSeconds: Double
    /// As displayed (rotation applied).
    public var width: Int
    public var height: Int
    public var frameRate: Double
    /// "HEVC", "H.264", or the raw four-character code.
    public var codec: String

    public init(durationSeconds: Double, width: Int, height: Int, frameRate: Double, codec: String) {
        self.durationSeconds = durationSeconds; self.width = width; self.height = height
        self.frameRate = frameRate; self.codec = codec
    }

    public var orientation: String {
        width > height ? "landscape" : width < height ? "portrait" : "square"
    }

    /// Maps a CoreMedia codec FourCC to a readable name.
    public static func codecName(fourCC: UInt32) -> String {
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((fourCC >> $0) & 0xFF))) }
        let code = String(chars)
        switch code {
        case "hvc1", "hev1": return "HEVC"
        case "avc1", "avc3": return "H.264"
        case "ap4h", "apcn", "apcs", "apco", "ap4x": return "ProRes"
        default: return code.trimmingCharacters(in: .whitespaces)
        }
    }
}

/// The exported test log. No video, no landmarks, no evidence drawing, nothing
/// that identifies a person: only what is needed to see whether testers come back
/// and why analyses fail.
public struct BetaExport: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var time: String
        public var appVersion: String
        public var build: String
        public var deviceModel: String?
        public var verdict: String
        public var refusalReason: String?
        public var refusalCategory: String?
        public var analysisMs: Int?
        public var video: VideoInfo?
        public var swingsFound: Int?
        public var swingChosen: Int?
        public var preflight: String?
        public var preflightMs: Int?
        public var confidence: String?
        /// When the tester opened the 3D replay of this analysis.
        public var replay3DOpens: [String]
    }
    public var schema: Int
    public var exportedAt: String
    public var appVersion: String
    public var build: String
    public var deviceModel: String?
    public var recordCount: Int
    public var records: [Entry]

    public static let requiredEntryKeys = [
        "time", "appVersion", "build", "deviceModel", "verdict", "refusalReason", "refusalCategory", "analysisMs",
        "videoDurationSeconds", "videoWidth", "videoHeight", "videoFrameRate", "videoCodec", "videoOrientation",
        "swingsFound", "swingChosen", "preflight", "preflightMs", "confidence", "replay3DOpens",
    ]
    public static let requiredRootKeys = ["schema", "exportedAt", "appVersion", "build", "deviceModel", "recordCount", "records"]

    public init(records: [BetaRecord], appVersion: String, build: String, deviceModel: String? = nil, now: Date = Date()) {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        schema = 6
        exportedAt = f.string(from: now)
        self.appVersion = appVersion
        self.build = build
        self.deviceModel = deviceModel
        recordCount = records.count
        self.records = records.sorted { $0.createdAt < $1.createdAt }.map {
            Entry(time: f.string(from: $0.createdAt), appVersion: $0.appVersion, build: $0.build,
                  deviceModel: $0.deviceModel, verdict: $0.verdict.rawValue, refusalReason: $0.refusalCode,
                  refusalCategory: $0.refusalCategory, analysisMs: $0.analysisMilliseconds, video: $0.video,
                  swingsFound: $0.swingsFound, swingChosen: $0.swingChosen,
                  preflight: $0.preflight, preflightMs: $0.preflightMilliseconds,
                  confidence: $0.verdict == .cannotJudge ? nil : $0.confidence?.rawValue,
                  replay3DOpens: ($0.replayOpens ?? []).sorted().map { f.string(from: $0) })
        }
    }

    private static func json(_ v: Any?) -> Any { v ?? NSNull() }

    /// JSON with every key present: unknown values are written as null, never dropped,
    /// so records saved before a field existed still export with the same shape.
    public func jsonData() throws -> Data {
        var root: [String: Any] = [
            "schema": schema, "exportedAt": exportedAt, "appVersion": appVersion,
            "build": build, "deviceModel": Self.json(deviceModel), "recordCount": recordCount,
        ]
        root["records"] = records.map { e -> [String: Any] in
            [
                "time": e.time, "appVersion": e.appVersion, "build": e.build,
                "deviceModel": Self.json(e.deviceModel), "verdict": e.verdict,
                "refusalReason": Self.json(e.refusalReason), "refusalCategory": Self.json(e.refusalCategory),
                "analysisMs": Self.json(e.analysisMs),
                "videoDurationSeconds": Self.json(e.video.map { ($0.durationSeconds * 1000).rounded() / 1000 }),
                "videoWidth": Self.json(e.video?.width), "videoHeight": Self.json(e.video?.height),
                "videoFrameRate": Self.json(e.video.map { ($0.frameRate * 100).rounded() / 100 }),
                "videoCodec": Self.json(e.video?.codec), "videoOrientation": Self.json(e.video?.orientation),
                "swingsFound": Self.json(e.swingsFound), "swingChosen": Self.json(e.swingChosen),
                "preflight": Self.json(e.preflight), "preflightMs": Self.json(e.preflightMs),
                "confidence": Self.json(e.confidence), "replay3DOpens": e.replay3DOpens,
            ]
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }
}

/// JSON-file store for beta records.
public final class BetaRecordStore: @unchecked Sendable {
    public let fileURL: URL
    private static let lock = NSLock()

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("beta_records.json")
    }

    public func load() -> [BetaRecord] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return ((try? read()) ?? []).sorted { $0.createdAt > $1.createdAt }
    }

    public func append(_ record: BetaRecord) throws {
        try update { $0.append(record) }
    }

    /// Notes that the tester opened the 3D replay of the analysis made from this swing.
    public func logReplayOpen(swingID: UUID, at date: Date = Date()) throws {
        try update { all in
            guard let i = all.firstIndex(where: { $0.swingID == swingID }) else { return }
            all[i].replayOpens = (all[i].replayOpens ?? []) + [date]
        }
    }

    private func read() throws -> [BetaRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        // Default date coding keeps sub-second precision, so order survives a reload.
        return try JSONDecoder().decode([BetaRecord].self, from: Data(contentsOf: fileURL))
    }

    /// An unreadable file is moved aside, never overwritten.
    private func update(_ change: (inout [BetaRecord]) -> Void) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var all: [BetaRecord]
        do {
            all = try read()
        } catch {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            try fm.moveItem(at: fileURL, to: fileURL.deletingLastPathComponent()
                .appendingPathComponent("beta_records.unreadable-\(stamp).json"))
            all = []
        }
        change(&all)
        try JSONEncoder().encode(all).write(to: fileURL, options: .atomic)
    }
}
