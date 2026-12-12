import Foundation
import Model

/// Display-only retargeting to a fixed-proportion human. Never used by metrics.
public struct GolfAvatarPose: Sendable {
    public let joints: [PoseJoint: Vector3]
    public let estimated: Set<PoseJoint>
    public let hasObservation: Bool
    public let constrained: Bool
    public static let segments: [(PoseJoint, PoseJoint, Double)] = [
        (.leftShoulder,.leftElbow,0.30),(.leftElbow,.leftWrist,0.26),
        (.rightShoulder,.rightElbow,0.30),(.rightElbow,.rightWrist,0.26),
        (.leftHip,.leftKnee,0.43),(.leftKnee,.leftAnkle,0.43),
        (.rightHip,.rightKnee,0.43),(.rightKnee,.rightAnkle,0.43)]

    public static let rest: [PoseJoint: Vector3] = [
        .leftHip:Vector3(0.15,0.96,0),.rightHip:Vector3(-0.15,0.96,0),
        .leftShoulder:Vector3(0.22,1.43,0.16),.rightShoulder:Vector3(-0.22,1.43,0.16),
        .leftElbow:Vector3(0.15,1.15,0.25),.rightElbow:Vector3(-0.16,1.15,0.26),
        .leftWrist:Vector3(0.025,0.93,0.34),.rightWrist:Vector3(-0.025,0.93,0.36),
        .leftKnee:Vector3(0.20,0.54,0.09),.rightKnee:Vector3(-0.20,0.54,0.09),
        .leftAnkle:Vector3(0.23,0.11,0),.rightAnkle:Vector3(-0.23,0.11,0),
        .nose:Vector3(0,1.66,0.22)]

    private init(joints:[PoseJoint:Vector3]) {
        self.joints=joints; estimated=Set(joints.keys); hasObservation=false; constrained=false
    }
    private init(joints:[PoseJoint:Vector3],estimated:Set<PoseJoint>) {
        self.joints=joints; self.estimated=estimated; hasObservation=true; constrained=false
    }
    static let detail:[PoseJoint]=[.leftEar,.rightEar,.leftIndex,.rightIndex,.leftHeel,.rightHeel,.leftFootIndex,.rightFootIndex]

    /// Every joint stands exactly where the camera saw it (image x and y); only its depth is the
    /// model's estimate. Without a fit, or when a joint is missing, falls back to `init(frame:)`.
    public init(frame: PoseFrame?, fit: GolfAvatarFit?) {
        guard let fit, let frame, frame.detectedPersonCount == 1 else { self=GolfAvatarPose(frame:frame); return }
        var points:[PoseJoint:Vector3]=[:]
        var inferred=Set<PoseJoint>()
        for joint in Array(Self.rest.keys)+Self.detail {
            guard let image=GolfAvatarFit.finite(frame.imageLandmark(joint)),let world=GolfAvatarFit.finite(frame.worldLandmark(joint)) else { continue }
            points[joint]=fit.point(image:image,depth:world.z)
            if (frame.imageLandmark(joint)?.visibility ?? 1) < 0.5 { inferred.insert(joint) }
        }
        guard Self.drawable(points) else { self=GolfAvatarPose(frame:frame); return }
        let held=GolfGrip.held(points,leftTrust:frame.imageLandmark(.leftWrist)?.visibility ?? 1,
                               rightTrust:frame.imageLandmark(.rightWrist)?.visibility ?? 1)
        for joint in [PoseJoint.leftElbow,.leftWrist,.rightElbow,.rightWrist] where held[joint] != points[joint] { inferred.insert(joint) }
        self=GolfAvatarPose(joints:held,estimated:inferred)
    }
    /// A figure measured from two cameras: every joint stands where it was measured, in all three directions.
    public init(figure: TwoViewFigure?) {
        var points:[PoseJoint:Vector3]=[:]
        for joint in Array(Self.rest.keys)+Self.detail {
            guard let figure,figure.joints.indices.contains(joint.rawValue) else { continue }
            let p=figure.joints[joint.rawValue]
            if p.x.isFinite,p.y.isFinite,p.z.isFinite { points[joint]=p }
        }
        guard Self.drawable(points) else { self=GolfAvatarPose(frame:nil); return }
        let held=GolfGrip.held(points)
        self=GolfAvatarPose(joints:held,estimated:Set([PoseJoint.leftElbow,.leftWrist,.rightElbow,.rightWrist].filter { held[$0] != points[$0] }))
    }
    private static func drawable(_ points:[PoseJoint:Vector3]) -> Bool {
        guard Self.rest.keys.allSatisfy({ points[$0] != nil }),
              let ls=points[.leftShoulder],let rs=points[.rightShoulder],let lh=points[.leftHip],let rh=points[.rightHip],
              (rh-lh).length > 0.02,let across=(rs-ls).normalized(),let up=((ls+rs)/2-(lh+rh)/2).normalized(),
              (rs-ls).length > 0.02,((ls+rs)/2-(lh+rh)/2).length > 0.05,up.cross(across).length > 0.1 else { return false }
        return true
    }
    /// Separated hands for skin binding: the standard golf pose is an animation of this mesh.
    public static var bindPose: GolfAvatarPose {
        var p=GolfAvatarPose(frame:nil).joints
        for side in [BodySide.left,.right] {
            let sign:Double=side == .left ? 1 : -1
            p[.elbow(side)]=p[.shoulder(side)]!+Vector3(sign*0.24,-0.18,0)
            p[.wrist(side)]=p[.elbow(side)]!+Vector3(sign*0.208,-0.156,0)
        }
        return GolfAvatarPose(joints:p)
    }

    public init(frame: PoseFrame?) {
        var inferred = Set<PoseJoint>()
        var limited = false
        func sample(_ j: PoseJoint) -> Vector3? {
            guard let frame, frame.detectedPersonCount == 1, let m = frame.worldLandmark(j),
                  m.position.x.isFinite, m.position.y.isFinite, m.position.z.isFinite,
                  abs(m.position.x) < 3, abs(m.position.y) < 3, abs(m.position.z) < 3,
                  (m.presence ?? 1) >= 0.5 else { inferred.insert(j); return nil }
            // The display completer marks its reconstructed coordinates as visibility=0, presence=1.
            let visibility = m.visibility ?? 1
            guard visibility >= 0.5 || (visibility == 0 && m.presence == 1) else { inferred.insert(j); return nil }
            if visibility < 0.5 { inferred.insert(j) }
            return Vector3(m.position.x,-m.position.y,-m.position.z)
        }
        let raw = Dictionary(uniqueKeysWithValues: Self.rest.keys.compactMap { j in sample(j).map { (j,$0) } })
        let observed = raw.count >= 4
        let upWorld = Vector3(0,1,0)
        func direction(_ a: PoseJoint,_ b: PoseJoint) -> Vector3? {
            guard let av = raw[a], let bv = raw[b] else { return nil }
            let d = bv-av
            guard d.length > 0.025 else { return nil }
            return d.normalized()
        }
        func cone(_ v: Vector3, around axis: Vector3, limit: Double) -> Vector3 {
            let dot = max(-1,min(1,v.dot(axis)))
            guard dot < cos(limit) else { return v }
            limited = true
            let orthogonal = (v-axis*dot).normalized() ?? axis.cross(Vector3(1,0,0)).normalized() ?? Vector3(0,0,1)
            return axis*cos(limit)+orthogonal*sin(limit)
        }
        var hipAxis = direction(.leftHip,.rightHip) ?? Vector3(-1,0,0)
        hipAxis = Vector3(hipAxis.x,0,hipAxis.z).normalized() ?? Vector3(-1,0,0)
        let restTorsoUp = Vector3(0,0.47,0.16).normalized()!
        var torsoUp = restTorsoUp
        if let ls=raw[.leftShoulder],let rs=raw[.rightShoulder],let lh=raw[.leftHip],let rh=raw[.rightHip] {
            torsoUp = ((ls+rs-lh-rh)/2).normalized() ?? torsoUp
            torsoUp = cone(torsoUp,around:upWorld,limit:70 * .pi/180)
        }
        var shoulderAxis = direction(.leftShoulder,.rightShoulder) ?? hipAxis
        shoulderAxis = (shoulderAxis-torsoUp*shoulderAxis.dot(torsoUp)).normalized() ?? hipAxis
        let projectedHip = (hipAxis-torsoUp*hipAxis.dot(torsoUp)).normalized() ?? hipAxis
        shoulderAxis = cone(shoulderAxis,around:projectedHip,limit:100 * .pi/180)
        let center = Vector3(0,0.96,0)
        let shoulderCenter = center+torsoUp*0.50
        var points: [PoseJoint:Vector3] = [
            .leftHip:center-hipAxis*0.15,.rightHip:center+hipAxis*0.15,
            .leftShoulder:shoulderCenter-shoulderAxis*0.22,.rightShoulder:shoulderCenter+shoulderAxis*0.22]
        // Sequential directions keep lengths fixed; low visibility uses the template in the current torso orientation.
        func fallback(_ a: PoseJoint,_ b: PoseJoint, axis: Vector3, up: Vector3, restUp: Vector3) -> Vector3 {
            let rest = (Self.rest[b]!-Self.rest[a]!).normalized()!
            let restAxis = Vector3(-1,0,0)
            let restForward = restUp.cross(restAxis)
            let forward = up.cross(axis).normalized() ?? Vector3(0,0,1)
            return (axis*rest.dot(restAxis)+up*rest.dot(restUp)+forward*rest.dot(restForward)).normalized()!
        }
        for (a,b,length) in Self.segments {
            let arm = [PoseJoint.leftShoulder,.leftElbow,.rightShoulder,.rightElbow].contains(a)
            var d = direction(a,b) ?? fallback(a,b,axis:arm ? shoulderAxis : hipAxis,up:arm ? torsoUp : upWorld,
                                             restUp:arm ? restTorsoUp : upWorld)
            if a == .leftElbow || a == .rightElbow || a == .leftKnee || a == .rightKnee {
                let parent: PoseJoint = a == .leftElbow ? .leftShoulder : a == .rightElbow ? .rightShoulder : a == .leftKnee ? .leftHip : .rightHip
                let upper = (points[a]!-points[parent]!).normalized()!
                d = cone(d,around:upper,limit:(arm ? 155 : 145) * .pi/180)
            }
            points[b] = points[a]!+d*length
        }
        // A stable template head follows the chest; a face landmark does not scale the skull.
        let forward = torsoUp.cross(shoulderAxis).normalized() ?? Vector3(0,0,1)
        points[.nose] = shoulderCenter+torsoUp*0.22+forward*0.04
        let floor = min(points[.leftAnkle]!.y,points[.rightAnkle]!.y)-0.10
        for key in Array(points.keys) { points[key]!.y -= floor }
        joints = GolfGrip.held(points)
        estimated = inferred
        hasObservation = observed
        constrained = limited
    }
}

public struct GolfAvatarBone: Sendable {
    public let name: String
    public let start: Vector3
    public let end: Vector3
    public let across: Vector3?
    /// This bone's length and width relative to the template the skin was bound to.
    public let lengthScale: Double
    public let widthScale: Double
    public init(_ name: String,_ start: Vector3,_ end: Vector3, across: Vector3? = nil, lengthScale: Double = 1, widthScale: Double = 1) {
        self.name=name; self.start=start; self.end=end; self.across=across; self.lengthScale=lengthScale; self.widthScale=widthScale
    }
}
public extension GolfAvatarPose {
    var bones: [GolfAvatarBone] {
        let p = joints
        let hips = (p[.leftHip]!+p[.rightHip]!)/2
        let shoulders = (p[.leftShoulder]!+p[.rightShoulder]!)/2
        let up = (shoulders-hips).normalized()!
        let across = (p[.rightShoulder]!-p[.leftShoulder]!).normalized()!
        let forward = up.cross(across).normalized()!
        let hipLine = p[.rightHip]!-p[.leftHip]!
        let hipAcross = hipLine.normalized()
        func scale(_ actual: Double,_ template: Double) -> Double { min(1.4,max(0.25,actual/template)) }
        let neck = shoulders+up*0.07
        var head = GolfAvatarBone("head",neck,p[.nose]!+up*0.11,across:across)
        if let le=p[.leftEar],let re=p[.rightEar],let axis=((le+re)/2-neck).normalized(),let ears=(re-le).normalized() {
            head = GolfAvatarBone("head",neck,neck+axis*0.262,across:ears)
        }
        var result = [GolfAvatarBone("pelvis",hips-up*0.08,hips+up*0.15,across:hipAcross,widthScale:scale(hipLine.length,0.30)),
                      GolfAvatarBone("spine",hips,shoulders,across:across,lengthScale:scale((shoulders-hips).length,0.50),
                                     widthScale:scale((p[.rightShoulder]!-p[.leftShoulder]!).length,0.44)),
                      head]
        for side in [BodySide.left,.right] {
            let name = side.rawValue
            let shoulder=p[.shoulder(side)]!,elbow=p[.elbow(side)]!,wrist=p[.wrist(side)]!
            let hip=p[.hip(side)]!,knee=p[.knee(side)]!,ankle=p[.ankle(side)]!
            let palm = (p[side == .left ? PoseJoint.leftIndex : PoseJoint.rightIndex].flatMap { ($0-wrist).normalized() }) ?? (wrist-elbow).normalized() ?? up
            var toes = forward
            if let heel=p[side == .left ? PoseJoint.leftHeel : PoseJoint.rightHeel],let tip=p[side == .left ? PoseJoint.leftFootIndex : PoseJoint.rightFootIndex],
               let along=(tip-heel).normalized() { toes = along }
            result += [GolfAvatarBone(name+"UpperArm",shoulder,elbow,across:across,lengthScale:scale((elbow-shoulder).length,0.30)),
                       GolfAvatarBone(name+"Forearm",elbow,wrist,across:across,lengthScale:scale((wrist-elbow).length,0.26)),
                       GolfAvatarBone(name+"Hand",wrist,wrist+palm*0.085,across:across),
                       GolfAvatarBone(name+"Thigh",hip,knee,across:hipAcross,lengthScale:scale((knee-hip).length,0.43)),
                       GolfAvatarBone(name+"Shin",knee,ankle,across:hipAcross,lengthScale:scale((ankle-knee).length,0.43)),
                       GolfAvatarBone(name+"Foot",ankle,ankle+toes*0.18-Vector3(0,0.025,0),across:hipAcross)]
        }
        return result
    }
}
