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
        let display=WorldDisplaySmoother().smooth(PoseDisplaySmoother().smooth(frames))
            .filter { $0.worldLandmarks != nil && $0.detectedPersonCount == 1 }
        XCTAssertGreaterThan(display.count,20)
        guard !display.isEmpty else { return }
        let generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        var moments:[(PoseFrame,CGImage)]=[]
        for fraction in [0.0,0.2,0.38,0.5,0.7,0.95] {
            let frame=display[Int(Double(display.count-1)*fraction)]
            moments.append((frame,try await generator.image(at:CMTime(seconds:frame.timestampSeconds,preferredTimescale:600)).image))
        }
        let picture=CGSize(width:moments[0].1.width,height:moments[0].1.height)
        let fit=try XCTUnwrap(GolfAvatarFit(frames:display,aspect:Double(picture.width/picture.height)))
        for frame in display {
            let pose=GolfAvatarPose(frame:frame,fit:fit)
            XCTAssertLessThanOrEqual((pose.joints[.leftWrist]!-pose.joints[.rightWrist]!).length,GolfGrip.widest+1e-9)
            for joint in [PoseJoint.leftWrist,.rightWrist,.leftElbow,.rightElbow,.leftKnee,.rightAnkle] where !held(joint,pose) {
                let seen=try XCTUnwrap(frame.imageLandmark(joint)).position
                let placed=try XCTUnwrap(pose.joints[joint])
                let drawn=fit.image(of:placed)
                XCTAssertEqual(drawn.x,seen.x,accuracy:1e-6); XCTAssertEqual(drawn.y,seen.y,accuracy:1e-6)
            }
        }
        try await MainActor.run {
            let avatar=AvatarSceneCoordinator()
            avatar.use(fit)
            let renderer=SCNRenderer(device:MTLCreateSystemDefaultDevice(),options:nil)
            renderer.scene=avatar.scene; renderer.pointOfView=avatar.camera
            let panel=CGSize(width:640,height:(640*picture.height/picture.width).rounded())
            let stage=CGSize(width:(panel.height*0.8).rounded(),height:panel.height)
            let centre=fit.point(image:Vector3(0.5,0.5,0),depth:0)
            for (index,(frame,video)) in moments.enumerated() {
                avatar.update(frame:frame,showBones:true)
                avatar.scene.background.contents=UIColor.black
                avatar.camera.camera?.orthographicScale=0.5/fit.heightsPerMetre
                avatar.camera.position=SCNVector3(Float(centre.x),Float(centre.y),5)
                avatar.camera.look(at:SCNVector3(Float(centre.x),Float(centre.y),0))
                _=renderer.snapshot(atTime:0,with:panel,antialiasingMode:.multisampling4X)
                let matched=renderer.snapshot(atTime:0,with:panel,antialiasingMode:.multisampling4X)
                avatar.scene.background.contents=UIColor(hex:0x0E1311)
                avatar.camera.camera?.orthographicScale=1.18
                avatar.camera.position=SCNVector3(0,AvatarSceneCoordinator.eyeHeight,3.4)
                avatar.camera.look(at:SCNVector3(0,AvatarSceneCoordinator.eyeHeight,0))
                _=renderer.snapshot(atTime:0,with:stage,antialiasingMode:.multisampling4X)
                let alone=renderer.snapshot(atTime:0,with:stage,antialiasingMode:.multisampling4X)
                let sheet=CGSize(width:panel.width*2+stage.width,height:panel.height)
                let image=UIGraphicsImageRenderer(size:sheet).image { _ in
                    let footage=UIImage(cgImage:video)
                    footage.draw(in:CGRect(origin:.zero,size:panel))
                    footage.draw(in:CGRect(x:panel.width,y:0,width:panel.width,height:panel.height))
                    matched.draw(in:CGRect(x:panel.width,y:0,width:panel.width,height:panel.height),blendMode:.screen,alpha:0.85)
                    alone.draw(in:CGRect(x:panel.width*2,y:0,width:stage.width,height:stage.height))
                }
                try XCTUnwrap(image.pngData()).write(to:URL(fileURLWithPath:dir).appendingPathComponent("avatar_real_\(index+1).png"))
            }
        }
    }

    /// A figure fused from a face-on and a down-the-line swing (numbers from `tools/avatar/fuse.py`), walked around.
    @MainActor func testTwoViewFigureFromEveryAngle() throws {
        struct Fixture:Decodable { let seconds:[Double]; let joints:[[[Double]]] }
        let url=try XCTUnwrap(Bundle(for:type(of:self)).url(forResource:"two_view_figure",withExtension:"json"))
        let fixture=try JSONDecoder().decode(Fixture.self,from:Data(contentsOf:url))
        let figures=zip(fixture.seconds,fixture.joints).map { TwoViewFigure(timestampSeconds:$0,joints:$1.map { Vector3($0[0],$0[1],$0[2]) }) }
        XCTAssertGreaterThan(figures.count,20)
        for figure in figures {
            let pose=GolfAvatarPose(figure:figure)
            XCTAssertTrue(pose.hasObservation,"\(figure.timestampSeconds)")
            for joint in GolfAvatarPose.rest.keys where !held(joint,pose) { XCTAssertEqual(pose.joints[joint],figure.joints[joint.rawValue]) }
            XCTAssertLessThanOrEqual((pose.joints[.leftWrist]!-pose.joints[.rightWrist]!).length,GolfGrip.widest+1e-9)
            XCTAssertTrue(pose.bones.allSatisfy { $0.lengthScale.isFinite && $0.start.x.isFinite && $0.end.z.isFinite })
        }
        let avatar=AvatarSceneCoordinator()
        let renderer=SCNRenderer(device:MTLCreateSystemDefaultDevice(),options:nil)
        renderer.scene=avatar.scene; renderer.pointOfView=avatar.camera
        avatar.scene.background.contents=UIColor(hex:0x0E1311)
        let tile=CGSize(width:300,height:380)
        let angles:[Double]=[0,45,90,180,270]
        var sheets:[UIImage]=[]
        for fraction in [0.0,0.3,0.55,0.75,1.0] {
            avatar.update(figure:figures[Int(Double(figures.count-1)*fraction)],showBones:true)
            var tiles:[UIImage]=[]
            for degrees in angles {
                let yaw=degrees * .pi/180
                avatar.camera.position=SCNVector3(Float(sin(yaw)*3.4),AvatarSceneCoordinator.eyeHeight,Float(cos(yaw)*3.4))
                avatar.camera.look(at:SCNVector3(0,AvatarSceneCoordinator.eyeHeight,0),up:SCNVector3(0,1,0),localFront:SCNVector3(0,0,-1))
                _=renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X)
                tiles.append(renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X))
            }
            avatar.camera.position=SCNVector3(0,4.4,0.001)
            avatar.camera.look(at:SCNVector3(0,0,0),up:SCNVector3(0,0,-1),localFront:SCNVector3(0,0,-1))
            _=renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X)
            tiles.append(renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X))
            sheets.append(UIGraphicsImageRenderer(size:CGSize(width:tile.width*CGFloat(tiles.count),height:tile.height)).image { _ in
                for (index,image) in tiles.enumerated() { image.draw(in:CGRect(x:tile.width*CGFloat(index),y:0,width:tile.width,height:tile.height)) }
            })
        }
        guard let dir=ProcessInfo.processInfo.environment["COACHME_SCREENSHOT_DIR"],!dir.isEmpty else { return }
        let all=UIGraphicsImageRenderer(size:CGSize(width:tile.width*CGFloat(angles.count+1),height:tile.height*CGFloat(sheets.count))).image { _ in
            for (index,sheet) in sheets.enumerated() { sheet.draw(at:CGPoint(x:0,y:tile.height*CGFloat(index))) }
        }
        try XCTUnwrap(all.pngData()).write(to:URL(fileURLWithPath:dir).appendingPathComponent("avatar_turn.png"))
    }

    /// One real down-the-line video, the unseen direction filled in from professional swings: the video frame, the
    /// figure from the filming angle, then walked around. Uses SwingNet's phases when it finds all seven.
    func testLearnedFigureFromOneRealVideo() async throws {
        let url=try XCTUnwrap(Bundle(for:type(of:self)).url(forResource:"swing3s",withExtension:"mp4"))
        let asset=AVURLAsset(url:url)
        let analyzer=SwingAnalyzer(detector:MediaPipePoseDetector(),phaseDetector:SwingNetPhaseDetector())
        let frames=try await analyzer.analyse(asset:asset,timeRange:nil) { _ in }
        var keyframes=await analyzer.keyframes
        let found=SwingPhase.allCases.filter { keyframes.keyframe(for:$0) != nil }
        let size=try await BetaAnalysisRunner.presentedSize(asset)
        if found.count < SwingPhase.allCases.count {
            let start=try XCTUnwrap(frames.first).timestampSeconds,end=try XCTUnwrap(frames.last).timestampSeconds
            keyframes=SwingPhase.allCases.enumerated().map {
                Keyframe(phase:$1,timestampSeconds:start+(end-start)*Double($0)/Double(SwingPhase.allCases.count-1))
            }
        }
        let filmed=await TwoViewReplay.Filmed(frames:frames,keyframes:keyframes,aspect:size.width/size.height)
        let made=await TwoViewReplay.learned(filmed,camera:.downTheLine,handedness:.rightHanded)
        let learned=try XCTUnwrap(made)
        XCTAssertGreaterThan(learned.figures.count,10)
        guard let dir=ProcessInfo.processInfo.environment["COACHME_SCREENSHOT_DIR"],!dir.isEmpty else { return }
        let generator=AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform=true
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        var moments:[(TwoViewFigure,CGImage)]=[]
        for fraction in [0.0,0.25,0.5,0.7,0.85,1.0] {
            let figure=learned.figures[Int(Double(learned.figures.count-1)*fraction)]
            moments.append((figure,try await generator.image(at:CMTime(seconds:figure.timestampSeconds,preferredTimescale:600)).image))
        }
        let name=found.count == SwingPhase.allCases.count ? "avatar_learned.png" : "avatar_learned_even_phases_\(found.count)_of_7_found.png"
        try await MainActor.run {
            let avatar=AvatarSceneCoordinator()
            let renderer=SCNRenderer(device:MTLCreateSystemDefaultDevice(),options:nil)
            renderer.scene=avatar.scene; renderer.pointOfView=avatar.camera
            avatar.scene.background.contents=UIColor(hex:0x0E1311)
            let tile=CGSize(width:300,height:380)
            let yaws:[Double]=[learned.cameraYaw,learned.cameraYaw + .pi/4,0,.pi,learned.cameraYaw + .pi]
            var rows:[UIImage]=[]
            for (figure,video) in moments {
                avatar.update(figure:figure,showBones:true)
                var tiles:[UIImage]=[]
                for yaw in yaws {
                    avatar.camera.position=SCNVector3(Float(sin(yaw)*3.4),AvatarSceneCoordinator.eyeHeight,Float(cos(yaw)*3.4))
                    avatar.camera.look(at:SCNVector3(0,AvatarSceneCoordinator.eyeHeight,0),up:SCNVector3(0,1,0),localFront:SCNVector3(0,0,-1))
                    _=renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X)
                    tiles.append(renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X))
                }
                avatar.camera.position=SCNVector3(0,4.4,0.001)
                avatar.camera.look(at:SCNVector3(0,0,0),up:SCNVector3(0,0,-1),localFront:SCNVector3(0,0,-1))
                _=renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X)
                tiles.append(renderer.snapshot(atTime:0,with:tile,antialiasingMode:.multisampling4X))
                let footage=UIImage(cgImage:video)
                let shown=CGSize(width:(tile.height*footage.size.width/footage.size.height).rounded(),height:tile.height)
                rows.append(UIGraphicsImageRenderer(size:CGSize(width:shown.width+tile.width*CGFloat(tiles.count),height:tile.height)).image { _ in
                    footage.draw(in:CGRect(origin:.zero,size:shown))
                    for (index,image) in tiles.enumerated() { image.draw(in:CGRect(x:shown.width+tile.width*CGFloat(index),y:0,width:tile.width,height:tile.height)) }
                })
            }
            let width=rows.map(\.size.width).max() ?? 0
            let all=UIGraphicsImageRenderer(size:CGSize(width:width,height:tile.height*CGFloat(rows.count))).image { _ in
                for (index,row) in rows.enumerated() { row.draw(at:CGPoint(x:0,y:tile.height*CGFloat(index))) }
            }
            try XCTUnwrap(all.pngData()).write(to:URL(fileURLWithPath:dir).appendingPathComponent(name))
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
    /// An arm joint the grip moved to keep both hands on the club.
    private func held(_ joint:PoseJoint,_ pose:GolfAvatarPose) -> Bool {
        [PoseJoint.leftElbow,.leftWrist,.rightElbow,.rightWrist].contains(joint) && pose.estimated.contains(joint)
    }
}
