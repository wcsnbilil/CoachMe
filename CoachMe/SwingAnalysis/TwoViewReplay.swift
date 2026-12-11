import Foundation
import AVFoundation
import Model
import PoseDetection
import Avatar

/// The 3D replay that can be turned: a face-on swing of the same golfer is added to a down-the-line
/// swing and the two are fused, so depth is measured by the second camera instead of estimated.
@MainActor
enum TwoViewReplay {
    enum Failure: Error { case cannotMatch }

    /// One filmed swing as stored: its poses, its phases and the shape of its picture.
    struct Filmed {
        var frames: [PoseFrame]
        var keyframes: [Keyframe]
        var aspect: Double
    }

    /// The phases both swings have, in swing order, are the points where the two videos are lined up.
    static func fuse(faceOn: Filmed, downTheLine: Filmed) -> [TwoViewFigure]? {
        let shared = SwingPhase.allCases.filter {
            faceOn.keyframes.keyframe(for: $0) != nil && downTheLine.keyframes.keyframe(for: $0) != nil
        }
        func swing(_ filmed: Filmed) -> TwoViewSwing {
            TwoViewSwing(frames: WorldDisplaySmoother().smooth(PoseDisplaySmoother().smooth(filmed.frames)),
                         aspect: filmed.aspect,
                         phaseSeconds: shared.compactMap { filmed.keyframes.keyframe(for: $0)?.timestampSeconds })
        }
        return TwoViewFigure.fuse(faceOn: swing(faceOn), downTheLine: swing(downTheLine))
    }

    /// The fused figure of a down-the-line swing that already has its face-on partner; nil when it has none.
    static func figures(for swingID: UUID, library: SwingLibrary) async -> [TwoViewFigure]? {
        guard let line = library.swings.first(where: { $0.id == swingID }),
              let face = library.swings.first(where: { $0.id == line.faceOnSwingID }),
              let lineFilmed = await filmed(line, library: library),
              let faceFilmed = await filmed(face, library: library) else { return nil }
        return fuse(faceOn: faceFilmed, downTheLine: lineFilmed)
    }

    /// A figure that can be turned, from one video: `figures`, and where the filming camera stands around it.
    struct Learned {
        var figures: [TwoViewFigure]
        var cameraYaw: Double
    }

    /// One video gives two directions; the third is filled in from professional swings (`SwingPrior`).
    /// Needs all seven phases. nil when the swing cannot be used.
    static func learned(_ filmed: Filmed, camera: CameraView, handedness: Handedness) -> Learned? {
        let phases = SwingPhase.allCases.compactMap { filmed.keyframes.keyframe(for: $0)?.timestampSeconds }
        guard phases.count == SwingPhase.allCases.count else { return nil }
        let frames = WorldDisplaySmoother().smooth(PoseDisplaySmoother().smooth(filmed.frames))
        let side: SwingPrior.Camera = camera == .faceOn ? .faceOn : .downTheLine
        guard let figures = SwingPrior.figures(frames: frames, aspect: filmed.aspect, phaseSeconds: phases, camera: side,
                                               leftHanded: handedness == .leftHanded), figures.count > 1 else { return nil }
        return Learned(figures: figures, cameraYaw: SwingPrior.cameraYaw(frames: frames, aspect: filmed.aspect, camera: side))
    }

    static func learned(for swingID: UUID, library: SwingLibrary) async -> Learned? {
        guard let swing = library.swings.first(where: { $0.id == swingID }),
              let filmed = await filmed(swing, library: library) else { return nil }
        return learned(filmed, camera: swing.cameraView, handedness: swing.handedness)
    }

    /// Imports a face-on video, finds its swing and poses, and links it to the down-the-line swing.
    /// Nothing is kept when the two cannot be fused.
    static func addFaceOn(videoURL: URL, to swingID: UUID, library: SwingLibrary,
                          onProgress: @escaping @MainActor (Double) -> Void) async throws -> [TwoViewFigure] {
        guard var line = library.swings.first(where: { $0.id == swingID }),
              let lineFilmed = await filmed(line, library: library) else { throw Failure.cannotMatch }
        let duration = try await AVURLAsset(url: videoURL).load(.duration).seconds
        guard duration.isFinite, duration >= 0.1 else { throw AnalysisError.noFramesProduced }

        let faceID = UUID()
        var face = SwingRecord(id: faceID, title: line.title, videoFilename: "", clipStartSeconds: 0,
                               clipEndSeconds: duration, handedness: line.handedness, club: line.club, cameraView: .faceOn,
                               poseModelIdentifier: MediaPipePoseDetector.ModelVariant.heavy.rawValue)
        var storedFilename: String?
        var committed = false
        defer { if !committed { LocalStore.shared.discardPendingImport(id: faceID, filename: storedFilename) } }

        let storage = AnalysisImportStorage(root: LocalStore.shared.root)
        let filename = try await storage.importVideo(from: videoURL, swingID: faceID)
        storedFilename = filename
        face.videoFilename = filename
        let asset = AVURLAsset(url: LocalStore.shared.videosDirectory.appendingPathComponent(filename))
        let size = try await BetaAnalysisRunner.presentedSize(asset)
        guard size.height > 0 else { throw AnalysisError.noFramesProduced }

        let selection = try await BetaAnalysisRunner.selectSwing(asset: asset, duration: duration) { p in
            onProgress(p * 0.3)
        }
        try Task.checkCancellation()
        if let selection {
            face.clipStartSeconds = selection.windows[selection.chosen].lowerBound
            face.clipEndSeconds = selection.windows[selection.chosen].upperBound
        }
        let base = duration > BetaAnalysisRunner.splitMinimumSeconds ? 0.3 : 0.0, rest = 1 - base
        let analyzer = SwingAnalyzer(detector: MediaPipePoseDetector(numPoses: BetaAnalysisRunner.betaNumPoses),
                                     phaseDetector: SwingNetPhaseDetector())
        let phased = try await analyzer.phases(asset: asset, timeRange: selection?.range) { p in
            Task { @MainActor in onProgress(base + rest * 0.15 * p.fraction) }
        }
        try Task.checkCancellation()
        let frames = try await analyzer.analyse(asset: asset, timeRange: selection?.range,
                                                knownKeyframes: phased.keyframes.isEmpty ? nil : phased.keyframes) { p in
            Task { @MainActor in onProgress(base + rest * (0.15 + 0.85 * p.fraction)) }
        }
        try Task.checkCancellation()
        face.keyframes = await analyzer.keyframes
        face.phaseDetectionNote = await analyzer.phaseDetectionNote

        let faceFilmed = Filmed(frames: frames, keyframes: face.keyframes, aspect: size.width / size.height)
        guard let figures = fuse(faceOn: faceFilmed, downTheLine: lineFilmed) else { throw Failure.cannotMatch }

        let cache = AnalysisCache(swingID: faceID, analysisVersion: face.analysisVersion,
                                  algorithmVersion: face.algorithmVersion,
                                  poseModelIdentifier: face.poseModelIdentifier, createdAt: Date(),
                                  frames: frames, smoothing: .realTime)
        try await storage.saveAnalysis(cache)
        try library.saveChecked(face)
        committed = true
        line.faceOnSwingID = faceID
        try library.saveChecked(line)
        return figures
    }

    private static func filmed(_ swing: SwingRecord, library: SwingLibrary) async -> Filmed? {
        guard let cache = library.analysis(for: swing),
              let size = try? await BetaAnalysisRunner.presentedSize(AVURLAsset(url: library.videoURL(for: swing))),
              size.height > 0 else { return nil }
        return Filmed(frames: cache.frames, keyframes: swing.keyframes, aspect: size.width / size.height)
    }
}
