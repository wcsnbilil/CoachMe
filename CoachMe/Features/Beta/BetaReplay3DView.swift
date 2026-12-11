import SwiftUI
import PhotosUI
import AVFoundation
import Model
import PoseDetection
import Avatar

/// The beta's 3D replay. No angle numbers anywhere.
///
/// One video gives two directions of the swing; the third is filled in from professional swings, so the
/// figure can be turned and opens at the filming angle. When a face-on video of the same golfer has been
/// added, the third direction is measured by that second camera instead. Without all seven phases the
/// figure is shown only from the filming camera: MediaPipe's own depth is not good enough to turn it.
@MainActor
struct BetaReplay3DView: View {
    @Environment(SwingLibrary.self) private var library
    @Environment(\.betaStrings) private var s
    let swingID: UUID
    @State private var frames: [PoseFrame] = []
    @State private var figures: [TwoViewFigure] = []
    @State private var index = 0
    @State private var playing = true
    @State private var loaded = false
    @State private var aspect: Double?
    @State private var picked: PhotosPickerItem?
    @State private var adding: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var addFailed = false
    @State private var front = 0
    @State private var measured = false
    @State private var cameraYaw = 0.0

    /// The single-camera scene; the tests check it cannot be rotated.
    static func scene(frame: PoseFrame?, sequence: [PoseFrame] = [], aspect: Double? = nil) -> AvatarSceneView {
        AvatarSceneView(frame: frame, angle: 0, reset: 0, showBones: true, darkStage: true, orbit: false,
                        sequence: sequence, aspect: aspect)
    }

    /// A figure known in all three directions, so it may be turned. `yaw` is where the view starts and returns to.
    static func turnable(figure: TwoViewFigure, front: Int = 0, yaw: Double = 0) -> AvatarSceneView {
        AvatarSceneView(frame: nil, angle: yaw, reset: front, showBones: true, darkStage: true, orbit: true, figure: figure)
    }

    private var count: Int { figures.isEmpty ? frames.count : figures.count }
    private func seconds(_ i: Int) -> Double { figures.isEmpty ? frames[i].timestampSeconds : figures[i].timestampSeconds }

    var body: some View {
        VStack(spacing: 14) {
            if count == 0 {
                if loaded {
                    Text(s.replay3DUnavailable).foregroundStyle(CoachStyle.textSecondary)
                } else {
                    ProgressView()
                }
                Spacer()
            } else {
                Group {
                    if figures.isEmpty {
                        Self.scene(frame: frames[min(index, count - 1)], sequence: frames, aspect: aspect)
                    } else {
                        Self.turnable(figure: figures[min(index, count - 1)], front: front, yaw: cameraYaw)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .accessibilityLabel(figures.isEmpty ? s.replay3D : s.replay3DTurnable)
                Text(figures.isEmpty ? s.replay3DEstimate : measured ? s.replay3DTwoSwings : s.replay3DLearned)
                    .font(.caption)
                    .foregroundStyle(CoachStyle.textSecondary)
                HStack(spacing: 12) {
                    Button { playing.toggle() } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                    }
                    .accessibilityLabel(playing ? s.pause : s.play)
                    Slider(value: Binding(get: { Double(index) },
                                          set: { index = Int($0.rounded()); playing = false }),
                           in: 0...Double(max(count - 1, 1)))
                    if !figures.isEmpty {
                        Button { front += 1 } label: { Image(systemName: "scope") }
                            .accessibilityLabel(measured ? s.replay3DFront : s.replay3DFilmedAngle)
                    }
                }
                if !measured { addFaceOn }
            }
            Label(figures.isEmpty ? s.replay3DNote : measured ? s.replay3DTurnNote : s.replay3DLearnedNote, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(CoachStyle.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .background(CoachStyle.background)
        .navigationTitle(figures.isEmpty ? s.replay3D : s.replay3DTurnable)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            load()
            await loadAspect()
            if let fused = await TwoViewReplay.figures(for: swingID, library: library) {
                show(fused, measured: true)
            } else if let learned = await TwoViewReplay.learned(for: swingID, library: library) {
                cameraYaw = learned.cameraYaw
                show(learned.figures, measured: false)
            }
            try? BetaAnalysisRunner.recordStore.logReplayOpen(swingID: swingID)
        }
        .task(id: playing) { await play() }
        .onChange(of: picked) { _, item in
            if let item { add(item) }
        }
        .onDisappear { adding?.cancel() }
    }

    @ViewBuilder private var addFaceOn: some View {
        if adding != nil {
            ProgressView(value: progress).tint(CoachStyle.accent)
            Text(s.replay3DAdding).font(.caption).foregroundStyle(CoachStyle.textSecondary)
        } else {
            PhotosPicker(selection: $picked, matching: .videos) {
                Label(s.replay3DAddFaceOn, systemImage: "plus.viewfinder")
            }
            .buttonStyle(CoachSecondaryButton())
            Text(addFailed ? s.replay3DAddFailed : s.replay3DAddFaceOnHint)
                .font(.caption)
                .foregroundStyle(addFailed ? CoachStyle.alert : CoachStyle.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func show(_ shown: [TwoViewFigure], measured: Bool) {
        guard shown.count > 1 else { return }
        figures = shown
        self.measured = measured
        if measured { cameraYaw = 0 }
        index = 0
        front += 1
    }

    private func add(_ item: PhotosPickerItem) {
        addFailed = false
        progress = 0
        adding = Task {
            defer { adding = nil; picked = nil }
            do {
                guard let movie = try await item.loadTransferable(type: VideoFile.self) else { addFailed = true; return }
                defer { try? FileManager.default.removeItem(at: movie.url) }
                let fused = try await TwoViewReplay.addFaceOn(videoURL: movie.url, to: swingID, library: library) { p in
                    progress = p
                }
                guard !Task.isCancelled else { return }
                show(fused, measured: true)
            } catch is CancellationError {
            } catch AnalysisError.cancelled {
            } catch {
                addFailed = true
            }
        }
    }

    private func load() {
        defer { loaded = true }
        guard frames.isEmpty, let swing = library.swings.first(where: { $0.id == swingID }),
              let cache = library.analysis(for: swing) else { return }
        frames = WorldDisplaySmoother().smooth(PoseDisplaySmoother().smooth(cache.frames))
            .filter { $0.worldLandmarks != nil && $0.detectedPersonCount == 1 }
    }

    private func loadAspect() async {
        guard let swing = library.swings.first(where: { $0.id == swingID }),
              let track = try? await AVURLAsset(url: library.videoURL(for: swing)).loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return }
        let presented = size.applying(transform)
        if presented.height != 0 { aspect = abs(Double(presented.width / presented.height)) }
    }

    /// Half speed, so the downswing can be followed by eye.
    private func play() async {
        while playing && !Task.isCancelled {
            guard count > 1 else {
                try? await Task.sleep(for: .milliseconds(100)); continue
            }
            let next = (index + 1) % count
            let dt = next == 0 ? 0.6 : max(0.01, seconds(next) - seconds(min(index, count - 1))) * 2
            try? await Task.sleep(for: .seconds(min(dt, 0.6)))
            guard playing, !Task.isCancelled else { return }
            index = next
        }
    }
}
