import Foundation
import Model

/// One filmed swing as the two-view fusion needs it.
public struct TwoViewSwing: Sendable {
    public let frames: [PoseFrame]
    /// Picture width divided by picture height.
    public let aspect: Double
    /// When each swing phase happens in this video, in swing order. Both swings list the same phases.
    public let phaseSeconds: [Double]

    public init(frames: [PoseFrame], aspect: Double, phaseSeconds: [Double]) {
        self.frames = frames; self.aspect = aspect; self.phaseSeconds = phaseSeconds
    }
}

/// The golfer at one moment, measured from two cameras 90 degrees apart: a face-on swing gives left/right
/// and height, a down-the-line swing gives depth. No coordinate comes from the model's depth guess.
/// Mirrors `tools/avatar/fuse.py`.
public struct TwoViewFigure: Sendable, Equatable {
    public let timestampSeconds: Double
    /// Metres, indexed by `PoseJoint.rawValue`: x to the face-on picture's right, y up from the ground,
    /// z towards the face-on camera.
    public let joints: [Vector3]

    public init(timestampSeconds: Double, joints: [Vector3]) {
        self.timestampSeconds = timestampSeconds; self.joints = joints
    }

    public enum Timeline: Sendable { case faceOn, downTheLine }

    static let limbs: [(PoseJoint, PoseJoint, [PoseJoint])] = [
        (.leftShoulder, .leftElbow, [.leftElbow, .leftWrist, .leftPinky, .leftIndex, .leftThumb]),
        (.leftElbow, .leftWrist, [.leftWrist, .leftPinky, .leftIndex, .leftThumb]),
        (.rightShoulder, .rightElbow, [.rightElbow, .rightWrist, .rightPinky, .rightIndex, .rightThumb]),
        (.rightElbow, .rightWrist, [.rightWrist, .rightPinky, .rightIndex, .rightThumb]),
        (.leftHip, .leftKnee, [.leftKnee, .leftAnkle, .leftHeel, .leftFootIndex]),
        (.leftKnee, .leftAnkle, [.leftAnkle, .leftHeel, .leftFootIndex]),
        (.rightHip, .rightKnee, [.rightKnee, .rightAnkle, .rightHeel, .rightFootIndex]),
        (.rightKnee, .rightAnkle, [.rightAnkle, .rightHeel, .rightFootIndex])]

    /// The two swings are different swings: their timing is matched at the phases and linearly in between.
    /// The result follows `timeline`'s video from its first to its last phase. nil when either swing cannot be used.
    public static func fuse(faceOn: TwoViewSwing, downTheLine: TwoViewSwing,
                            timeline: Timeline = .downTheLine, steadyLimbs: Bool = true) -> [TwoViewFigure]? {
        let faceEvents = faceOn.phaseSeconds, lineEvents = downTheLine.phaseSeconds
        guard faceEvents.count >= 2, faceEvents.count == lineEvents.count, increasing(faceEvents), increasing(lineEvents),
              let face = Seen(faceOn), let line = Seen(downTheLine) else { return nil }
        let own = timeline == .faceOn ? face.times : line.times
        let events = timeline == .faceOn ? faceEvents : lineEvents
        let times = own.filter { $0 >= events[0] && $0 <= events[events.count - 1] }
        guard times.count >= 2 else { return nil }
        let atFace = timeline == .faceOn ? times : times.map { interpolate($0, lineEvents, faceEvents) }
        let atLine = timeline == .downTheLine ? times : times.map { interpolate($0, faceEvents, lineEvents) }

        let right = sample(face.right, face.times, at: atFace)
        let faceUp = sample(face.up, face.times, at: atFace)
        var lineRight = sample(line.right, line.times, at: atLine)
        var lineUp = sample(line.up, line.times, at: atLine)

        func index(_ joint: PoseJoint) -> Int { joint.rawValue }
        func height(_ up: [Double]) -> Double {
            (up[index(.leftShoulder)] + up[index(.rightShoulder)]) / 2 - (up[index(.leftAnkle)] + up[index(.rightAnkle)]) / 2
        }
        // Both cameras are level, so heights agree: they put the two pictures on one scale.
        let ratios: [Double] = zip(faceUp, lineUp).map { height($0) / max(height($1), 1e-6) }
        let ratio = median(ratios)
        lineRight = lineRight.map { $0.map { $0 * ratio } }
        lineUp = lineUp.map { $0.map { $0 * ratio } }
        // The chest faces the face-on camera; in the down-the-line picture that is where the toes point.
        var toes = 0.0
        for row in lineRight {
            toes += row[index(.leftFootIndex)] + row[index(.rightFootIndex)]
            toes -= row[index(.leftHeel)] + row[index(.rightHeel)]
        }
        let sign: Double = toes >= 0 ? 1 : -1
        let centre = median(lineRight.map { ($0[index(.leftHip)] + $0[index(.rightHip)]) / 2 })
        let depth: [[Double]] = lineRight.map { row in row.map { sign * ($0 - centre) } }
        var joints: [[Vector3]] = times.indices.map { f in
            right[f].indices.map { j in Vector3(right[f][j], (faceUp[f][j] + lineUp[f][j]) / 2, depth[f][j]) }
        }
        if steadyLimbs { joints = steadied(joints) }
        return times.indices.map { TwoViewFigure(timestampSeconds: times[$0], joints: joints[$0]) }
    }

    static let steadyWindow = 5

    /// Limb bones keep one length through the swing. The two videos are two swings, so a limb's depth can
    /// disagree with its picture from the front; its depth is rescaled (never past half or double, never
    /// changing sign) towards the length the bone has over the whole swing, by a factor that changes gently
    /// from frame to frame. x and y stay as filmed.
    static func steadied(_ frames: [[Vector3]], along axis: WritableKeyPath<Vector3, Double> = \.z,
                         lowest: Double = 0.5, highest: Double = 2) -> [[Vector3]] {
        var frames = frames
        for (from, to, moved) in limbs {
            let lengths: [Double] = frames.map { ($0[to.rawValue] - $0[from.rawValue]).length }
            guard !lengths.isEmpty else { continue }
            let length = median(lengths)
            var factors: [Double] = []
            for frame in frames {
                let d = frame[to.rawValue] - frame[from.rawValue]
                let along = d[keyPath: axis]
                let want = max(length * length - (d.x * d.x + d.y * d.y + d.z * d.z - along * along), 0).squareRoot()
                factors.append(min(highest, max(lowest, want / max(abs(along), 1e-6))))
            }
            for f in frames.indices {
                var k = 0.0
                for near in (f - steadyWindow / 2)...(f + steadyWindow / 2) { k += factors[min(max(near, 0), factors.count - 1)] }
                k /= Double(steadyWindow)
                let shift = (frames[f][to.rawValue][keyPath: axis] - frames[f][from.rawValue][keyPath: axis]) * (k - 1)
                for joint in moved { frames[f][joint.rawValue][keyPath: axis] += shift }
            }
        }
        return frames
    }

    /// What one camera saw, in metres: right and up, straight from the picture.
    struct Seen {
        var times: [Double] = []
        var right: [[Double]] = []
        var up: [[Double]] = []

        init?(_ swing: TwoViewSwing) {
            guard let fit = GolfAvatarFit(frames: swing.frames, aspect: swing.aspect) else { return nil }
            for frame in swing.frames where frame.detectedPersonCount == 1 {
                if let last = times.last, frame.timestampSeconds <= last { continue }
                let points: [Vector3] = PoseJoint.allCases.compactMap { joint in
                    GolfAvatarFit.finite(frame.imageLandmark(joint)).map { fit.point(image: $0, depth: 0) }
                }
                guard points.count == PoseJoint.allCases.count else { continue }
                times.append(frame.timestampSeconds)
                right.append(points.map(\.x)); up.append(points.map(\.y))
            }
            guard times.count >= 2 else { return nil }
        }
    }

    static func increasing(_ values: [Double]) -> Bool {
        values.allSatisfy(\.isFinite) && zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
    }

    static func interpolate(_ t: Double, _ from: [Double], _ to: [Double]) -> Double {
        sample(to.map { [$0] }, from, at: [t])[0][0]
    }

    /// Rows at `times`, read at `at`: linear in between, held at the ends.
    static func sample(_ rows: [[Double]], _ times: [Double], at: [Double]) -> [[Double]] {
        at.map { t in
            guard t > times[0] else { return rows[0] }
            guard t < times[times.count - 1] else { return rows[rows.count - 1] }
            var hi = 1
            while times[hi] < t { hi += 1 }
            let w = (t - times[hi - 1]) / (times[hi] - times[hi - 1])
            return zip(rows[hi - 1], rows[hi]).map { $0 + ($1 - $0) * w }
        }
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
