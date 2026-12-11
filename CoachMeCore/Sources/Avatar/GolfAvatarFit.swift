import Foundation
import Model

/// Where the filmed golfer stands in the picture and how large they are, measured once per swing,
/// so the figure can be drawn joint for joint over the video from the camera that filmed it.
public struct GolfAvatarFit: Sendable, Equatable {
    /// Picture width divided by picture height.
    public let aspect: Double
    /// Picture heights covered by one metre of the golfer's body.
    public let heightsPerMetre: Double
    /// Image x that the figure's x = 0 stands on.
    public let originX: Double
    /// Image y of the ground under the feet.
    public let floorY: Double

    public init(aspect: Double, heightsPerMetre: Double, originX: Double, floorY: Double) {
        self.aspect = aspect; self.heightsPerMetre = heightsPerMetre; self.originX = originX; self.floorY = floorY
    }

    static let measured: [(PoseJoint, PoseJoint)] = [
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
        (.leftShoulder, .rightShoulder), (.leftHip, .rightHip), (.leftShoulder, .leftHip), (.rightShoulder, .rightHip)]
    static let feet: [PoseJoint] = [.leftHeel, .rightHeel, .leftFootIndex, .rightFootIndex]

    public init?(frames: [PoseFrame], aspect: Double) {
        guard aspect.isFinite, aspect > 0 else { return nil }
        var scales: [Double] = [], centres: [Double] = [], floors: [Double] = []
        for frame in frames where frame.detectedPersonCount == 1 {
            var image = 0.0, world = 0.0, complete = true
            for (a, b) in Self.measured {
                guard let ia = Self.finite(frame.imageLandmark(a)), let ib = Self.finite(frame.imageLandmark(b)),
                      let wa = Self.finite(frame.worldLandmark(a)), let wb = Self.finite(frame.worldLandmark(b)) else { complete = false; break }
                image += (((ib.x - ia.x) * aspect) * ((ib.x - ia.x) * aspect) + (ib.y - ia.y) * (ib.y - ia.y)).squareRoot()
                world += ((wb.x - wa.x) * (wb.x - wa.x) + (wb.y - wa.y) * (wb.y - wa.y)).squareRoot()
            }
            let soles = Self.feet.compactMap { Self.finite(frame.imageLandmark($0))?.y }
            guard complete, world > Vector3.degenerateLengthThreshold, image > Vector3.degenerateLengthThreshold,
                  let lh = Self.finite(frame.imageLandmark(.leftHip)), let rh = Self.finite(frame.imageLandmark(.rightHip)),
                  let sole = soles.max() else { continue }
            scales.append(image / world); centres.append((lh.x + rh.x) / 2); floors.append(sole)
        }
        guard let scale = Self.median(scales), let centre = Self.median(centres), let floor = Self.median(floors) else { return nil }
        self.init(aspect: aspect, heightsPerMetre: scale, originX: centre, floorY: floor)
    }

    /// The figure's coordinates (metres, x to the picture's right, y up, z towards the camera) of a
    /// point seen at `image` whose estimated depth is `depth` metres behind the hips.
    public func point(image: Vector3, depth: Double) -> Vector3 {
        Vector3((image.x - originX) * aspect / heightsPerMetre, (floorY - image.y) / heightsPerMetre, -depth)
    }

    /// Back to normalised image coordinates: what the original camera sees of a figure point.
    public func image(of point: Vector3) -> (x: Double, y: Double) {
        (point.x * heightsPerMetre / aspect + originX, floorY - point.y * heightsPerMetre)
    }

    static func finite(_ mark: Landmark?) -> Vector3? {
        guard let p = mark?.position, p.x.isFinite, p.y.isFinite, p.z.isFinite else { return nil }
        return p
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
