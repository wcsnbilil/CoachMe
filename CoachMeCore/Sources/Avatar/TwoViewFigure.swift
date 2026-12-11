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
/// and height, a down-the-line swing gives depth. No coordinate comes from a depth estimate.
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

    static let swappable: [[(PoseJoint, PoseJoint)]] = [
        [(.leftElbow, .rightElbow), (.leftWrist, .rightWrist), (.leftPinky, .rightPinky), (.leftIndex, .rightIndex),
         (.leftThumb, .rightThumb)],
        [(.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle), (.leftHeel, .rightHeel), (.leftFootIndex, .rightFootIndex)]]

    /// The two swings are different swings: their timing is matched at the phases and linearly in between.
    /// The result follows `timeline`'s video from its first to its last phase. nil when either swing cannot be used.
    public static func fuse(faceOn: TwoViewSwing, downTheLine: TwoViewSwing,
                            timeline: Timeline = .downTheLine) -> [TwoViewFigure]? {
        let faceEvents = faceOn.phaseSeconds, lineEvents = downTheLine.phaseSeconds
        guard faceEvents.count >= 2, faceEvents.count == lineEvents.count, increasing(faceEvents), increasing(lineEvents),
              let face = Seen(faceOn, needsDepth: true), let line = Seen(downTheLine, needsDepth: false) else { return nil }
        let own = timeline == .faceOn ? face.times : line.times
        let events = timeline == .faceOn ? faceEvents : lineEvents
        let times = own.filter { $0 >= events[0] && $0 <= events[events.count - 1] }
        guard times.count >= 2 else { return nil }
        let atFace = timeline == .faceOn ? times : times.map { interpolate($0, lineEvents, faceEvents) }
        let atLine = timeline == .downTheLine ? times : times.map { interpolate($0, faceEvents, lineEvents) }

        let right = sample(face.right, face.times, at: atFace)
        let faceUp = sample(face.up, face.times, at: atFace)
        let guess = sample(face.near, face.times, at: atFace)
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
        var depth = lineRight.map { $0.map { sign * ($0 - centre) } }

        // Filmed from the side the two arms (or legs) overlap and the detector can name them the wrong way
        // round. The face-on swing's own rough depth says which one is nearer its camera.
        for pairs in swappable {
            var vote: [Double] = []
            for f in depth.indices {
                var sum = 0.0
                for (l, r) in pairs {
                    let seen: Double = depth[f][index(l)] - depth[f][index(r)]
                    let guessed: Double = guess[f][index(l)] - guess[f][index(r)]
                    sum += seen * guessed
                }
                vote.append(sum)
            }
            for f in vote.indices {
                let window: [Double] = ((f - 2)...(f + 2)).map { vote[min(max($0, 0), vote.count - 1)] }
                guard median(window) < 0 else { continue }
                for (l, r) in pairs {
                    depth[f].swapAt(index(l), index(r))
                    lineUp[f].swapAt(index(l), index(r))
                }
            }
        }
        return times.indices.map { f in
            let joints: [Vector3] = right[f].indices.map { j in
                Vector3(right[f][j], (faceUp[f][j] + lineUp[f][j]) / 2, depth[f][j])
            }
            return TwoViewFigure(timestampSeconds: times[f], joints: joints)
        }
    }

    /// What one camera saw, in metres: right and up from the picture, `near` from the model's depth guess.
    private struct Seen {
        var times: [Double] = []
        var right: [[Double]] = []
        var up: [[Double]] = []
        var near: [[Double]] = []

        init?(_ swing: TwoViewSwing, needsDepth: Bool) {
            guard let fit = GolfAvatarFit(frames: swing.frames, aspect: swing.aspect) else { return nil }
            for frame in swing.frames where frame.detectedPersonCount == 1 {
                if let last = times.last, frame.timestampSeconds <= last { continue }
                var points: [Vector3] = []
                for joint in PoseJoint.allCases {
                    guard let image = GolfAvatarFit.finite(frame.imageLandmark(joint)) else { break }
                    let world = GolfAvatarFit.finite(frame.worldLandmark(joint))
                    if needsDepth && world == nil { break }
                    points.append(fit.point(image: image, depth: world?.z ?? 0))
                }
                guard points.count == PoseJoint.allCases.count else { continue }
                times.append(frame.timestampSeconds)
                right.append(points.map(\.x)); up.append(points.map(\.y)); near.append(points.map(\.z))
            }
            guard times.count >= 2 else { return nil }
        }
    }

    private static func increasing(_ values: [Double]) -> Bool {
        values.allSatisfy(\.isFinite) && zip(values, values.dropFirst()).allSatisfy { $0 < $1 }
    }

    private static func interpolate(_ t: Double, _ from: [Double], _ to: [Double]) -> Double {
        sample(to.map { [$0] }, from, at: [t])[0][0]
    }

    /// Rows at `times`, read at `at`: linear in between, held at the ends.
    private static func sample(_ rows: [[Double]], _ times: [Double], at: [Double]) -> [[Double]] {
        at.map { t in
            guard t > times[0] else { return rows[0] }
            guard t < times[times.count - 1] else { return rows[rows.count - 1] }
            var hi = 1
            while times[hi] < t { hi += 1 }
            let w = (t - times[hi - 1]) / (times[hi] - times[hi - 1])
            return zip(rows[hi - 1], rows[hi]).map { $0 + ($1 - $0) * w }
        }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
