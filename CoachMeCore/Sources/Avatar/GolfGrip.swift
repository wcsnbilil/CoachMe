import Foundation
import Model

/// A golfer holds the club with both hands through the whole swing. Wherever the camera or a model puts
/// the wrists apart, they are brought together on the club; elbows bend so neither arm changes length.
public enum GolfGrip {
    /// Most the two wrist joints are apart in a golf grip, in metres.
    public static let widest = 0.09

    /// `trust` weighs where the grip is: 1 for a hand that was seen, less for one that was guessed.
    public static func held(_ points: [PoseJoint: Vector3], leftTrust: Double = 1, rightTrust: Double = 1) -> [PoseJoint: Vector3] {
        guard let lw = points[.leftWrist], let rw = points[.rightWrist], let ls = points[.leftShoulder], let rs = points[.rightShoulder],
              let le = points[.leftElbow], let re = points[.rightElbow] else { return points }
        let between = rw - lw
        guard between.length > widest else { return points }
        let along = between.normalized() ?? Vector3(-1, 0, 0)
        let wl = max(leftTrust, 0.05), wr = max(rightTrust, 0.05)
        var grip = (lw * wl + rw * wr) / (wl + wr)
        let leftReach = (le - ls).length + (lw - le).length
        let rightReach = (re - rs).length + (rw - re).length
        for _ in 0..<20 {
            grip = within(grip, of: ls, reach: leftReach - widest / 2)
            grip = within(grip, of: rs, reach: rightReach - widest / 2)
        }
        var out = points
        reach(&out, side: .left, to: grip - along * (widest / 2))
        reach(&out, side: .right, to: grip + along * (widest / 2))
        return out
    }

    static func within(_ p: Vector3, of centre: Vector3, reach: Double) -> Vector3 {
        let d = p - centre
        guard d.length > reach, let n = d.normalized() else { return p }
        return centre + n * max(reach, 0)
    }

    /// Two-bone reach: the wrist goes to `target` (or as near as the arm allows), the elbow stays on the
    /// side it was bent to, and the hand's own points move with the wrist.
    static func reach(_ p: inout [PoseJoint: Vector3], side: BodySide, to target: Vector3) {
        let s = p[.shoulder(side)]!, e = p[.elbow(side)]!, w = p[.wrist(side)]!
        let upper = (e - s).length, fore = (w - e).length
        guard upper > 0, fore > 0 else { return }
        let toTarget = target - s
        let axis = toTarget.normalized() ?? (w - s).normalized() ?? Vector3(0, -1, 0)
        let d = min(max(toTarget.length, abs(upper - fore) + 1e-6), upper + fore)
        let a = (upper * upper - fore * fore + d * d) / (2 * d)
        let h = max(upper * upper - a * a, 0).squareRoot()
        let bend = (e - s) - axis * (e - s).dot(axis)
        let outward = bend.normalized() ?? axis.cross(Vector3(0, 1, 0)).normalized() ?? Vector3(0, 0, 1)
        let wrist = s + axis * d
        let shift = wrist - w
        p[.elbow(side)] = s + axis * a + outward * h
        p[.wrist(side)] = wrist
        let hand: [PoseJoint] = side == .left ? [.leftIndex, .leftPinky, .leftThumb] : [.rightIndex, .rightPinky, .rightThumb]
        for joint in hand { if let q = p[joint] { p[joint] = q + shift } }
    }
}
