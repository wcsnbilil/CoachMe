import XCTest
@testable import Model
@testable import Avatar

final class GolfAvatarPoseTests:XCTestCase {
    func testTemplateIsCompleteFiniteAndHasFixedLimbLengths() {
        let pose=GolfAvatarPose(frame:nil)
        XCTAssertEqual(pose.joints.count,13)
        XCTAssertFalse(pose.hasObservation)
        checkLengths(pose)
        XCTAssertEqual(pose.bones.count,15)
    }
    func testMissingLegAndInvalidCoordinatesStillProduceCompleteModel() {
        var marks=Array(repeating:Landmark(.nan,.infinity,0,visibility:0,presence:0),count:33)
        for (j,p) in GolfAvatarPose.rest where j != .leftKnee && j != .leftAnkle {
            marks[j.rawValue]=Landmark(p.x,-p.y,-p.z,visibility:1,presence:1)
        }
        let frame=PoseFrame(timestampSeconds:1,imageLandmarks:[],worldLandmarks:marks,detectedPersonCount:1)
        let pose=GolfAvatarPose(frame:frame)
        XCTAssertTrue(pose.hasObservation)
        XCTAssertTrue(pose.estimated.contains(.leftAnkle))
        checkLengths(pose)
        // Input landmarks and measurement confidence remain untouched.
        XCTAssertTrue(frame.worldLandmark(.leftAnkle)!.position.x.isNaN)
    }
    func testExtremeScaleCannotStretchBodyAndMappingIsSeekOrderIndependent() {
        let marks: [Landmark] = (0..<33).map { index in
            Landmark(Double(index%3)-1,Double(index%5)*0.5-1,Double(index%7)*0.3-1,visibility:1,presence:1)
        }
        let frame=PoseFrame(timestampSeconds:2,imageLandmarks:[],worldLandmarks:marks,detectedPersonCount:1)
        let first=GolfAvatarPose(frame:frame)
        _=GolfAvatarPose(frame:nil)
        XCTAssertEqual(first.joints,GolfAvatarPose(frame:frame).joints)
        checkLengths(first)
        XCTAssertEqual((first.joints[.leftShoulder]!-first.joints[.rightShoulder]!).length,0.44,accuracy:1e-6)
        XCTAssertEqual((first.joints[.leftHip]!-first.joints[.rightHip]!).length,0.30,accuracy:1e-6)
    }
    func testMultiplePeopleFallBackToTemplate() {
        let frame=PoseFrame(timestampSeconds:1,imageLandmarks:[],worldLandmarks:[],detectedPersonCount:2)
        XCTAssertEqual(GolfAvatarPose(frame:frame).joints,GolfAvatarPose(frame:nil).joints)
    }
    func testTemplateIsAnatomicallyHanded() {
        let pose=GolfAvatarPose(frame:nil)
        XCTAssertGreaterThan(pose.joints[.leftShoulder]!.x,pose.joints[.rightShoulder]!.x)
        XCTAssertGreaterThan(pose.joints[.leftHip]!.x,pose.joints[.rightHip]!.x)
        XCTAssertGreaterThan(Self.forward(pose).z,0.9)
        XCTAssertGreaterThan(GolfAvatarPose.bindPose.joints[.leftWrist]!.x,0.4)
    }
    func testChestFeetAndHeadFaceWhereTheGolferFaces() {
        for degrees in stride(from:0.0,to:360,by:45) {
            let yaw=degrees * .pi/180
            let facing=Vector3(sin(yaw),0,cos(yaw))
            let pose=GolfAvatarPose(frame:Self.frame(yaw:yaw))
            XCTAssertGreaterThan(Self.forward(pose).dot(facing),0.9,"yaw \(degrees)")
            let torso=TorsoFrame.make(leftHip:pose.joints[.leftHip]!,rightHip:pose.joints[.rightHip]!,
                                      leftShoulder:pose.joints[.leftShoulder]!,rightShoulder:pose.joints[.rightShoulder]!)!
            XCTAssertGreaterThan(torso.forward.dot(facing),0.9,"yaw \(degrees)")
            let shoulders=(pose.joints[.leftShoulder]!+pose.joints[.rightShoulder]!)/2
            XCTAssertGreaterThan((pose.joints[.nose]!-shoulders).dot(facing),0,"yaw \(degrees)")
            for name in ["leftFoot","rightFoot"] {
                let foot=pose.bones.first { $0.name == name }!
                XCTAssertGreaterThan((foot.end-foot.start).dot(facing),0.1,"\(name) yaw \(degrees)")
            }
        }
    }
    func testHiddenArmsFallBackInFrontOfTheChest() {
        for degrees in [0.0,90,180,270] {
            let yaw=degrees * .pi/180
            let facing=Vector3(sin(yaw),0,cos(yaw))
            let hidden:Set<PoseJoint>=[.leftElbow,.rightElbow,.leftWrist,.rightWrist]
            let pose=GolfAvatarPose(frame:Self.frame(yaw:yaw,hidden:hidden))
            for side in [BodySide.left,.right] {
                XCTAssertTrue(pose.estimated.contains(.wrist(side)))
                XCTAssertGreaterThan((pose.joints[.wrist(side)]!-pose.joints[.shoulder(side)]!).dot(facing),0.1,"\(side) yaw \(degrees)")
            }
        }
    }
    /// MediaPipe world landmarks (x right, y down, z away from the camera) of the template turned by `yaw`.
    private static func frame(yaw:Double,hidden:Set<PoseJoint>=[]) -> PoseFrame {
        var marks=Array(repeating:Landmark(0,0,0,visibility:0,presence:0),count:33)
        for (j,p) in GolfAvatarPose.rest where !hidden.contains(j) {
            let x=p.x*cos(yaw)+p.z*sin(yaw),z = -p.x*sin(yaw)+p.z*cos(yaw)
            marks[j.rawValue]=Landmark(x,-(p.y-0.96),-z,visibility:1,presence:1)
        }
        return PoseFrame(timestampSeconds:1,imageLandmarks:[],worldLandmarks:marks,detectedPersonCount:1)
    }
    private static func forward(_ pose:GolfAvatarPose) -> Vector3 {
        let p=pose.joints
        let up=((p[.leftShoulder]!+p[.rightShoulder]!)/2-(p[.leftHip]!+p[.rightHip]!)/2).normalized()!
        let across=(p[.rightShoulder]!-p[.leftShoulder]!).normalized()!
        return up.cross(across).normalized()!
    }
    func testFittedFigureStandsExactlyWhereTheCameraSawEachJoint() throws {
        let aspect=16.0/9
        let frames=(0..<9).map { Self.filmed(yaw:Double($0)*0.3,time:Double($0)/30,aspect:aspect) }
        let fit=try XCTUnwrap(GolfAvatarFit(frames:frames,aspect:aspect))
        XCTAssertEqual(fit.heightsPerMetre,0.4,accuracy:1e-9)
        XCTAssertEqual(fit.originX,0.3,accuracy:1e-9)
        for frame in frames {
            let pose=GolfAvatarPose(frame:frame,fit:fit)
            XCTAssertTrue(pose.hasObservation)
            XCTAssertEqual(pose.bones.count,15)
            for joint in GolfAvatarPose.rest.keys {
                let seen=frame.imageLandmark(joint)!.position,drawn=fit.image(of:pose.joints[joint]!)
                XCTAssertEqual(drawn.x,seen.x,accuracy:1e-9,"\(joint)")
                XCTAssertEqual(drawn.y,seen.y,accuracy:1e-9,"\(joint)")
            }
            XCTAssertTrue(pose.bones.allSatisfy { $0.lengthScale.isFinite && $0.widthScale.isFinite && $0.start.x.isFinite && $0.end.y.isFinite })
        }
    }
    func testHiddenJointsStillFollowTheCamera() throws {
        let aspect=0.5625
        var frame=Self.filmed(yaw:1.2,time:0,aspect:aspect)
        var image=frame.imageLandmarks
        image[PoseJoint.leftWrist.rawValue].visibility=0.05
        frame=PoseFrame(timestampSeconds:0,imageLandmarks:image,worldLandmarks:frame.worldLandmarks,detectedPersonCount:1)
        let fit=try XCTUnwrap(GolfAvatarFit(frames:[frame],aspect:aspect))
        let pose=GolfAvatarPose(frame:frame,fit:fit)
        XCTAssertTrue(pose.estimated.contains(.leftWrist))
        XCTAssertEqual(fit.image(of:pose.joints[.leftWrist]!).x,image[PoseJoint.leftWrist.rawValue].position.x,accuracy:1e-9)
    }
    func testTemplateBonesKeepTheBoundSize() {
        for bone in GolfAvatarPose(frame:nil).bones+GolfAvatarPose.bindPose.bones {
            XCTAssertEqual(bone.lengthScale,1,accuracy:1e-6,bone.name)
            XCTAssertEqual(bone.widthScale,1,accuracy:1e-6,bone.name)
        }
    }
    func testWithoutAFitOrWithAMissingJointTheFigureFallsBack() {
        let frame=Self.filmed(yaw:0.4,time:0,aspect:1)
        XCTAssertEqual(GolfAvatarPose(frame:frame,fit:nil).joints,GolfAvatarPose(frame:frame).joints)
        var image=frame.imageLandmarks
        image[PoseJoint.rightKnee.rawValue]=Landmark(.nan,0,0)
        let broken=PoseFrame(timestampSeconds:0,imageLandmarks:image,worldLandmarks:frame.worldLandmarks,detectedPersonCount:1)
        let fit=GolfAvatarFit(aspect:1,heightsPerMetre:0.4,originX:0.5,floorY:0.9)
        XCTAssertEqual(GolfAvatarPose(frame:broken,fit:fit).joints,GolfAvatarPose(frame:broken).joints)
        XCTAssertNil(GolfAvatarFit(frames:[],aspect:1))
        XCTAssertNil(GolfAvatarFit(frames:[frame],aspect:0))
    }
    /// The template turned by `yaw`, filmed with its hips at image (0.3, 0.5) and 0.4 picture heights per metre.
    private static func filmed(yaw:Double,time:Double,aspect:Double) -> PoseFrame {
        var image=Array(repeating:Landmark(.nan,.nan,.nan,visibility:0,presence:0),count:33)
        var world=image
        var body=GolfAvatarPose.rest
        body[.leftEar]=Vector3(0.08,1.62,0.14); body[.rightEar]=Vector3(-0.08,1.62,0.14)
        body[.leftIndex]=Vector3(0.03,0.85,0.36); body[.rightIndex]=Vector3(-0.03,0.85,0.38)
        body[.leftHeel]=Vector3(0.23,0.02,-0.05); body[.rightHeel]=Vector3(-0.23,0.02,-0.05)
        body[.leftFootIndex]=Vector3(0.25,0.02,0.16); body[.rightFootIndex]=Vector3(-0.25,0.02,0.16)
        for (j,p) in body {
            let x=p.x*cos(yaw)+p.z*sin(yaw),z = -p.x*sin(yaw)+p.z*cos(yaw),y=p.y-0.96
            world[j.rawValue]=Landmark(x,-y,-z,visibility:1,presence:1)
            image[j.rawValue]=Landmark(0.3+x*0.4/aspect,0.5-y*0.4,0,visibility:1,presence:1)
        }
        return PoseFrame(timestampSeconds:time,imageLandmarks:image,worldLandmarks:world,detectedPersonCount:1)
    }
    private func checkLengths(_ pose:GolfAvatarPose,file:StaticString=#filePath,line:UInt=#line) {
        for (a,b,length) in GolfAvatarPose.segments {
            XCTAssertEqual((pose.joints[b]!-pose.joints[a]!).length,length,accuracy:1e-6,file:file,line:line)
        }
        XCTAssertTrue(pose.joints.values.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite },file:file,line:line)
    }
}
