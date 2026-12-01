import Foundation
import SceneKit
import simd
import UIKit
import AstroCore

/// Classic cute flying-saucer mesh (dome, disc, soft rim lights). Unit disc radius is 1.
enum UFOVisuals {
    static func saucer() -> SCNNode {
        let n = SCNNode()
        n.name = "saucer"

        // Shallow metallic disc — the familiar "hubcap" body.
        let disc = SCNSphere(radius: 1)
        disc.segmentCount = 32
        let discN = SCNNode(geometry: disc)
        discN.name = "disc"
        discN.simdScale = SIMD3<Float>(1.0, 0.13, 1.0)
        discN.geometry?.firstMaterial = pbr(
            albedo: UIColor(red: 0.78, green: 0.82, blue: 0.88, alpha: 1),
            roughness: 0.28, metalness: 0.78,
            emit: UIColor(red: 0.45, green: 0.62, blue: 0.8, alpha: 1), emitInt: 0.07)
        n.addChildNode(discN)

        // Lip around the equator, slightly brighter.
        let lip = SCNTorus(ringRadius: 0.92, pipeRadius: 0.045)
        lip.ringSegmentCount = 36
        lip.pipeSegmentCount = 10
        let lipN = SCNNode(geometry: lip)
        lipN.geometry?.firstMaterial = pbr(
            albedo: UIColor(red: 0.70, green: 0.76, blue: 0.84, alpha: 1),
            roughness: 0.22, metalness: 0.85,
            emit: UIColor(red: 0.55, green: 0.75, blue: 1.0, alpha: 1), emitInt: 0.10)
        n.addChildNode(lipN)

        // Cute glass dome on top.
        let dome = SCNSphere(radius: 0.42)
        dome.segmentCount = 20
        let domeN = SCNNode(geometry: dome)
        domeN.name = "dome"
        domeN.simdPosition = SIMD3<Float>(0, 0.22, 0)
        domeN.geometry?.firstMaterial = pbr(
            albedo: UIColor(red: 0.55, green: 0.85, blue: 1.0, alpha: 0.85),
            roughness: 0.08, metalness: 0.15,
            emit: UIColor(red: 0.45, green: 0.85, blue: 1.0, alpha: 1), emitInt: 0.35)
        n.addChildNode(domeN)

        // Shallow underside bump.
        let belly = SCNSphere(radius: 0.28)
        belly.segmentCount = 12
        let bellyN = SCNNode(geometry: belly)
        bellyN.simdPosition = SIMD3<Float>(0, -0.08, 0)
        bellyN.simdScale = SIMD3<Float>(1.5, 0.45, 1.5)
        bellyN.geometry?.firstMaterial = pbr(
            albedo: UIColor(white: 0.45, alpha: 1),
            roughness: 0.4, metalness: 0.6,
            emit: UIColor(red: 0.3, green: 0.4, blue: 0.5, alpha: 1), emitInt: 0.05)
        n.addChildNode(bellyN)

        // Soft glowing lights around the rim.
        let count = 10
        for i in 0..<count {
            let a = Float(i) / Float(count) * 2 * .pi
            let hue = (i % 2 == 0)
                ? UIColor(red: 1.0, green: 0.82, blue: 0.35, alpha: 1)
                : UIColor(red: 0.45, green: 0.90, blue: 1.0, alpha: 1)
            let s = SCNSphere(radius: 0.055)
            s.segmentCount = 8
            let light = SCNNode(geometry: s)
            light.name = "rim-\(i)"
            light.simdPosition = SIMD3<Float>(cos(a) * 0.93, 0.02, sin(a) * 0.93)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = hue
            m.emission.contents = hue
            m.emission.intensity = 1.0
            m.blendMode = .add
            m.writesToDepthBuffer = false
            s.firstMaterial = m
            n.addChildNode(light)
        }
        return n
    }

    static func pbr(albedo: Any, roughness: CGFloat, metalness: CGFloat,
                    emit: UIColor? = nil, emitInt: CGFloat = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = albedo
        m.roughness.contents = roughness
        m.metalness.contents = metalness
        if let emit, emitInt > 0 {
            m.emission.contents = emit
            m.emission.intensity = emitInt
        }
        m.fresnelExponent = 2.2
        return m
    }
}
