import XCTest
import SceneKit
import UIKit
import Metal
import simd
import AVFoundation
import PoseDetection
import Model
import Avatar
@testable import CoachMe

final class AvatarRenderingTests:XCTestCase {
    @MainActor func testBundledBlenderSkinIsBoundAndRenders() throws {
        let avatar=AvatarSceneCoordinator()
        var skin:SCNNode?
        avatar.scene.rootNode.enumerateChildNodes { node,_ in if node.skinner != nil { skin=node } }
        let node=try XCTUnwrap(skin)
        XCTAssertEqual(node.skinner?.bones.count,15)
        XCTAssertGreaterThan(node.geometry?.sources(for:.vertex).first?.vectorCount ?? 0,5000)
        avatar.camera.position=SCNVector3(2,1.4,3.4)
        avatar.camera.look(at:SCNVector3(0,0.9,0))
        let renderer=SCNRenderer(device:MTLCreateSystemDefaultDevice(),options:nil)
        renderer.scene=avatar.scene; renderer.pointOfView=avatar.camera
        XCTAssertTrue(renderer.prepare(avatar.scene,shouldAbortBlock:nil))
        _=renderer.snapshot(atTime:0,with:CGSize(width:700,height:850),antialiasingMode:.multisampling4X)
        let image=renderer.snapshot(atTime:0,with:CGSize(width:700,height:850),antialiasingMode:.multisampling4X)
        let directory=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("avatar-review")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try XCTUnwrap(image.pngData()).write(to:directory.appendingPathComponent("standard-avatar.png"))
        // Also render an opaque surface to distinguish skinning errors from glass compositing.
        let surface=try XCTUnwrap(node.geometry?.firstMaterial)
        let opacity=surface.transparency
        surface.transparency=1
        avatar.update(frame:nil,showBones:false)
        let solid=renderer.snapshot(atTime:0,with:CGSize(width:700,height:850),antialiasingMode:.multisampling4X)
        try XCTUnwrap(solid.pngData()).write(to:directory.appendingPathComponent("solid-avatar.png"))
        surface.transparency=opacity
        let library=SwingLibrary()
        if let record=library.swings.first,let cache=library.analysis(for:record),
           let frame=cache.frames.first(where:{ $0.worldLandmarks?.isEmpty == false && $0.timestampSeconds>2 }) {
            avatar.update(frame:frame,showBones:true)
            let posed=renderer.snapshot(atTime:0,with:CGSize(width:700,height:850),antialiasingMode:.multisampling4X)
            try XCTUnwrap(posed.pngData()).write(to:directory.appendingPathComponent("driven-avatar.png"))
        }
    }

    @MainActor func testSkinSidesMatchTheRig() throws {
        let url=try XCTUnwrap(Bundle.main.url(forResource:"GolfAvatar.mesh",withExtension:"json"))
        let mesh=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any])
        let names=try XCTUnwrap(mesh["boneNames"] as? [String])
        let positions=try XCTUnwrap(mesh["positions"] as? [Double])
        let weights=try XCTUnwrap(mesh["weights"] as? [Double])
        let indices=try XCTUnwrap(mesh["boneIndices"] as? [Int])
        let bind=GolfAvatarPose.bindPose.bones
        for (index,name) in names.enumerated() where name.hasPrefix("left") || name.hasPrefix("right") {
            let xs=(0..<positions.count/3).filter { indices[$0*4] == index && weights[$0*4]>0.8 }.map { positions[$0*3] }
            XCTAssertFalse(xs.isEmpty,name)
            let bone=try XCTUnwrap(bind.first { $0.name == name })
            XCTAssertEqual((xs.reduce(0,+)/Double(xs.count)).sign,((bone.start.x+bone.end.x)/2).sign,name)
        }
    }

    @MainActor func testDrivenAvatarFacesTheGolfersWay() throws {
        let avatar=AvatarSceneCoordinator()
        avatar.camera.position=SCNVector3(0,1.4,3.4)
        avatar.camera.look(at:SCNVector3(0,0.92,0))
        let renderer=SCNRenderer(device:MTLCreateSystemDefaultDevice(),options:nil)
        renderer.scene=avatar.scene; renderer.pointOfView=avatar.camera
        XCTAssertTrue(renderer.prepare(avatar.scene,shouldAbortBlock:nil))
        for (name,degrees) in [("avatar_1_face_on",0.0),("avatar_2_down_the_line",90),("avatar_3_from_behind",180)] {
            let frame=Self.frame(yaw:degrees * .pi/180)
            avatar.update(frame:frame,showBones:true)
            let chest=try XCTUnwrap(avatar.scene.rootNode.childNode(withName:"spine",recursively:true))
            let facing=SIMD3<Float>(Float(sin(degrees * .pi/180)),0,Float(cos(degrees * .pi/180)))
            let back=chest.simdWorldTransform.columns.2
            XCTAssertGreaterThan(simd_dot(simd_normalize(SIMD3<Float>(-back.x,0,-back.z)),facing),0.9,name)
            _=renderer.snapshot(atTime:0,with:CGSize(width:600,height:800),antialiasingMode:.multisampling4X)
            let image=renderer.snapshot(atTime:0,with:CGSize(width:600,height:800),antialiasingMode:.multisampling4X)
            if let dir=ProcessInfo.processInfo.environment["COACHME_SCREENSHOT_DIR"],!dir.isEmpty {
                try XCTUnwrap(image.pngData()).write(to:URL(fileURLWithPath:dir).appendingPathComponent(name+".png"))
            }
            guard degrees == 0,let dir=ProcessInfo.processInfo.environment["COACHME_SCREENSHOT_DIR"],!dir.isEmpty else { continue }
            avatar.scene.background.contents=UIColor(hex:0x0E1311)
            for (suffix,bones) in [("avatar_4_dark_bones",true),("avatar_5_dark_solid",false)] {
                avatar.update(frame:frame,showBones:bones)
                _=renderer.snapshot(atTime:0,with:CGSize(width:600,height:800),antialiasingMode:.multisampling4X)
                let dark=renderer.snapshot(atTime:0,with:CGSize(width:600,height:800),antialiasingMode:.multisampling4X)
                try XCTUnwrap(dark.pngData()).write(to:URL(fileURLWithPath:dir).appendingPathComponent(suffix+".png"))
            }
            avatar.scene.background.contents=UIColor.secondarySystemGroupedBackground
        }
    }

    /// Real clip, real MediaPipe: the video frame beside the avatar at four moments, for review by eye.
    func testRealSwingSideBySide() async throws {
        guard let dir=ProcessInfo.processInfo.environment["COACHME_SCREENSHOT_DIR"],!dir.isEmpty else { throw XCTSkip("只在截图任务里跑") }
        let url=try XCTUnwrap(Bundle(for:type(of:self)).url(forResource:"swing3s",withExtension:"mp4"))
        let asset=AVURLAsset(url:url)
        let reader=VideoAssetReader(asset:asset)
        try await reader.start(timeRange:nil)
        let detector=MediaPipePoseDetector()
        try detector.prepare()
        var frames:[PoseFrame]=[]
        while let decoded=try reader.nextFrame() {
            let r=try detector.detect(pixelBuffer:decoded.pixelBuffer,timestampMilliseconds:Int(decoded.timestampSeconds*1000))
            frames.append(PoseFrame(timestampSeconds:decoded.timestampSeconds,imageLandmarks:r.imageLandmarks,
                                    worldLandmarks:r.worldLandmarks,detectedPersonCount:r.personCount))
        }
        reader.cancel()
        let display=WorldDisplaySmoother().smooth(PoseDisplaySmoother().smooth(PoseDisplayCompleter()
            .complete(PoseSequenceSmoother().smooth(frames)))).filter { $0.worldLandmarks != nil && $0.detectedPersonCount == 1 }
        XCTAssertGreaterThan(display.count,20)
        guard !display.isEmpty else { return }
        let generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        var moments:[(PoseFrame,CGImage)]=[]
        for fraction in [0.0,0.4,0.55,0.95] {
            let frame=display[Int(Double(display.count-1)*fraction)]
            moments.append((frame,try await generator.image(at:CMTime(seconds:frame.timestampSeconds,preferredTimescale:600)).image))
        }
        try await MainActor.run {
            let avatar=AvatarSceneCoordinator()
            avatar.camera.position=SCNVector3(0,1.4,3.4)
            avatar.camera.look(at:SCNVector3(0,0.92,0))
            avatar.scene.background.contents=UIColor(hex:0x0E1311)
            let renderer=SCNRenderer(device:MTLCreateSystemDefaultDevice(),options:nil)
            renderer.scene=avatar.scene; renderer.pointOfView=avatar.camera
            let size=CGSize(width:450,height:600)
            for (index,(frame,video)) in moments.enumerated() {
                avatar.update(frame:frame,showBones:true)
                _=renderer.snapshot(atTime:0,with:size,antialiasingMode:.multisampling4X)
                let figure=renderer.snapshot(atTime:0,with:size,antialiasingMode:.multisampling4X)
                let sheet=UIGraphicsImageRenderer(size:CGSize(width:size.width*2,height:size.height)).image { _ in
                    UIColor.black.setFill(); UIRectFill(CGRect(origin:.zero,size:CGSize(width:size.width*2,height:size.height)))
                    let w=CGFloat(video.width),h=CGFloat(video.height),scale=min(size.width/w,size.height/h)
                    UIImage(cgImage:video).draw(in:CGRect(x:(size.width-w*scale)/2,y:(size.height-h*scale)/2,width:w*scale,height:h*scale))
                    figure.draw(in:CGRect(x:size.width,y:0,width:size.width,height:size.height))
                }
                try XCTUnwrap(sheet.pngData()).write(to:URL(fileURLWithPath:dir).appendingPathComponent("avatar_real_\(index+1).png"))
            }
        }
    }

    private static func frame(yaw:Double) -> PoseFrame {
        var marks=Array(repeating:Landmark(0,0,0,visibility:0,presence:0),count:33)
        for (joint,p) in GolfAvatarPose.rest {
            let x=p.x*cos(yaw)+p.z*sin(yaw),z = -p.x*sin(yaw)+p.z*cos(yaw)
            marks[joint.rawValue]=Landmark(x,-(p.y-0.96),-z,visibility:1,presence:1)
        }
        return PoseFrame(timestampSeconds:yaw+1,imageLandmarks:[],worldLandmarks:marks,detectedPersonCount:1)
    }
}
