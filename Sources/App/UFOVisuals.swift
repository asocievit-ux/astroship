import Foundation
import SceneKit
import simd
import UIKit
import CoreGraphics
import AstroCore

/// Procedural meshes and PBR materials for UFO-mode objects. Textures live in Resources/Textures
/// (`ufo_*.jpg/png`); they are reconstructions inspired by public-domain NASA photographs.
enum UFOVisuals {

    static func pbr(albedo: Any, roughness: CGFloat, metalness: CGFloat,
                    emit: UIColor? = nil, emitInt: CGFloat = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = albedo
        m.roughness.contents = roughness
        m.metalness.contents = metalness
        if let emit {
            m.emission.contents = emit
            m.emission.intensity = emitInt
        }
        m.normal.intensity = 1
        return m
    }

    static func tex(_ name: String) -> UIImage? { Geo.texture(name) }

    // MARK: Sun siphon

    /// Dark sphere with a soft, slightly irregular silhouette — not a hard vector disc.
    static func siphonSphere() -> SCNNode {
        let n = SCNNode()
        let s = SCNSphere(radius: 0.96)
        s.segmentCount = 96
        let body = SCNNode(geometry: s)
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = UIColor(red: 0.03, green: 0.02, blue: 0.01, alpha: 1)
        mat.roughness.contents = 0.96
        mat.metalness.contents = 0.02
        mat.emission.contents = UIColor(red: 0.04, green: 0.02, blue: 0.0, alpha: 1)
        mat.emission.intensity = 0.06
        s.firstMaterial = mat
        n.addChildNode(body)
        // Soft feathered edge (billboard), slightly larger than the core.
        let card = SCNPlane(width: 2.18, height: 2.18)
        let cm = SCNMaterial()
        cm.lightingModel = .constant
        cm.diffuse.contents = tex("ufo_siphon_soft.png") ?? UIColor(white: 0, alpha: 0.7)
        cm.emission.contents = UIColor(red: 0.05, green: 0.03, blue: 0.01, alpha: 1)
        cm.emission.intensity = 0.15
        cm.transparent.contents = tex("ufo_siphon_soft.png")
        cm.writesToDepthBuffer = false
        cm.readsFromDepthBuffer = true
        cm.isDoubleSided = true
        card.firstMaterial = cm
        let soft = SCNNode(geometry: card)
        soft.constraints = [SCNBillboardConstraint()]
        soft.renderingOrder = 19
        n.addChildNode(soft)
        return n
    }

    /// A thin, dark, slightly wavy tube from `from` to `to` (ecliptic km, later placed in scene units).
    /// Built along +Y with height 1; the caller orients and scales it. A faint inner gold core
    /// suggests material being drawn up the tether.
    static func wavyTether() -> SCNNode {
        let root = SCNNode()
        let path = wavyPath(waves: 3, amplitude: 0.035, samples: 28)
        let shell = tube(along: path, radius: 0.012, radial: 8)
        let sm = SCNMaterial()
        sm.lightingModel = .physicallyBased
        sm.diffuse.contents = UIColor(red: 0.06, green: 0.04, blue: 0.02, alpha: 1)
        sm.roughness.contents = 0.85
        sm.metalness.contents = 0.05
        sm.emission.contents = UIColor(red: 0.18, green: 0.08, blue: 0.01, alpha: 1)
        sm.emission.intensity = 0.2
        shell.firstMaterial = sm
        root.addChildNode(SCNNode(geometry: shell))
        let core = tube(along: path, radius: 0.004, radial: 6)
        let cm = SCNMaterial()
        cm.lightingModel = .constant
        cm.emission.contents = UIColor(red: 1.0, green: 0.78, blue: 0.25, alpha: 1)
        cm.transparency = 0.35
        cm.blendMode = .add
        cm.writesToDepthBuffer = false
        core.firstMaterial = cm
        let coreN = SCNNode(geometry: core)
        coreN.renderingOrder = 21
        root.addChildNode(coreN)
        // Animated plasma: a scrolling gold streak along the tether.
        let flowG = tube(along: path, radius: 0.007, radial: 6)
        let fm = SCNMaterial()
        fm.lightingModel = .constant
        fm.emission.contents = tex("ufo_sdo_flow.png") ?? UIColor(red: 1, green: 0.78, blue: 0.25, alpha: 1)
        fm.emission.intensity = 1.15
        fm.diffuse.contents = UIColor.clear
        fm.transparent.contents = tex("ufo_sdo_flow.png")
        fm.blendMode = .add
        fm.writesToDepthBuffer = false
        fm.emission.wrapS = .repeat
        fm.emission.wrapT = .repeat
        fm.transparent.wrapS = .repeat
        fm.transparent.wrapT = .repeat
        flowG.firstMaterial = fm
        let flowN = SCNNode(geometry: flowG)
        flowN.name = "flow"
        flowN.renderingOrder = 22
        root.addChildNode(flowN)
        return root
    }

    // MARK: Face on Mars (Viking-like eroded mesa)

    /// Viking 035A72-derived height terrain in a local Y-up frame: +X is photo-east
    /// (right), +Z is photo-south (down the image), +Y is height, origin at the Face.
    /// Edges taper to zero so the patch blends into the surrounding globe.
    static func cydoniaTerrain() -> SCNNode {
        let widthKm = 17.4, depthKm = 12.8, maxH = 0.50
        // Face centre in the 1024×756 source (see tools / generated ufo_cydonia_h8.png).
        let faceU = 557.5 / 1024.0, faceV = 304.0 / 756.0
        let heights = grayImage("ufo_cydonia_h8.png")
        let geom = heightMesh(width: Float(widthKm / SolarRenderer.unitKm),
                              depth: Float(depthKm / SolarRenderer.unitKm),
                              segX: 220, segZ: 162) { u, v in
            // v = 0 is the -Z edge (photo north / top of the image).
            let imgV = v
            let h: Double
            if let heights, !heights.px.isEmpty {
                h = heights.sample(u: u, v: imgV) * maxH
            } else {
                h = cydoniaHeight(u: u, v: 1 - v)
            }
            return h / SolarRenderer.unitKm
        }
        let n = SCNNode(geometry: geom)
        // Shift so the Face sits at the local origin (parent is placed at Cydonia).
        n.simdPosition = SIMD3<Float>(
            Float((0.5 - faceU) * widthKm / SolarRenderer.unitKm),
            0,
            Float((0.5 - faceV) * depthKm / SolarRenderer.unitKm)
        )
        let mat = pbr(albedo: tex("ufo_mars_soil.jpg") ?? UIColor(red: 0.62, green: 0.36, blue: 0.22, alpha: 1),
                      roughness: 0.90, metalness: 0.0,
                      emit: UIColor(red: 0.22, green: 0.12, blue: 0.06, alpha: 1), emitInt: 0.04)
        mat.isDoubleSided = false
        geom.firstMaterial = mat
        return n
    }

    /// 8-bit grey height / texture sampler.
    struct GrayImage {
        var px: [UInt8]
        var w: Int
        var h: Int
        func sample(u: Double, v: Double) -> Double {
            guard w > 1, h > 1, !px.isEmpty else { return 0 }
            let x = min(max(u, 0), 1) * Double(w - 1)
            let y = min(max(v, 0), 1) * Double(h - 1)
            let x0 = Int(x), y0 = Int(y)
            let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
            let fx = x - Double(x0), fy = y - Double(y0)
            func at(_ i: Int, _ j: Int) -> Double { Double(px[j * w + i]) / 255.0 }
            let a = at(x0, y0) * (1 - fx) + at(x1, y0) * fx
            let b = at(x0, y1) * (1 - fx) + at(x1, y1) * fx
            return a * (1 - fy) + b * fy
        }
    }

    static func grayImage(_ name: String) -> GrayImage? {
        guard let img = tex(name), let cg = img.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            // UIKit/UIImage is +Y up; we want v=0 at the top of the file, so flip.
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return GrayImage(px: px, w: w, h: h)
    }

    /// Pyramidal / sphinx landforms: irregular hills, not clean geometry primitives.
    static func cydoniaLandform(kind: Landform) -> SCNNode {
        let n: SCNNode
        switch kind {
        case .pyramid(let scale):
            n = irregularHill(base: 0.9 * scale, height: 1.0 * scale, stretch: 1)
        case .ridge(let scale):
            n = irregularHill(base: 1.1 * scale, height: 0.45 * scale, stretch: 2.1)
        }
        let mat = pbr(albedo: tex("ufo_mars_soil.jpg") ?? UIColor(red: 0.50, green: 0.30, blue: 0.18, alpha: 1),
                      roughness: 0.9, metalness: 0.0,
                      emit: UIColor(red: 0.22, green: 0.11, blue: 0.05, alpha: 1), emitInt: 0.05)
        n.enumerateChildNodes { c, _ in c.geometry?.firstMaterial = mat }
        n.geometry?.firstMaterial = mat
        return n
    }

    enum Landform { case pyramid(scale: Float), ridge(scale: Float) }

    // MARK: Craft

    static func foilBlackKnight() -> SCNNode {
        let n = SCNNode()
        let mat = pbr(albedo: tex("ufo_foil.jpg") ?? UIColor(white: 0.12, alpha: 1),
                      roughness: 0.35, metalness: 0.82,
                      emit: UIColor(white: 0.08, alpha: 1), emitInt: 0.06)
        func lump(_ s: SIMD3<Float>, _ p: SIMD3<Float>, chamfer: CGFloat = 0.04) {
            let b = SCNBox(width: CGFloat(s.x), height: CGFloat(s.y), length: CGFloat(s.z), chamferRadius: chamfer)
            b.chamferSegmentCount = 6
            let node = SCNNode(geometry: b)
            node.simdPosition = p
            node.simdEulerAngles = SIMD3<Float>(p.x * 0.7, p.y * 1.1, p.z * 0.4)
            node.geometry?.firstMaterial = mat
            n.addChildNode(node)
        }
        lump(SIMD3<Float>(1.15, 0.22, 0.72), .zero, chamfer: 0.06)
        lump(SIMD3<Float>(0.55, 0.35, 0.40), SIMD3<Float>(0.42, 0.12, 0.08), chamfer: 0.05)
        lump(SIMD3<Float>(0.38, 0.18, 0.70), SIMD3<Float>(-0.38, -0.04, 0.18), chamfer: 0.04)
        lump(SIMD3<Float>(0.22, 0.55, 0.22), SIMD3<Float>(0.10, 0.28, -0.12), chamfer: 0.03)
        lump(SIMD3<Float>(0.30, 0.14, 0.30), SIMD3<Float>(-0.15, -0.12, -0.28), chamfer: 0.04)
        return n
    }

    static func ticTac() -> SCNNode {
        let cap = SCNCapsule(capRadius: 0.22, height: 1.05)
        cap.radialSegmentCount = 24
        cap.heightSegmentCount = 1
        let n = SCNNode(geometry: cap)
        n.eulerAngles.z = Float.pi / 2
        let mat = pbr(albedo: UIColor(white: 0.93, alpha: 1), roughness: 0.28, metalness: 0.12,
                      emit: UIColor(white: 0.85, alpha: 1), emitInt: 0.08)
        cap.firstMaterial = mat
        return n
    }

    static func oumuamuaRock() -> SCNNode {
        let cap = SCNCapsule(capRadius: 0.09, height: 1.0)
        cap.radialSegmentCount = 16
        let n = SCNNode(geometry: cap)
        n.eulerAngles.z = Float.pi / 2
        // Slightly squash so it reads as a tumbling elongated rock, not a perfect capsule.
        n.simdScale = SIMD3<Float>(1.0, 0.78, 0.62)
        let mat = pbr(albedo: tex("ufo_rock.jpg") ?? UIColor(red: 0.58, green: 0.34, blue: 0.18, alpha: 1),
                      roughness: 0.78, metalness: 0.02,
                      emit: UIColor(red: 0.40, green: 0.24, blue: 0.12, alpha: 1), emitInt: 0.16)
        cap.firstMaterial = mat
        return n
    }

    static func saturnElongated() -> SCNNode {
        let cap = SCNCapsule(capRadius: 0.055, height: 1.0)
        cap.radialSegmentCount = 16
        let n = SCNNode(geometry: cap)
        n.eulerAngles.z = Float.pi / 2
        n.simdScale = SIMD3<Float>(1.0, 0.85, 0.7)
        let mat = pbr(albedo: tex("ufo_darkrock.jpg") ?? UIColor(white: 0.14, alpha: 1),
                      roughness: 0.7, metalness: 0.15)
        cap.firstMaterial = mat
        return n
    }

    static func saucer() -> SCNNode {
        let n = SCNNode()
        let disc = SCNSphere(radius: 1)
        disc.segmentCount = 24
        let discN = SCNNode(geometry: disc)
        discN.simdScale = SIMD3<Float>(1.0, 0.14, 1.0)
        discN.geometry?.firstMaterial = pbr(albedo: UIColor(white: 0.58, alpha: 1),
                                            roughness: 0.32, metalness: 0.72,
                                            emit: UIColor(red: 0.4, green: 0.6, blue: 0.75, alpha: 1), emitInt: 0.08)
        n.addChildNode(discN)
        let dome = SCNSphere(radius: 0.36)
        dome.segmentCount = 16
        let domeN = SCNNode(geometry: dome)
        domeN.simdPosition = SIMD3<Float>(0, 0.16, 0)
        domeN.geometry?.firstMaterial = pbr(albedo: UIColor(red: 0.22, green: 0.26, blue: 0.30, alpha: 0.95),
                                            roughness: 0.2, metalness: 0.4,
                                            emit: UIColor(white: 0.7, alpha: 1), emitInt: 0.06)
        n.addChildNode(domeN)
        return n
    }

    static func glowingOrb(color: UIColor) -> SCNNode {
        let s = SCNSphere(radius: 1)
        s.segmentCount = 12
        let n = SCNNode(geometry: s)
        n.geometry?.firstMaterial = pbr(albedo: color, roughness: 0.4, metalness: 0.1, emit: color, emitInt: 0.7)
        let sprite = softBillboard(color, size: 3.2)
        n.addChildNode(sprite)
        return n
    }

    static func softBillboard(_ color: UIColor, size: CGFloat) -> SCNNode {
        let p = SCNPlane(width: size, height: size)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = tex("ufo_softglow.png")
        m.emission.contents = color
        m.emission.intensity = 1.1
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        p.firstMaterial = m
        let n = SCNNode(geometry: p)
        n.constraints = [SCNBillboardConstraint()]
        n.renderingOrder = 22
        return n
    }

    static func weatheredModule(width: Double, height: Double, length: Double) -> SCNNode {
        let box = SCNBox(width: CGFloat(width / SolarRenderer.unitKm),
                         height: CGFloat(height / SolarRenderer.unitKm),
                         length: CGFloat(length / SolarRenderer.unitKm),
                         chamferRadius: CGFloat(min(width, height) * 0.06 / SolarRenderer.unitKm))
        box.chamferSegmentCount = 4
        let n = SCNNode(geometry: box)
        n.geometry?.firstMaterial = pbr(albedo: tex("ufo_regolith.jpg") ?? UIColor(white: 0.28, alpha: 1),
                                        roughness: 0.86, metalness: 0.18,
                                        emit: UIColor(white: 0.2, alpha: 1), emitInt: 0.08)
        return n
    }

    static func phobosSlab(heightKm: Double) -> SCNNode {
        let h = heightKm / SolarRenderer.unitKm
        let box = SCNBox(width: 0.18 / SolarRenderer.unitKm,
                         height: CGFloat(h),
                         length: 0.42 / SolarRenderer.unitKm,
                         chamferRadius: 0.04 / SolarRenderer.unitKm)
        box.chamferSegmentCount = 5
        let n = SCNNode(geometry: box)
        n.geometry?.firstMaterial = pbr(albedo: tex("ufo_darkrock.jpg") ?? UIColor(white: 0.22, alpha: 1),
                                        roughness: 0.9, metalness: 0.04,
                                        emit: UIColor(white: 0.18, alpha: 1), emitInt: 0.20)
        // Contact shadow on the surface.
        let sh = SCNPlane(width: 0.7 / SolarRenderer.unitKm, height: 0.9 / SolarRenderer.unitKm)
        let sm = SCNMaterial()
        sm.lightingModel = .constant
        sm.diffuse.contents = tex("ufo_contactshadow.png")
        sm.blendMode = .alpha
        sm.writesToDepthBuffer = false
        sm.readsFromDepthBuffer = true
        sh.firstMaterial = sm
        let shadow = SCNNode(geometry: sh)
        shadow.simdPosition = SIMD3<Float>(0, Float(-h * 0.5 - 0.0002), 0)
        shadow.simdEulerAngles.x = -.pi / 2
        shadow.renderingOrder = 16
        n.addChildNode(shadow)
        return n
    }

    // MARK: Mesh helpers

    /// Height at uv in [0,1]², in kilometres, for the Cydonia mesa (Viking 035A72-like relief).
    static func cydoniaHeight(u: Double, v: Double) -> Double {
        // v is north, u is east. Face is an oval mesa; features from lighting, not a drawing.
        let x = (u - 0.50) * 2
        let y = (v - 0.48) * 2
        let ell = sqrt((x / 0.78) * (x / 0.78) + (y / 0.95) * (y / 0.95))
        // Plateau ~550 m; sockets and the nose ridge are hundreds of metres so they
        // read under a low sun instead of looking like a painted plane.
        let mesa = 0.55 * smooth(1.12 - ell)
        let eyeL = 0.34 * exp(-((u - 0.38) * (u - 0.38) / 0.0048 + (v - 0.64) * (v - 0.64) / 0.0055))
        let eyeR = 0.32 * exp(-((u - 0.62) * (u - 0.62) / 0.0044 + (v - 0.63) * (v - 0.63) / 0.0050))
        let nx = (u - 0.50)
        let ny = (v - 0.50)
        let nose = 0.30 * exp(-(nx * nx) / 0.0030) * smooth(0.28 - abs(ny + 0.02)) * (ny < 0.10 ? 1 : 0.25)
        let brow = 0.12 * exp(-((v - 0.70) * (v - 0.70)) / 0.004) * smooth(0.28 - abs(u - 0.5))
        let mouth = 0.18 * exp(-((v - 0.30) * (v - 0.30)) / 0.0015) * smooth(0.24 - abs(u - 0.5))
        let n1 = 0.035 * sin(u * 41 + v * 17) * sin(u * 23)
        let n2 = 0.022 * sin(u * 80 + 2) * cos(v * 63)
        let edge = smooth(1.05 - ell) // oval falloff only — no rectangular cutoff
        return max(0, (mesa - eyeL - eyeR + nose + brow - mouth + n1 + n2) * edge)
    }

    private static func smooth(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    static func heightMesh(width: Float, depth: Float, segX: Int, segZ: Int,
                           heightAt: (Double, Double) -> Double) -> SCNGeometry {
        var pos: [SCNVector3] = []
        var uv: [CGPoint] = []
        var nor: [SCNVector3] = []
        pos.reserveCapacity((segX + 1) * (segZ + 1))
        var h = [[Float]](repeating: [Float](repeating: 0, count: segX + 1), count: segZ + 1)
        for j in 0...segZ {
            let v = Double(j) / Double(segZ)
            for i in 0...segX {
                let u = Double(i) / Double(segX)
                h[j][i] = Float(heightAt(u, v))
            }
        }
        let dx = width / Float(segX), dz = depth / Float(segZ)
        for j in 0...segZ {
            for i in 0...segX {
                let x = -width / 2 + Float(i) * dx
                let z = -depth / 2 + Float(j) * dz
                let y = h[j][i]
                pos.append(SCNVector3(x, y, z))
                uv.append(CGPoint(x: Double(i) / Double(segX), y: Double(j) / Double(segZ)))
                let l = i > 0 ? h[j][i - 1] : y
                let r = i < segX ? h[j][i + 1] : y
                let d = j > 0 ? h[j - 1][i] : y
                let u = j < segZ ? h[j + 1][i] : y
                let n = SIMD3<Float>(l - r, 2 * dx, d - u)
                let L = simd_length(n)
                let nn = L > 1e-8 ? n / L : SIMD3<Float>(0, 1, 0)
                nor.append(SCNVector3(nn.x, nn.y, nn.z))
            }
        }
        var idx: [UInt32] = []
        let w = UInt32(segX + 1)
        for j in 0..<UInt32(segZ) {
            for i in 0..<UInt32(segX) {
                let a = j * w + i, b = a + 1, c = a + w, d = c + 1
                idx += [a, c, d, a, d, b]
            }
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: pos),
                                     SCNGeometrySource(normals: nor),
                                     SCNGeometrySource(textureCoordinates: uv)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    private static func irregularHill(base: Float, height: Float, stretch: Float) -> SCNNode {
        // A slightly squashed sphere sitting on its equator, then scaled — reads as a worn hill.
        let s = SCNSphere(radius: CGFloat(base))
        s.segmentCount = 16
        let n = SCNNode(geometry: s)
        n.simdScale = SIMD3<Float>(stretch, height / base, 1)
        n.simdPosition.y = height * 0.35
        return n
    }

    private static func wavyPath(waves: Int, amplitude: Double, samples: Int) -> [SIMD3<Float>] {
        (0...samples).map { i in
            let t = Double(i) / Double(samples)
            let y = Float(t)
            let x = Float(amplitude * sin(t * Double(waves) * 2 * .pi))
            let z = Float(amplitude * 0.4 * sin(t * Double(waves) * 2 * .pi + 0.7))
            return SIMD3<Float>(x, y, z)
        }
    }

    private static func tube(along path: [SIMD3<Float>], radius: Float, radial: Int) -> SCNGeometry {
        var pos: [SCNVector3] = []
        var nor: [SCNVector3] = []
        var idx: [UInt32] = []
        for i in 0..<path.count {
            let p = path[i]
            let next = i + 1 < path.count ? path[i + 1] : p + (p - path[max(i - 1, 0)])
            var t = next - p
            if simd_length(t) < 1e-6 { t = SIMD3<Float>(0, 1, 0) }
            t = simd_normalize(t)
            var ref = SIMD3<Float>(1, 0, 0)
            if abs(simd_dot(ref, t)) > 0.9 { ref = SIMD3<Float>(0, 0, 1) }
            let b = simd_normalize(simd_cross(t, ref))
            let n0 = simd_cross(b, t)
            for k in 0..<radial {
                let a = Float(k) / Float(radial) * 2 * .pi
                let nrm = n0 * cos(a) + b * sin(a)
                pos.append(SCNVector3(p.x + nrm.x * radius, p.y + nrm.y * radius, p.z + nrm.z * radius))
                nor.append(SCNVector3(nrm.x, nrm.y, nrm.z))
            }
        }
        let R = UInt32(radial)
        for i in 0..<UInt32(path.count - 1) {
            for k in 0..<R {
                let a = i * R + k
                let b = i * R + (k + 1) % R
                let c = a + R, d = b + R
                idx += [a, c, d, a, d, b]
            }
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nor)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }
}
