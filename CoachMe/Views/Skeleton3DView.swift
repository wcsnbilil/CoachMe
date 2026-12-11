import SwiftUI
import SceneKit
import Model
import Avatar
import simd

@MainActor
struct Skeleton3DView: View {
    let frame: PoseFrame?
    let handedness: Handedness
    @State private var standardPose = false
    @State private var showBones = true
    /// The 3D is shown only from the filming camera: MediaPipe's depth is not reliable enough to
    /// turn the body to another view (same pros: ~40 deg shoulder turn face-on vs ~90 deg down the
    /// line). 0 = the original camera (MediaPipe -z, avatar +z).
    private let angle: Double = 0
    private let reset = 0

    var body: some View {
        VStack(spacing:10) {
            HStack {
                Text(standardPose ? "标准人形 · 准备姿势" : "动作映射")
                    .font(.caption.weight(.medium))
                Spacer()
                Toggle("骨骼",isOn:$showBones).toggleStyle(.button).font(.caption)
            }
            AvatarSceneView(frame:standardPose ? nil : frame, angle:angle, reset:reset, showBones:showBones)
                .clipShape(RoundedRectangle(cornerRadius:18))
                .accessibilityLabel("半透明三维人体，原机位回放")
            HStack(spacing:12) {
                Spacer()
                Toggle("标准姿势",isOn:$standardPose).toggleStyle(.button)
            }.font(.caption).buttonStyle(.bordered)
            Text(frame == nil || standardPose ? "标准体型与球杆示意，不代表个人动作。" : "原机位三维回放（估计）：单机位看不准前后深度，所以不提供换角度。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct AvatarSceneView: UIViewRepresentable {
    let frame: PoseFrame?
    let angle: Double
    let reset: Int
    let showBones: Bool
    /// Draws on the workbench's dark video panel instead of the grouped background.
    var darkStage = false
    /// Free rotation. Off for recorded swings: other views would show depth the single camera did not measure.
    var orbit = false
    /// The whole swing and the picture's width / height: with both, every joint is drawn where the camera saw it.
    var sequence: [PoseFrame] = []
    var aspect: Double?
    /// A figure measured from two cameras. Drawn instead of `frame`; it is true from every side.
    var figure: TwoViewFigure?

    func makeCoordinator() -> AvatarSceneCoordinator { AvatarSceneCoordinator() }
    func makeUIView(context:Context) -> SCNView {
        let view=SCNView()
        view.scene=context.coordinator.scene
        view.pointOfView=context.coordinator.camera
        view.backgroundColor=UIColor.secondarySystemGroupedBackground
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl=orbit
        view.defaultCameraController.target=SCNVector3(0,0.95,0)
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.preferredFramesPerSecond=30
        view.autoenablesDefaultLighting=false
        if darkStage {
            view.backgroundColor=UIColor(hex:0x0E1311)
            context.coordinator.scene.background.contents=UIColor(hex:0x0E1311)
        }
        return view
    }
    func updateUIView(_ view:SCNView,context:Context) {
        context.coordinator.align(to:sequence,aspect:aspect)
        view.allowsCameraControl=orbit
        if let figure { context.coordinator.update(figure:figure,showBones:showBones) }
        else { context.coordinator.update(frame:frame,showBones:showBones) }
        if context.coordinator.lastReset != reset {
            context.coordinator.lastReset=reset
            context.coordinator.camera.position=SCNVector3(Float(sin(angle)*3.4),AvatarSceneCoordinator.eyeHeight,Float(cos(angle)*3.4))
            context.coordinator.camera.look(at:SCNVector3(0,AvatarSceneCoordinator.eyeHeight,0),up:SCNVector3(0,1,0),localFront:SCNVector3(0,0,-1))
            view.pointOfView=context.coordinator.camera
        }
    }
}

@MainActor
final class AvatarSceneCoordinator {
    let scene=SCNScene()
    let camera=SCNNode()
    var lastReset = -1
    private let rig=SCNNode()
    private var boneNodes:[SCNNode]=[]
    private var innerBones:[SCNNode]=[]
    private let internalRoot=SCNNode()
    private let standardClub=SCNNode()
    private var skin:SCNMaterial?
    private let rest=GolfAvatarPose.bindPose
    private var initialized=false
    private var previousTimestamp:Double?
    private var hadFrame=false
    private(set) var fit:GolfAvatarFit?
    private var drawnFit:GolfAvatarFit?
    private var drawnFigure:TwoViewFigure?
    private var aligned:(count:Int,first:Double?,last:Double?,aspect:Double?)=(0,nil,nil,nil)
    /// Level with the golfer, like the filming camera: no downward tilt between the figure and the video.
    static let eyeHeight:Float=1.0

    init() {
        scene.background.contents=UIColor.secondarySystemGroupedBackground
        camera.camera=SCNCamera()
        camera.camera?.usesOrthographicProjection=true
        camera.camera?.orthographicScale=1.18
        camera.camera?.zNear=0.01; camera.camera?.zFar=30
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(rig)
        rig.addChildNode(internalRoot)
        scene.lightingEnvironment.contents=Self.studio()
        scene.lightingEnvironment.intensity=1.0
        addLight(position:SCNVector3(-2.2,3.2,3.6),intensity:850,color:UIColor(red:1,green:0.97,blue:0.93,alpha:1))
        addLight(position:SCNVector3(2.6,1.6,2.2),intensity:260,color:UIColor(red:0.86,green:0.92,blue:1,alpha:1))
        addLight(position:SCNVector3(1.4,2.6,-3.2),intensity:700,color:UIColor(red:0.70,green:0.85,blue:1,alpha:1))
        addFloor()
        for bone in rest.bones {
            let node=SCNNode(); node.name=bone.name; node.simdTransform=Self.transform(bone)
            rig.addChildNode(node); boneNodes.append(node)
            let length=(bone.end-bone.start).length
            let inner=SCNNode(); inner.simdTransform=Self.transform(bone)
            if !["pelvis","head"].contains(bone.name) && !bone.name.hasSuffix("Hand") && !bone.name.hasSuffix("Foot") {
                let line=SCNCapsule(capRadius:bone.name == "spine" ? 0.007 : 0.006,height:CGFloat(length))
                line.radialSegmentCount=10; line.firstMaterial=overlay(UIColor(white:1,alpha:0.85))
                let local=SCNNode(geometry:line); local.simdPosition=SIMD3<Float>(0,Float(length/2),0); local.renderingOrder=20
                inner.addChildNode(local)
            }
            if !["pelvis","spine","head"].contains(bone.name) {
                let dot=SCNSphere(radius:bone.name.hasSuffix("Hand") || bone.name.hasSuffix("Foot") ? 0.014 : 0.019)
                dot.segmentCount=20; dot.firstMaterial=overlay(UIColor(hex:0xC6F24E))
                let joint=SCNNode(geometry:dot); joint.renderingOrder=21
                inner.addChildNode(joint)
            }
            internalRoot.addChildNode(inner); innerBones.append(inner)
        }
        addStandardClub()
        loadSkin()
        update(frame:nil,showBones:true)
    }

    private func addStandardClub() {
        let pose=GolfAvatarPose(frame:nil)
        let hands=(pose.joints[.leftWrist]!+pose.joints[.rightWrist]!)/2
        let end=Vector3(0.22,0.05,0.82)
        let bone=GolfAvatarBone("demonstrationClub",hands,end)
        standardClub.simdTransform=Self.transform(bone)
        let length=(end-hands).length
        let shaft=SCNCylinder(radius:0.007,height:CGFloat(length)); shaft.radialSegmentCount=12
        shaft.firstMaterial=material(UIColor.systemGray,metal:0.6,rough:0.3)
        let rod=SCNNode(geometry:shaft); rod.position=SCNVector3(0,Float(length/2),0); standardClub.addChildNode(rod)
        let grip=SCNCylinder(radius:0.014,height:0.14); grip.firstMaterial=material(UIColor.darkGray,metal:0,rough:0.8)
        let handle=SCNNode(geometry:grip); handle.position=SCNVector3(0,0.04,0); standardClub.addChildNode(handle)
        let head=SCNBox(width:0.12,height:0.045,length:0.065,chamferRadius:0.018)
        head.firstMaterial=material(UIColor.systemGray3,metal:0.5,rough:0.3)
        let headNode=SCNNode(geometry:head); headNode.position=SCNVector3(0.04,Float(length),0); standardClub.addChildNode(headNode)
        scene.rootNode.addChildNode(standardClub)
    }

    private func addLight(position:SCNVector3,intensity:CGFloat,color:UIColor) {
        let node=SCNNode(); node.light=SCNLight(); node.light?.type = .directional
        node.light?.intensity=intensity; node.light?.color=color
        node.position=position; node.look(at:SCNVector3(0,0.95,0)); scene.rootNode.addChildNode(node)
    }
    private func material(_ color:UIColor,metal:CGFloat,rough:CGFloat) -> SCNMaterial {
        let m=SCNMaterial(); m.lightingModel = .physicallyBased; m.diffuse.contents=color
        m.metalness.contents=metal; m.roughness.contents=rough; return m
    }
    private func overlay(_ color:UIColor) -> SCNMaterial {
        let m=SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents=color
        m.readsFromDepthBuffer=false; m.writesToDepthBuffer=false; return m
    }
    private func addFloor() {
        let size=CGSize(width:256,height:256)
        let shadow=UIGraphicsImageRenderer(size:size).image { context in
            let colors=[UIColor(red:0,green:0,blue:0,alpha:0.42).cgColor,UIColor(red:0,green:0,blue:0,alpha:0.16).cgColor,
                        UIColor(red:0,green:0,blue:0,alpha:0).cgColor] as CFArray
            guard let gradient=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors,locations:[0,0.45,1]) else { return }
            context.cgContext.drawRadialGradient(gradient,startCenter:CGPoint(x:128,y:128),startRadius:0,
                                                 endCenter:CGPoint(x:128,y:128),endRadius:128,options:[])
        }
        let plane=SCNPlane(width:1.5,height:1.1)
        let m=SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents=shadow; m.writesToDepthBuffer=false; m.isDoubleSided=true
        plane.firstMaterial=m
        let node=SCNNode(geometry:plane); node.eulerAngles=SCNVector3(-Float.pi/2,0,0); node.position=SCNVector3(0,0.004,0.04)
        node.renderingOrder = -1
        scene.rootNode.addChildNode(node)
        let ring=SCNTorus(ringRadius:0.62,pipeRadius:0.003); ring.ringSegmentCount=96; ring.pipeSegmentCount=6
        let line=SCNMaterial(); line.lightingModel = .constant; line.diffuse.contents=UIColor(white:0.55,alpha:0.5)
        ring.firstMaterial=line
        let ringNode=SCNNode(geometry:ring); ringNode.position=SCNVector3(0,0.002,0)
        scene.rootNode.addChildNode(ringNode)
    }
    private static func studio() -> UIImage {
        let size=CGSize(width:64,height:128)
        return UIGraphicsImageRenderer(size:size).image { context in
            let colors=[UIColor(red:1,green:1,blue:1,alpha:1).cgColor,UIColor(red:0.62,green:0.66,blue:0.72,alpha:1).cgColor,
                        UIColor(red:0.16,green:0.17,blue:0.19,alpha:1).cgColor] as CFArray
            guard let gradient=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors,locations:[0,0.5,1]) else { return }
            context.cgContext.drawLinearGradient(gradient,start:.zero,end:CGPoint(x:0,y:size.height),options:[])
        }
    }

    private struct Mesh:Decodable {
        let boneNames:[String]
        let positions:[Float]
        let normals:[Float]
        let triangles:[UInt32]
        let weights:[Float]
        let boneIndices:[UInt16]
    }
    private func loadSkin() {
        guard let url=Bundle.main.url(forResource:"GolfAvatar.mesh",withExtension:"json"),
              let data=try? Data(contentsOf:url),let mesh=try? JSONDecoder().decode(Mesh.self,from:data),
              mesh.boneNames == rest.bones.map(\.name),mesh.positions.count % 3 == 0,
              mesh.normals.count == mesh.positions.count,mesh.weights.count == mesh.positions.count/3*4,
              mesh.boneIndices.count == mesh.weights.count else { return }
        let count=mesh.positions.count/3
        let vertices=(0..<count).map { i in SCNVector3(mesh.positions[i*3],mesh.positions[i*3+1],mesh.positions[i*3+2]) }
        let normals=(0..<count).map { i in SCNVector3(mesh.normals[i*3],mesh.normals[i*3+1],mesh.normals[i*3+2]) }
        let geometry=SCNGeometry(sources:[SCNGeometrySource(vertices:vertices),SCNGeometrySource(normals:normals)],
            elements:[SCNGeometryElement(indices:mesh.triangles,primitiveType:.triangles)])
        let skin=material(UIColor(red:0.80,green:0.84,blue:0.90,alpha:1),metal:0,rough:0.52)
        skin.shaderModifiers=[.fragment:"""
        float rim = pow(1.0 - clamp(dot(_surface.normal, _surface.view), 0.0, 1.0), 3.0);
        _output.color.rgb += vec3(0.45, 0.68, 1.0) * rim * 0.55 * _output.color.a;
        """]
        skin.transparencyMode = .dualLayer; skin.isDoubleSided=false
        skin.writesToDepthBuffer=true
        self.skin=skin
        geometry.firstMaterial=skin
        let weights=SCNGeometrySource(data:mesh.weights.withUnsafeBytes { Data($0) },semantic:.boneWeights,
            vectorCount:count,usesFloatComponents:true,componentsPerVector:4,bytesPerComponent:4,dataOffset:0,dataStride:16)
        let indices=SCNGeometrySource(data:mesh.boneIndices.withUnsafeBytes { Data($0) },semantic:.boneIndices,
            vectorCount:count,usesFloatComponents:false,componentsPerVector:4,bytesPerComponent:2,dataOffset:0,dataStride:8)
        let node=SCNNode(geometry:geometry)
        node.skinner=SCNSkinner(baseGeometry:geometry,bones:boneNodes,
            boneInverseBindTransforms:rest.bones.map { NSValue(scnMatrix4:SCNMatrix4(simd_inverse(Self.transform($0)))) },
            boneWeights:weights,boneIndices:indices)
        node.skinner?.skeleton=rig
        node.renderingOrder=10
        rig.addChildNode(node)
    }
    func align(to sequence:[PoseFrame],aspect:Double?) {
        let key=(count:sequence.count,first:sequence.first?.timestampSeconds,last:sequence.last?.timestampSeconds,aspect:aspect)
        guard key != aligned else { return }
        aligned=key
        fit=aspect.flatMap { GolfAvatarFit(frames:sequence,aspect:$0) }
    }
    func use(_ fit:GolfAvatarFit?) { self.fit=fit }
    func update(frame:PoseFrame?,showBones:Bool) {
        internalRoot.isHidden = !showBones
        skin?.transparency = showBones ? 0.42 : 1
        standardClub.isHidden = frame != nil
        if drawnFigure != nil { drawnFigure=nil; initialized=false }
        guard !initialized || frame?.timestampSeconds != previousTimestamp || hadFrame != (frame != nil) || drawnFit != fit else{return}
        initialized=true
        previousTimestamp=frame?.timestampSeconds; hadFrame=frame != nil; drawnFit=fit
        let pose=GolfAvatarPose(frame:frame,fit:fit)
        SCNTransaction.begin(); SCNTransaction.animationDuration=0
        for (index,bone) in pose.bones.enumerated() {
            boneNodes[index].simdTransform=Self.posed(bone)
            innerBones[index].simdTransform=Self.posed(bone)
        }
        SCNTransaction.commit()
    }
    func update(figure:TwoViewFigure,showBones:Bool) {
        internalRoot.isHidden = !showBones
        skin?.transparency = showBones ? 0.42 : 1
        standardClub.isHidden=true
        guard drawnFigure != figure else { return }
        drawnFigure=figure; initialized=false
        SCNTransaction.begin(); SCNTransaction.animationDuration=0
        for (index,bone) in GolfAvatarPose(figure:figure).bones.enumerated() {
            boneNodes[index].simdTransform=Self.posed(bone)
            innerBones[index].simdTransform=Self.posed(bone)
        }
        SCNTransaction.commit()
    }
    static func transform(_ bone:GolfAvatarBone) -> simd_float4x4 {
        let start=SIMD3<Float>(Float(bone.start.x),Float(bone.start.y),Float(bone.start.z))
        let end=SIMD3<Float>(Float(bone.end.x),Float(bone.end.y),Float(bone.end.z))
        if let across=bone.across {
            let y=simd_normalize(end-start)
            let rawX=SIMD3<Float>(Float(across.x),Float(across.y),Float(across.z))
            let projected=rawX-y*simd_dot(rawX,y)
            if simd_length(projected)>0.0001 {
                let x=simd_normalize(projected),z=simd_cross(x,y)
                return simd_float4x4(columns:(SIMD4<Float>(x,0),SIMD4<Float>(y,0),SIMD4<Float>(z,0),SIMD4<Float>(start,1)))
            }
        }
        let q=simd_quatf(from:SIMD3<Float>(0,1,0),to:simd_normalize(end-start))
        var matrix=simd_float4x4(q); matrix.columns.3=SIMD4<Float>(start,1); return matrix
    }
    /// The bind transform stretched to the filmed golfer's own proportions.
    static func posed(_ bone:GolfAvatarBone) -> simd_float4x4 {
        var matrix=transform(bone)
        matrix.columns.0 *= Float(bone.widthScale); matrix.columns.1 *= Float(bone.lengthScale)
        return matrix
    }
}
