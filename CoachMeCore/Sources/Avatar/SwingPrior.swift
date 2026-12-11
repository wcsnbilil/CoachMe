import Foundation
import Model

/// One video gives two directions of the swing. The third comes from professional swings: for players
/// filmed both face-on and down the line (GolfDB), where each joint is, at each moment of the swing, in
/// the direction the one camera cannot see. Mirrors `tools/avatar/prior.py`.
public enum SwingPrior {
    public enum Camera: Sendable { case downTheLine, faceOn }

    static let lowest = 0.75
    static let highest = 1.33
    /// Joints the table does not carry stand with the joint they hang on.
    static let stands: [PoseJoint: PoseJoint] = [
        .leftEyeInner: .nose, .leftEye: .nose, .leftEyeOuter: .nose, .rightEyeInner: .nose, .rightEye: .nose,
        .rightEyeOuter: .nose, .mouthLeft: .nose, .mouthRight: .nose,
        .leftPinky: .leftWrist, .leftThumb: .leftWrist, .rightPinky: .rightWrist, .rightThumb: .rightWrist]

    static let across: [(PoseJoint, PoseJoint)] = [(.leftShoulder, .rightShoulder), (.leftHip, .rightHip)]
    static let narrowest = 0.75
    static let sure = 0.25

    /// Players finish differently, so near the finish the average puts both shoulders (and both hips) at
    /// almost the same place in the learned direction, and the body would go flat. The two are pushed
    /// apart, evenly, until the body is at least `narrowest` of its median width over the swing. Which one
    /// is in front is taken from the last frame where the average was `sure` of it.
    static func widened(_ frames: [[Vector3]], along axis: WritableKeyPath<Vector3, Double>) -> [[Vector3]] {
        var frames = frames
        for (a, b) in across {
            let between: [Vector3] = frames.map { $0[b.rawValue] - $0[a.rawValue] }
            guard !between.isEmpty else { continue }
            let width = TwoViewFigure.median(between.map(\.length))
            guard let first = between.first(where: { abs($0[keyPath: axis]) >= sure * width }) else { continue }
            var side: Double = first[keyPath: axis] < 0 ? -1 : 1
            for (f, d) in between.enumerated() {
                let along = d[keyPath: axis]
                if abs(along) >= sure * width { side = along < 0 ? -1 : 1 }
                let flat = d.x * d.x + d.y * d.y + d.z * d.z - along * along
                let least = max(narrowest * width * narrowest * width - flat, 0).squareRoot()
                let add = max(least - side * along, 0) * side / 2
                frames[f][a.rawValue][keyPath: axis] -= add
                frames[f][b.rawValue][keyPath: axis] += add
            }
        }
        return frames
    }

    /// Where the filming camera stands around the figure, as a turn about the vertical from the face-on
    /// position: 0 for a face-on video; a down-the-line camera stands on the side the toes point away from.
    public static func cameraYaw(frames: [PoseFrame], aspect: Double, camera: Camera) -> Double {
        guard camera == .downTheLine,
              let seen = TwoViewFigure.Seen(TwoViewSwing(frames: frames, aspect: aspect, phaseSeconds: [])) else { return 0 }
        var toes = 0.0
        for right in seen.right {
            toes += right[PoseJoint.leftFootIndex.rawValue] + right[PoseJoint.rightFootIndex.rawValue]
            toes -= right[PoseJoint.leftHeel.rawValue] + right[PoseJoint.rightHeel.rawValue]
        }
        return toes >= 0 ? -Double.pi / 2 : Double.pi / 2
    }

    /// The figure through the swing, from the first to the last phase: the two filmed directions exactly as
    /// filmed, the third from the table, scaled to this golfer and with limb lengths kept steady.
    /// `phaseSeconds` are the app's phases in swing order. nil when the video cannot be used.
    public static func figures(frames: [PoseFrame], aspect: Double, phaseSeconds: [Double], camera: Camera,
                               leftHanded: Bool = false) -> [TwoViewFigure]? {
        guard phaseSeconds.count == SwingPriorTable.phases, TwoViewFigure.increasing(phaseSeconds),
              let seen = TwoViewFigure.Seen(TwoViewSwing(frames: frames, aspect: aspect, phaseSeconds: phaseSeconds)) else { return nil }
        let kept = seen.times.indices.filter { seen.times[$0] >= phaseSeconds[0] && seen.times[$0] <= phaseSeconds[phaseSeconds.count - 1] }
        guard kept.count >= 2 else { return nil }
        func index(_ joint: PoseJoint) -> Int { joint.rawValue }
        let heights: [Double] = kept.map { f in
            let up = seen.up[f]
            return (up[index(.leftShoulder)] + up[index(.rightShoulder)]) / 2 - (up[index(.leftAnkle)] + up[index(.rightAnkle)]) / 2
        }
        let height = TwoViewFigure.median(heights)
        var toes = 0.0
        for f in kept {
            let right = seen.right[f]
            toes += right[index(.leftFootIndex)] + right[index(.rightFootIndex)]
            toes -= right[index(.leftHeel)] + right[index(.rightHeel)]
        }
        let sign: Double = toes >= 0 ? 1 : -1

        let table = camera == .downTheLine ? SwingPriorTable.line : SwingPriorTable.face
        let moments: [Double] = table.indices.map { Double($0) }
        let phaseMoments: [Double] = phaseSeconds.indices.map { Double($0 * SwingPriorTable.perSegment) }
        var column: [Int: Int] = [:]
        for (k, joint) in SwingPriorTable.joints.enumerated() { column[joint] = k }
        var sources: [Int] = []
        for joint in PoseJoint.allCases {
            var source = (stands[joint] ?? joint).rawValue
            if leftHanded, source >= PoseJoint.leftEar.rawValue { source += source % 2 == 1 ? 1 : -1 }
            guard let k = column[source] else { return nil }
            sources.append(k)
        }

        var joints: [[Vector3]] = []
        for f in kept {
            let at = TwoViewFigure.interpolate(seen.times[f], phaseSeconds, phaseMoments)
            let learned = TwoViewFigure.sample(table, moments, at: [at])[0]
            var figure: [Vector3] = []
            for j in sources.indices {
                let missing = learned[sources[j]] * height
                switch camera {
                case .downTheLine:
                    figure.append(Vector3(leftHanded ? -missing : missing, seen.up[f][j], sign * seen.right[f][j]))
                case .faceOn:
                    figure.append(Vector3(seen.right[f][j], seen.up[f][j], missing))
                }
            }
            joints.append(figure)
        }
        let axis: WritableKeyPath<Vector3, Double> = camera == .downTheLine ? \.x : \.z
        joints = TwoViewFigure.steadied(widened(joints, along: axis), along: axis, lowest: lowest, highest: highest)
        return kept.indices.map { TwoViewFigure(timestampSeconds: seen.times[kept[$0]], joints: joints[$0]) }
    }
}
