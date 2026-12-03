import SceneKit
import UIKit
import AstroCore

/// Lightweight procedural saucer (no textures): a silver disc, a teal dome, a rim of
/// blinking lights and a soft additive glow. Unit radius 1; the renderer scales it
/// to a fraction of the host planet.
enum UFOCraft {
    static func node() -> SCNNode {
        let root = SCNNode()

        func mat(diffuse: UIColor, emission: UIColor? = nil, specular: UIColor = .white,
                 lighting: SCNMaterial.LightingModel = .phong) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = lighting
            m.diffuse.contents = diffuse
            m.emission.contents = emission ?? UIColor.black
            m.specular.contents = specular
            m.shininess = 1.2
            return m
        }

        let hull = SCNSphere(radius: 1)
        hull.segmentCount = 36
        hull.firstMaterial = mat(diffuse: UIColor(white: 0.82, alpha: 1),
                                 emission: UIColor(white: 0.08, alpha: 1))
        let hullN = SCNNode(geometry: hull)
        hullN.simdScale = SIMD3<Float>(1, 0.16, 1)
        root.addChildNode(hullN)

        let rim = SCNTorus(ringRadius: 0.92, pipeRadius: 0.055)
        rim.ringSegmentCount = 48
        rim.pipeSegmentCount = 10
        rim.firstMaterial = mat(diffuse: UIColor(white: 0.7, alpha: 1),
                                emission: UIColor(white: 0.06, alpha: 1))
        root.addChildNode(SCNNode(geometry: rim))

        let dome = SCNSphere(radius: 0.42)
        dome.segmentCount = 24
        let dm = mat(diffuse: UIColor(red: 0.4, green: 0.95, blue: 0.9, alpha: 0.9),
                     emission: UIColor(red: 0.12, green: 0.45, blue: 0.42, alpha: 1))
        dm.transparency = 0.25
        dome.firstMaterial = dm
        let domeN = SCNNode(geometry: dome)
        domeN.simdScale = SIMD3<Float>(1, 0.72, 1)
        domeN.simdPosition = SIMD3<Float>(0, 0.22, 0)
        root.addChildNode(domeN)

        for i in 0..<8 {
            let a = Float(i) / 8 * 2 * .pi
            let lamp = SCNSphere(radius: 0.07)
            lamp.segmentCount = 8
            let warm = i % 2 == 0
            lamp.firstMaterial = mat(
                diffuse: warm ? UIColor(red: 1, green: 0.7, blue: 0.25, alpha: 1)
                              : UIColor(red: 0.4, green: 1, blue: 1, alpha: 1),
                emission: warm ? UIColor(red: 1, green: 0.5, blue: 0.1, alpha: 1)
                               : UIColor(red: 0.25, green: 0.95, blue: 1, alpha: 1),
                lighting: .constant)
            let n = SCNNode(geometry: lamp)
            n.name = "lamp"
            n.simdPosition = SIMD3<Float>(cos(a) * 0.88, -0.02, sin(a) * 0.88)
            root.addChildNode(n)
        }

        let glow = SCNPlane(width: 5.2, height: 5.2)
        let gm = SCNMaterial()
        gm.lightingModel = .constant
        gm.diffuse.contents = glowImage
        gm.blendMode = .add
        gm.writesToDepthBuffer = false
        gm.isDoubleSided = true
        glow.firstMaterial = gm
        let glowN = SCNNode(geometry: glow)
        glowN.constraints = [SCNBillboardConstraint()]
        glowN.renderingOrder = 40
        root.addChildNode(glowN)
        return root
    }

    private static let glowImage: UIImage = {
        let s = 64
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format).image { c in
            let ctx = c.cgContext
            for i in (0..<(s / 2)).reversed() {
                let u = CGFloat(i) / CGFloat(s / 2)
                let a = (1 - u) * (1 - u) * 0.42
                ctx.setFillColor(UIColor(red: 0.35, green: 1, blue: 0.95, alpha: a).cgColor)
                let r = CGFloat(i)
                ctx.fillEllipse(in: CGRect(x: CGFloat(s) / 2 - r, y: CGFloat(s) / 2 - r, width: r * 2, height: r * 2))
            }
        }
    }()
}
