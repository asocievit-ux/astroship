import Foundation
import SceneKit
import simd
import UIKit
import AstroCore

/// Occasional visitors shown only when Settings > UFO mode is on. Default is off.
/// Saucers, reported-style craft, near-Sun shapes and siphons, Earth/Moon/Saturn
/// anomalies, surface features (Cydonia, lunar far-side, Phobos monolith) and two
/// deep-sky pulses. Built once; most nodes stay hidden until they appear.
final class UFOField {
    let root = SCNNode()

    /// Deterministic, visible layout for `-shot` screenshots.
    var demo = false
    private var didSeedDemo = false
    private var built = false
    private var lastTime: CFTimeInterval = 0
    private var nextSiphon: CFTimeInterval = 0

    private var crafts: [Craft] = []
    private var siphons: [Siphon] = []
    private var sohoSphere = SCNNode()
    private var sohoCube = SCNNode()
    private var blackKnight = SCNNode()
    private var saturnObj = SCNNode()
    private var oumuamua = SCNNode()
    private var ticTac = SCNNode()
    private var apolloOrbs: [SCNNode] = []
    private var stsDots: [SCNNode] = []
    private var issLights: [SCNNode] = []
    private var phoenixLights: [SCNNode] = []
    private var wowNode = SCNNode()
    private var tabbyNode = SCNNode()
    private var tabbyRing = SCNNode()
    private var cydoniaRoot = SCNNode()
    private var moonBaseRoot = SCNNode()
    private var monolithRoot = SCNNode()
    private var surfacesAttached = false
    private var skyAttached = false

    private var sohoUntil: CFTimeInterval = 0
    private var sohoOn = false
    private var bkUntil: CFTimeInterval = 0
    private var saturnUntil: CFTimeInterval = 0
    private var oumuUntil: CFTimeInterval = 0
    private var apolloUntil: CFTimeInterval = 0
    private var stsUntil: CFTimeInterval = 0
    private var issUntil: CFTimeInterval = 0
    private var phoenixUntil: CFTimeInterval = 0
    private var ticUntil: CFTimeInterval = 0

    private struct Craft {
        var node: SCNNode
        var kind: Kind
        var phase: Phase
        var pos = V3()
        var vel = V3()
        var until: CFTimeInterval = 0
        var blinkOn = true
        var blinkEvery: CFTimeInterval = 0.15
        var zigAmp = 0.0
        var zigAxis = V3(0, 0, 1)
        var members: [SCNNode] = []
        var memberOff: [V3] = []
        var active = false
    }
    private enum Kind { case saucer, orbs }
    private enum Phase { case away, hover, cruise, zig, dash, blink }

    private struct Siphon {
        var body: SCNNode
        var beam: SCNNode
        var pos = V3()
        var until: CFTimeInterval = 0
        var fade: CFTimeInterval = 0
        var appearing = false
        var active = false
    }

    func attachSurfaces(mars: SCNNode, moon: SCNNode, phobos: SCNNode) {
        guard !surfacesAttached else { return }
        surfacesAttached = true
        cydoniaRoot = makeCydonia()
        cydoniaRoot.isHidden = true
        mars.addChildNode(cydoniaRoot)
        moonBaseRoot = makeMoonBase()
        moonBaseRoot.isHidden = true
        moon.addChildNode(moonBaseRoot)
        monolithRoot = makeMonolith()
        monolithRoot.isHidden = true
        phobos.addChildNode(monolithRoot)
    }

    func attachSky(_ sky: SCNNode) {
        guard !skyAttached else { return }
        skyAttached = true
        wowNode = makeWow()
        wowNode.isHidden = true
        sky.addChildNode(wowNode)
        tabbyNode = makeTabby()
        tabbyRing = makeTabbyRing()
        tabbyNode.isHidden = true
        tabbyRing.isHidden = true
        sky.addChildNode(tabbyNode)
        sky.addChildNode(tabbyRing)
        let w = UFOSpots.wowDir.sceneUnits
        wowNode.simdPosition = simd_normalize(w) * 0.82
        let t = UFOSpots.tabbyDir.sceneUnits
        tabbyNode.simdPosition = simd_normalize(t) * 0.82
        tabbyRing.simdPosition = tabbyNode.simdPosition
        tabbyRing.simdLook(at: .zero, up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, 1))
    }

    func update(enabled: Bool, now: CFTimeInterval, focusKm: V3, cameraKm: V3, sunKm: V3,
                st: EphemerisState, focusRadius: Double, pinned: UFOSpot?, demo: String?) {
        if !enabled {
            if built { root.isHidden = true }
            setSurfacesVisible(false)
            wowNode.isHidden = true
            tabbyNode.isHidden = true
            tabbyRing.isHidden = true
            lastTime = now
            return
        }
        if !built { build(); built = true }
        root.isHidden = false
        setSurfacesVisible(true)
        self.demo = demo != nil
        let dt = min(max(now - lastTime, 0), 0.08)
        lastTime = now
        let sunR = Catalog.body(.sun).radiusKm
        if demo != nil, !didSeedDemo {
            seedDemo(now: now, cameraKm: cameraKm, focusKm: focusKm, sunKm: sunKm, sunR: sunR)
            didSeedDemo = true
        }
        for i in crafts.indices {
            stepCraft(i, dt: dt, now: now, focusKm: focusKm, cameraKm: cameraKm,
                      sunKm: sunKm, focusRadius: focusRadius)
        }
        let forceSiphon = pinned == .sunAnomalies || demo == "ufo"
        stepSiphons(dt: dt, now: now, focusKm: focusKm, cameraKm: cameraKm, sunKm: sunKm,
                    sunR: sunR, force: forceSiphon)
        placeNearSun(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeEarthVisitors(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeSaturn(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeOumuamua(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeMoonApollo(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeSky(now: now, pinned: pinned, demo: demo)
    }

    private func setSurfacesVisible(_ on: Bool) {
        cydoniaRoot.isHidden = !on
        moonBaseRoot.isHidden = !on
        monolithRoot.isHidden = !on
    }

    // MARK: Build (once)

    private func build() {
        for i in 0..<3 {
            var c = Craft(node: makeSaucer(), kind: .saucer, phase: .away)
            c.node.isHidden = true
            c.until = 2 + Double(i) * 3.5
            root.addChildNode(c.node)
            crafts.append(c)
        }
        var formation = Craft(node: SCNNode(), kind: .orbs, phase: .away)
        formation.node.isHidden = true
        formation.until = 8
        for _ in 0..<4 {
            let o = makeOrb(color: UIColor(red: 1, green: 0.92, blue: 0.7, alpha: 1))
            formation.node.addChildNode(o)
            formation.members.append(o)
            formation.memberOff.append(.zero)
        }
        root.addChildNode(formation.node)
        crafts.append(formation)

        for _ in 0..<2 {
            let body = makeDarkObject()
            let beam = makeBeam()
            body.isHidden = true
            beam.isHidden = true
            root.addChildNode(body)
            root.addChildNode(beam)
            siphons.append(Siphon(body: body, beam: beam, until: 0, fade: 0, appearing: false, active: false))
        }
        nextSiphon = 4

        sohoSphere = makeDarkObject()
        sohoSphere.isHidden = true
        root.addChildNode(sohoSphere)
        sohoCube = makeCube()
        sohoCube.isHidden = true
        root.addChildNode(sohoCube)

        blackKnight = makeBlackKnight()
        blackKnight.isHidden = true
        root.addChildNode(blackKnight)
        saturnObj = makeElongated(color: UIColor(white: 0.12, alpha: 1), length: 1, radius: 0.06)
        saturnObj.isHidden = true
        root.addChildNode(saturnObj)
        oumuamua = makeElongated(color: UIColor(red: 0.55, green: 0.32, blue: 0.18, alpha: 1),
                                 length: 1, radius: 0.07, emit: 0.08)
        oumuamua.isHidden = true
        root.addChildNode(oumuamua)
        ticTac = makeTicTac()
        ticTac.isHidden = true
        root.addChildNode(ticTac)

        for _ in 0..<5 {
            let o = makeOrb(color: UIColor(red: 0.85, green: 0.95, blue: 1, alpha: 1), glow: 1.6)
            o.isHidden = true
            root.addChildNode(o)
            apolloOrbs.append(o)
        }
        for _ in 0..<14 {
            let d = makeDot(UIColor(red: 0.75, green: 0.9, blue: 1, alpha: 1))
            d.isHidden = true
            root.addChildNode(d)
            stsDots.append(d)
        }
        for _ in 0..<6 {
            let d = makeDot(UIColor(red: 1, green: 0.95, blue: 0.7, alpha: 1))
            d.isHidden = true
            root.addChildNode(d)
            issLights.append(d)
        }
        for _ in 0..<7 {
            let d = makeDot(UIColor(red: 1, green: 0.85, blue: 0.45, alpha: 1), scale: 1.3)
            d.isHidden = true
            root.addChildNode(d)
            phoenixLights.append(d)
        }
    }

    // MARK: Geometry

    private func makeSaucer() -> SCNNode {
        let n = SCNNode()
        let disc = SCNSphere(radius: 1)
        disc.segmentCount = 16
        let discN = SCNNode(geometry: disc)
        discN.simdScale = SIMD3<Float>(1.0, 0.16, 1.0)
        discN.geometry?.firstMaterial = metal(UIColor(white: 0.62, alpha: 1),
                                              emit: UIColor(red: 0.45, green: 0.7, blue: 0.85, alpha: 1), emitInt: 0.18)
        n.addChildNode(discN)
        let dome = SCNSphere(radius: 0.38)
        dome.segmentCount = 12
        let domeN = SCNNode(geometry: dome)
        domeN.simdPosition = SIMD3<Float>(0, 0.18, 0)
        domeN.geometry?.firstMaterial = metal(UIColor(red: 0.25, green: 0.3, blue: 0.35, alpha: 0.92),
                                              emit: UIColor(white: 0.8, alpha: 1), emitInt: 0.08)
        n.addChildNode(domeN)
        let glow = SCNSphere(radius: 1.15)
        glow.segmentCount = 10
        let glowN = SCNNode(geometry: glow)
        glowN.simdScale = SIMD3<Float>(1.0, 0.22, 1.0)
        glowN.geometry?.firstMaterial = additive(UIColor(red: 0.5, green: 0.8, blue: 1.0, alpha: 1), alpha: 0.82)
        glowN.renderingOrder = 20
        n.addChildNode(glowN)
        n.renderingOrder = 18
        return n
    }

    private func makeTicTac() -> SCNNode {
        let cap = SCNCapsule(capRadius: 0.22, height: 1.0)
        cap.radialSegmentCount = 12
        cap.heightSegmentCount = 1
        let n = SCNNode(geometry: cap)
        n.eulerAngles.z = Float.pi / 2
        n.geometry?.firstMaterial = metal(UIColor(white: 0.93, alpha: 1),
                                          emit: UIColor(white: 0.95, alpha: 1), emitInt: 0.22)
        let glow = SCNCapsule(capRadius: 0.28, height: 1.08)
        glow.radialSegmentCount = 8
        let g = SCNNode(geometry: glow)
        g.geometry?.firstMaterial = additive(UIColor(white: 1, alpha: 1), alpha: 0.88)
        g.renderingOrder = 21
        n.addChildNode(g)
        return n
    }

    private func makeOrb(color: UIColor, glow: Double = 1.45) -> SCNNode {
        let s = SCNSphere(radius: 1)
        s.segmentCount = 10
        let n = SCNNode(geometry: s)
        n.geometry?.firstMaterial = metal(color, emit: color, emitInt: 0.85)
        let g = SCNSphere(radius: CGFloat(glow))
        g.segmentCount = 8
        let gn = SCNNode(geometry: g)
        gn.geometry?.firstMaterial = additive(color, alpha: 0.78)
        gn.renderingOrder = 21
        n.addChildNode(gn)
        return n
    }

    private func makeDot(_ color: UIColor, scale: Double = 1) -> SCNNode {
        let s = SCNSphere(radius: CGFloat(scale))
        s.segmentCount = 6
        let n = SCNNode(geometry: s)
        n.geometry?.firstMaterial = additive(color, alpha: 0.2)
        n.renderingOrder = 22
        return n
    }

    private func makeDarkObject() -> SCNNode {
        let s = SCNSphere(radius: 1)
        s.segmentCount = 14
        let n = SCNNode(geometry: s)
        let m = SCNMaterial()
        m.lightingModel = .phong
        m.diffuse.contents = UIColor(white: 0.04, alpha: 1)
        m.specular.contents = UIColor(white: 0.08, alpha: 1)
        m.emission.contents = UIColor(red: 0.08, green: 0.02, blue: 0.01, alpha: 1)
        s.firstMaterial = m
        n.renderingOrder = 17
        return n
    }

    private func makeCube() -> SCNNode {
        let b = SCNBox(width: 1.6, height: 1.6, length: 1.6, chamferRadius: 0.02)
        let n = SCNNode(geometry: b)
        let m = SCNMaterial()
        m.lightingModel = .phong
        m.diffuse.contents = UIColor(white: 0.07, alpha: 1)
        m.specular.contents = UIColor(white: 0.18, alpha: 1)
        m.emission.contents = UIColor(white: 0.04, alpha: 1)
        b.firstMaterial = m
        n.renderingOrder = 17
        return n
    }

    private func makeElongated(color: UIColor, length: Double, radius: Double, emit: CGFloat = 0.04) -> SCNNode {
        let cap = SCNCapsule(capRadius: CGFloat(radius), height: CGFloat(length))
        cap.radialSegmentCount = 10
        let n = SCNNode(geometry: cap)
        n.eulerAngles.z = Float.pi / 2
        n.geometry?.firstMaterial = metal(color, emit: color, emitInt: emit)
        return n
    }

    private func makeBlackKnight() -> SCNNode {
        let n = SCNNode()
        let mat = metal(UIColor(white: 0.12, alpha: 1), emit: UIColor(white: 0.16, alpha: 1), emitInt: 0.22)
        func lump(_ s: SIMD3<Float>, _ p: SIMD3<Float>, radius: Float = 0.55) {
            let sph = SCNSphere(radius: CGFloat(radius))
            sph.segmentCount = 8
            let node = SCNNode(geometry: sph)
            node.simdScale = s
            node.simdPosition = p
            node.geometry?.firstMaterial = mat
            n.addChildNode(node)
        }
        lump(SIMD3<Float>(1.1, 0.45, 0.7), .zero, radius: 0.7)
        lump(SIMD3<Float>(0.5, 0.7, 0.4), SIMD3<Float>(0.55, 0.15, 0.1), radius: 0.5)
        lump(SIMD3<Float>(0.35, 0.3, 0.8), SIMD3<Float>(-0.4, -0.1, 0.25), radius: 0.45)
        lump(SIMD3<Float>(0.25, 0.8, 0.25), SIMD3<Float>(0.15, 0.45, -0.15), radius: 0.3)
        return n
    }

    private func makeBeam() -> SCNNode {
        let c = SCNCylinder(radius: 1, height: 1)
        c.radialSegmentCount = 6
        c.heightSegmentCount = 1
        let n = SCNNode(geometry: c)
        n.pivot = SCNMatrix4MakeTranslation(0, -0.5, 0)
        let m = additive(UIColor(red: 1.0, green: 0.72, blue: 0.35, alpha: 1), alpha: 0.78)
        m.isDoubleSided = true
        c.firstMaterial = m
        n.renderingOrder = 19
        return n
    }

    private func makeCydonia() -> SCNNode {
        let root = SCNNode()
        // Face mesa, slightly above the ellipsoid so it reads as relief.
        let face = SCNNode(geometry: SCNPlane(width: 12.0 / SolarRenderer.unitKm,
                                              height: 14.0 / SolarRenderer.unitKm))
        let fm = SCNMaterial()
        fm.lightingModel = .lambert
        fm.diffuse.contents = Self.faceTexture()
        fm.emission.contents = Self.faceTexture()
        fm.emission.intensity = 0.28
        fm.isDoubleSided = false
        face.geometry?.firstMaterial = fm
        let p = UFOSpots.localSurface(id: .mars, lat: 40.75, lonEast: -9.46, altitude: 0.35)
        let nrm = UFOSpots.outwardNormal(id: .mars, local: p)
        placeOnSurface(face, local: p, normal: nrm)
        root.addChildNode(face)

        let dandm = [(40.62, -9.72, 4.8), (40.58, -9.58, 3.2), (40.66, -9.82, 2.6)]
        for (lat, lon, h) in dandm {
            let pyr = SCNPyramid(width: CGFloat(h * 0.9 / SolarRenderer.unitKm),
                                 height: CGFloat(h / SolarRenderer.unitKm),
                                 length: CGFloat(h * 0.9 / SolarRenderer.unitKm))
            let node = SCNNode(geometry: pyr)
            node.geometry?.firstMaterial = metal(UIColor(red: 0.62, green: 0.38, blue: 0.25, alpha: 1),
                                                 emit: UIColor(red: 0.4, green: 0.22, blue: 0.12, alpha: 1),
                                                 emitInt: 0.08)
            let lp = UFOSpots.localSurface(id: .mars, lat: lat, lonEast: lon, altitude: 0)
            let ln = UFOSpots.outwardNormal(id: .mars, local: lp)
            // Pyramid tip along the outward normal; base sits on the surface.
            let tip = lp + ln * (h * 0.5)
            node.simdPosition = bodyPos(tip)
            node.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: bodyDir(ln))
            root.addChildNode(node)
        }
        // Low "sphinx" mound east of the Face.
        let sph = SCNSphere(radius: 1.6 / SolarRenderer.unitKm)
        sph.segmentCount = 10
        let sphN = SCNNode(geometry: sph)
        sphN.simdScale = SIMD3<Float>(2.2, 0.75, 0.8)
        sphN.geometry?.firstMaterial = metal(UIColor(red: 0.58, green: 0.36, blue: 0.24, alpha: 1),
                                             emit: UIColor(red: 0.35, green: 0.2, blue: 0.12, alpha: 1),
                                             emitInt: 0.07)
        let sp = UFOSpots.localSurface(id: .mars, lat: 40.76, lonEast: -9.35, altitude: 0.2)
        let sn = UFOSpots.outwardNormal(id: .mars, local: sp)
        placeOnSurface(sphN, local: sp, normal: sn)
        root.addChildNode(sphN)
        return root
    }

    private func makeMoonBase() -> SCNNode {
        let root = SCNNode()
        let mat = metal(UIColor(white: 0.28, alpha: 1), emit: UIColor(white: 0.35, alpha: 1), emitInt: 0.35)
        let spots: [(Double, Double, Double, Double, Double)] = [
            (-15.00, 178.00, 2.4, 0.7, 1.8),
            (-15.04, 178.08, 1.5, 0.55, 1.3),
            (-14.97, 177.93, 1.8, 0.45, 1.2),
            (-15.06, 177.98, 1.1, 0.4, 1.0),
            (-14.98, 178.12, 1.3, 0.35, 0.9)
        ]
        for (lat, lon, w, h, l) in spots {
            let box = SCNBox(width: CGFloat(w / SolarRenderer.unitKm),
                             height: CGFloat(h / SolarRenderer.unitKm),
                             length: CGFloat(l / SolarRenderer.unitKm), chamferRadius: 0)
            let n = SCNNode(geometry: box)
            n.geometry?.firstMaterial = mat
            let p = UFOSpots.localSurface(id: .moon, lat: lat, lonEast: lon, altitude: h * 0.5)
            let nrm = UFOSpots.outwardNormal(id: .moon, local: p)
            n.simdPosition = p.sceneUnits
            n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: nrm.sceneUnitsSafe)
            root.addChildNode(n)
        }
        let pad = SCNCylinder(radius: 2.8 / SolarRenderer.unitKm, height: 0.08 / SolarRenderer.unitKm)
        pad.radialSegmentCount = 10
        let padN = SCNNode(geometry: pad)
        padN.geometry?.firstMaterial = metal(UIColor(white: 0.16, alpha: 1), emit: UIColor(white: 0.12, alpha: 1), emitInt: 0.08)
        let pp = UFOSpots.localSurface(id: .moon, lat: -15.01, lonEast: 178.02, altitude: 0.03)
        let pn = UFOSpots.outwardNormal(id: .moon, local: pp)
        padN.simdPosition = bodyPos(pp)
        padN.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: bodyDir(pn))
        root.addChildNode(padN)
        return root
    }

    private func makeMonolith() -> SCNNode {
        // Exaggerated just enough to read at a close Phobos approach (~0.6 km tall).
        let h = 1.15
        let box = SCNBox(width: 0.22 / SolarRenderer.unitKm,
                         height: CGFloat(h / SolarRenderer.unitKm),
                         length: 0.48 / SolarRenderer.unitKm, chamferRadius: 0)
        let n = SCNNode(geometry: box)
        n.geometry?.firstMaterial = metal(UIColor(white: 0.22, alpha: 1),
                                          emit: UIColor(white: 0.28, alpha: 1), emitInt: 0.4)
        let p = UFOSpots.localSurface(id: .phobos, lat: 7.4, lonEast: -159.6, altitude: h * 0.5)
        let nrm = UFOSpots.outwardNormal(id: .phobos, local: p)
        n.simdPosition = bodyPos(p)
        n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: bodyDir(nrm))
        let root = SCNNode()
        root.addChildNode(n)
        return root
    }

    /// Positions in a body's orient node are body-fixed, not ecliptic — do not use sceneUnits.
    private func bodyPos(_ v: V3) -> SIMD3<Float> {
        let u = 1.0 / SolarRenderer.unitKm
        return SIMD3<Float>(Float(v.x * u), Float(v.y * u), Float(v.z * u))
    }
    private func bodyDir(_ v: V3) -> SIMD3<Float> {
        let s = SIMD3<Float>(Float(v.x), Float(v.y), Float(v.z))
        let L = simd_length(s)
        return L > 1e-8 ? s / L : SIMD3<Float>(0, 0, 1)
    }

    private func placeOnSurface(_ node: SCNNode, local: V3, normal: V3) {
        node.simdPosition = bodyPos(local)
        node.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 0, 1), to: bodyDir(normal))
    }

    private func makeWow() -> SCNNode {
        let s = SCNSphere(radius: 0.012)
        s.segmentCount = 8
        let n = SCNNode(geometry: s)
        n.geometry?.firstMaterial = additive(UIColor(red: 0.45, green: 1.0, blue: 0.7, alpha: 1), alpha: 0.15)
        n.renderingOrder = 25
        let beam = SCNCylinder(radius: 0.0018, height: 0.16)
        beam.radialSegmentCount = 6
        let b = SCNNode(geometry: beam)
        b.simdPosition = SIMD3<Float>(0, 0, 0.08)
        b.simdEulerAngles = SIMD3<Float>(-Float.pi / 2, 0, 0)
        b.geometry?.firstMaterial = additive(UIColor(red: 0.4, green: 1, blue: 0.65, alpha: 1), alpha: 0.3)
        b.renderingOrder = 24
        n.addChildNode(b)
        return n
    }

    private func makeTabby() -> SCNNode {
        let s = SCNSphere(radius: 0.009)
        s.segmentCount = 8
        let n = SCNNode(geometry: s)
        n.geometry?.firstMaterial = additive(UIColor(red: 1, green: 0.92, blue: 0.75, alpha: 1), alpha: 0.1)
        n.renderingOrder = 25
        return n
    }

    private func makeTabbyRing() -> SCNNode {
        let t = SCNTorus(ringRadius: 0.022, pipeRadius: 0.0012)
        t.ringSegmentCount = 24
        t.pipeSegmentCount = 6
        let n = SCNNode(geometry: t)
        n.geometry?.firstMaterial = metal(UIColor(white: 0.15, alpha: 0.7),
                                          emit: UIColor(white: 0.2, alpha: 1), emitInt: 0.15)
        n.renderingOrder = 24
        return n
    }

    private func metal(_ color: UIColor, emit: UIColor, emitInt: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .phong
        m.diffuse.contents = color
        m.specular.contents = UIColor(white: 0.45, alpha: 1)
        m.shininess = 0.6
        m.emission.contents = emit
        m.emission.intensity = emitInt
        return m
    }

    private func additive(_ color: UIColor, alpha: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = UIColor.clear
        m.emission.contents = color
        m.transparency = alpha
        m.blendMode = .add
        m.writesToDepthBuffer = false
        return m
    }

    private static func faceTexture() -> UIImage {
        let s: CGFloat = 256
        let r = UIGraphicsImageRenderer(size: CGSize(width: s, height: s))
        return r.image { ctx in
            let c = ctx.cgContext
            UIColor(red: 0.55, green: 0.32, blue: 0.20, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: s, height: s))
            // Mesa
            UIColor(red: 0.62, green: 0.38, blue: 0.24, alpha: 1).setFill()
            c.fillEllipse(in: CGRect(x: 38, y: 28, width: 180, height: 210))
            // Shadowed eyes, nose, mouth — a quiet Viking-like relief, not a cartoon.
            UIColor(red: 0.32, green: 0.16, blue: 0.10, alpha: 0.85).setFill()
            c.fillEllipse(in: CGRect(x: 78, y: 78, width: 36, height: 28))
            c.fillEllipse(in: CGRect(x: 142, y: 80, width: 34, height: 26))
            UIColor(red: 0.40, green: 0.22, blue: 0.14, alpha: 0.9).setFill()
            c.move(to: CGPoint(x: 128, y: 108))
            c.addLine(to: CGPoint(x: 112, y: 158))
            c.addLine(to: CGPoint(x: 146, y: 158))
            c.closePath(); c.fillPath()
            UIColor(red: 0.28, green: 0.14, blue: 0.09, alpha: 0.8).setFill()
            c.fillEllipse(in: CGRect(x: 100, y: 172, width: 58, height: 16))
        }
    }

    // MARK: Motion — roaming saucers / orbs

    private func stepCraft(_ i: Int, dt: CFTimeInterval, now: CFTimeInterval,
                           focusKm: V3, cameraKm: V3, sunKm: V3, focusRadius: Double) {
        var c = crafts[i]
        if !c.active {
            if now >= c.until {
                spawn(&c, now: now, cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius)
            }
            crafts[i] = c
            place(c, focusKm: focusKm, cameraKm: cameraKm)
            return
        }
        if now >= c.until {
            switchPhase(&c, now: now, cameraKm: cameraKm, focusKm: focusKm)
        }
        switch c.phase {
        case .away:
            break
        case .hover:
            break
        case .cruise, .dash:
            c.pos = c.pos + c.vel * dt
        case .zig:
            c.pos = c.pos + c.vel * dt
            let w = 14.0 + Double(i)
            c.pos = c.pos + c.zigAxis * (c.zigAmp * sin(now * w) * dt * w)
        case .blink:
            c.pos = c.pos + c.vel * 0.4 * dt
            let period = max(c.blinkEvery, 0.06)
            c.blinkOn = Int(now / period) % 2 == 0
        }
        if occludes(c.pos, cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius) {
            vanish(&c, now: now, soon: false)
        }
        if length(c.pos - cameraKm) > length(focusKm - cameraKm) * 4 + 1e7 {
            vanish(&c, now: now, soon: false)
        }
        crafts[i] = c
        place(c, focusKm: focusKm, cameraKm: cameraKm)
    }

    private func spawn(_ c: inout Craft, now: CFTimeInterval, cameraKm: V3, focusKm: V3, focusRadius: Double) {
        var p = offAxisPoint(cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius, inward: false)
        if occludes(p, cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius) {
            p = offAxisPoint(cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius, inward: true)
        }
        c.pos = p
        let dest = offAxisPoint(cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius, inward: true)
        var dir = dest - p
        if length(dir) < 1 { dir = V3(1, 0, 0) }
        let camDist = max(length(focusKm - cameraKm), 1_000)
        let speed = camDist * (0.55 + 0.7 * rnd())
        c.vel = normalize(dir) * speed
        c.active = true
        c.blinkOn = true
        c.node.isHidden = false
        if c.kind == .orbs {
            arrangeFormation(&c, scale: camDist * 0.012)
            c.phase = Bool.random() ? .cruise : .hover
        } else {
            c.phase = .cruise
        }
        c.until = now + (c.phase == .hover ? 0.5 + rnd() * 1.2 : 0.6 + rnd() * 1.6)
    }

    private func switchPhase(_ c: inout Craft, now: CFTimeInterval, cameraKm: V3, focusKm: V3) {
        let camDist = max(length(focusKm - cameraKm), 1_000)
        let roll = rnd()
        switch c.phase {
        case .away:
            spawn(&c, now: now, cameraKm: cameraKm, focusKm: focusKm, focusRadius: 1)
        case .cruise:
            if roll < 0.22 {
                c.phase = .hover; c.vel = .zero; c.until = now + 0.35 + rnd() * 1.4
            } else if roll < 0.48 {
                rightAngle(&c, camDist: camDist)
                c.phase = .cruise; c.until = now + 0.4 + rnd() * 1.2
            } else if roll < 0.68 {
                c.phase = .dash
                c.vel = c.vel * (8 + 16 * rnd())
                if length(c.vel) < 1 { c.vel = V3(1, 0, 0) * camDist * 8 }
                c.until = now + 0.12 + rnd() * 0.28
            } else if roll < 0.84 {
                c.phase = .zig
                c.zigAmp = camDist * (0.04 + 0.06 * rnd())
                c.zigAxis = perp(c.vel)
                c.until = now + 0.4 + rnd() * 1.0
            } else {
                c.phase = .blink
                c.blinkEvery = 0.07 + rnd() * 0.16
                c.until = now + 0.7 + rnd() * 1.3
            }
        case .hover:
            if roll < 0.55 {
                rightAngle(&c, camDist: camDist)
                c.phase = .cruise; c.until = now + 0.5 + rnd() * 1.3
            } else {
                c.phase = .dash
                let dir = perp(V3(rnd() - 0.5, rnd() - 0.5, rnd() - 0.5))
                c.vel = dir * camDist * (6 + 14 * rnd())
                c.until = now + 0.12 + rnd() * 0.25
            }
        case .zig:
            if roll < 0.5 { rightAngle(&c, camDist: camDist); c.phase = .cruise; c.until = now + 0.5 + rnd() }
            else { vanish(&c, now: now, soon: roll < 0.7) }
        case .dash, .blink:
            vanish(&c, now: now, soon: rnd() < 0.4)
        }
    }

    private func vanish(_ c: inout Craft, now: CFTimeInterval, soon: Bool) {
        c.active = false
        c.phase = .away
        c.node.isHidden = true
        c.vel = .zero
        c.until = now + (soon ? 0.8 + rnd() * 2.5 : 4 + rnd() * 12)
        if demo { c.until = now + 0.4 }
    }

    private func rightAngle(_ c: inout Craft, camDist: Double) {
        let axis = abs(c.vel.z) < 0.8 * max(length(c.vel), 1) ? V3(0, 0, 1) : V3(1, 0, 0)
        var p = cross(c.vel, axis)
        if length(p) < 1e-6 { p = cross(c.vel, V3(0, 1, 0)) }
        if length(p) < 1e-6 { p = V3(1, 0, 0) }
        let spd = max(length(c.vel), camDist * 0.5) * (0.9 + 1.4 * rnd())
        c.vel = normalize(p) * spd
    }

    private func arrangeFormation(_ c: inout Craft, scale: Double) {
        let v = Bool.random()
        for i in c.members.indices {
            let t = Double(i) - Double(c.members.count - 1) / 2
            let off = v ? V3(t * scale, 0, abs(t) * scale * 0.45) : V3(t * scale, 0, 0)
            c.memberOff[i] = off
        }
    }

    private func place(_ c: Craft, focusKm: V3, cameraKm: V3) {
        let camDist = max(length(c.pos - cameraKm), 1)
        let size = min(max(camDist * 0.0055, 8), camDist * 0.02) / SolarRenderer.unitKm
        let rel = (c.pos - focusKm).sceneUnits
        c.node.simdPosition = rel
        if c.kind == .saucer {
            c.node.simdScale = SIMD3<Float>(repeating: Float(size))
            if length(c.vel) > 1 {
                let fwd = normalize(Frames.eclToScene * c.vel)
                let f = SIMD3<Float>(Float(fwd.x), Float(fwd.y), Float(fwd.z))
                c.node.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 0, -1), to: normalize(f))
            }
        } else {
            for (j, m) in c.members.enumerated() {
                m.simdPosition = c.memberOff[j].sceneUnits
                m.simdScale = SIMD3<Float>(repeating: Float(size * 0.45))
            }
        }
        if c.phase == .blink {
            c.node.isHidden = !c.blinkOn
        } else if c.active {
            c.node.isHidden = false
        }
    }

    // MARK: Siphons

    private func stepSiphons(dt: CFTimeInterval, now: CFTimeInterval, focusKm: V3,
                             cameraKm: V3, sunKm: V3, sunR: Double, force: Bool) {
        let anyActive = siphons.contains(where: { $0.active })
        if !anyActive, now >= nextSiphon || force || demo {
            if let i = siphons.firstIndex(where: { !$0.active }) {
                appearSiphon(i, now: now, cameraKm: cameraKm, sunKm: sunKm, sunR: sunR)
            }
        }
        for i in siphons.indices {
            guard siphons[i].active else {
                siphons[i].body.isHidden = true
                siphons[i].beam.isHidden = true
                continue
            }
            var s = siphons[i]
            if now >= s.until, !force {
                s.active = false
                s.body.isHidden = true
                s.beam.isHidden = true
                nextSiphon = now + (demo ? 3 : 8 + rnd() * 18)
                siphons[i] = s
                continue
            }
            var r = s.pos - sunKm
            if length(r) < sunR * 1.4 { r = normalize(r) * sunR * 2.4 }
            let axis = cross(r, cameraKm - sunKm)
            let drift = (demo || force ? 0.04 : 0.07) * dt
            if length(axis) > 1e-8 {
                let ax = normalize(axis)
                let cA = cos(drift), sA = sin(drift)
                r = r * cA + cross(ax, r) * sA
            }
            s.pos = sunKm + r
            let fadeIn = 0.9
            let fadeOut = 1.3
            let tLeft = s.until - now
            let birth = s.fade
            var alpha = 1.0
            if now - birth < fadeIn { alpha = max(0, (now - birth) / fadeIn) }
            if !force, tLeft < fadeOut { alpha = min(alpha, max(0, tLeft / fadeOut)) }

            let bodySize = (sunR * (0.07 + 0.05 * (Double(i) * 0.3))) / SolarRenderer.unitKm
            s.body.isHidden = false
            s.body.simdPosition = (s.pos - focusKm).sceneUnits
            s.body.simdScale = SIMD3<Float>(repeating: Float(bodySize))
            if let m = s.body.geometry?.firstMaterial {
                m.emission.intensity = CGFloat(0.2 + 0.5 * alpha)
                m.transparency = 0
            }

            let surface = sunKm + normalize(s.pos - sunKm) * sunR
            let along = s.pos - surface
            let len = length(along) / SolarRenderer.unitKm
            let mid = (surface - focusKm).sceneUnits
            let dirS = along.sceneUnits
            let dlen = simd_length(dirS)
            s.beam.isHidden = false
            s.beam.simdPosition = mid
            if dlen > 1e-8 {
                let y = dirS / dlen
                s.beam.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: y)
            }
            let thick = Float(max(bodySize * 0.18, len * 0.008))
            s.beam.simdScale = SIMD3<Float>(thick, Float(len), thick)
            if let m = s.beam.geometry?.firstMaterial {
                m.transparency = CGFloat(1 - 0.55 * alpha)
            }
            siphons[i] = s
        }
    }

    private func appearSiphon(_ i: Int, now: CFTimeInterval, cameraKm: V3, sunKm: V3, sunR: Double) {
        var s = siphons[i]
        let toCam = cameraKm - sunKm
        var right = cross(toCam, V3(0, 0, 1))
        if length(right) < 1 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, toCam))
        let ang = (rnd() - 0.5) * 0.9
        let el = 0.15 + rnd() * 0.6
        let dir = normalize(normalize(toCam) * 0.15 + right * sin(ang) + up * el)
        let rad = sunR * (2.2 + rnd() * 5.5)
        s.pos = sunKm + dir * rad
        s.active = true
        s.fade = now
        s.until = now + (demo ? 8 : 4.5 + rnd() * 6)
        siphons[i] = s
        nextSiphon = s.until + (demo ? 3 : 8 + rnd() * 18)
    }

    // MARK: Located anomalies

    private func near(_ body: V3, cameraKm: V3, limit: Double) -> Bool {
        length(cameraKm - body) < limit
    }

    private func placeNearSun(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                              st: EphemerisState, pinned: UFOSpot?, demo: String?) {
        let sunR = Catalog.body(.sun).radiusKm
        let close = near(st[.sun], cameraKm: cameraKm, limit: sunR * 80)
        let force = pinned == .sunAnomalies || demo == "ufo"
        if force { sohoOn = true; sohoUntil = now + 8 }
        else if !sohoOn, close, now >= sohoUntil {
            sohoOn = rnd() < 0.55
            sohoUntil = now + (sohoOn ? 7 + rnd() * 8 : 10 + rnd() * 16)
        } else if sohoOn, now >= sohoUntil, !force {
            sohoOn = false
            sohoUntil = now + 10 + rnd() * 18
        }
        let show = sohoOn && (close || force)
        sohoSphere.isHidden = !show
        sohoCube.isHidden = !show
        guard show else { return }
        let sp = UFOSpots.sohoSphere(now: now, st: st, cam: cameraKm)
        let cu = UFOSpots.sohoCube(now: now, st: st, cam: cameraKm)
        sohoSphere.simdPosition = (sp - focusKm).sceneUnits
        sohoCube.simdPosition = (cu - focusKm).sceneUnits
        let rs = Float(sunR * 0.22 / SolarRenderer.unitKm)
        let rc = Float(sunR * 0.18 / SolarRenderer.unitKm)
        sohoSphere.simdScale = SIMD3<Float>(repeating: rs)
        sohoCube.simdScale = SIMD3<Float>(repeating: rc)
        sohoCube.simdEulerAngles = SIMD3<Float>(0.3, Float(now * 0.08), 0.2)
    }

    private func placeEarthVisitors(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                                    st: EphemerisState, pinned: UFOSpot?, demo: String?) {
        let earth = st[.earth]
        let close = near(earth, cameraKm: cameraKm, limit: 250_000)
        let shotEarth = demo == "ufoearth"

        // Black Knight — almost always in its orbit when you are near Earth; fades at range.
        let showBK = close || pinned == .blackKnight || shotEarth
        blackKnight.isHidden = !showBK
        if showBK {
            let p = UFOSpots.blackKnight(now: now, st: st)
            blackKnight.simdPosition = (p - focusKm).sceneUnits
            let d = max(length(p - cameraKm), 1)
            let size = min(max(80.0, d * 0.004), 400) / SolarRenderer.unitKm
            blackKnight.simdScale = SIMD3<Float>(repeating: Float(size))
        }

        placeCluster(stsDots, center: UFOSpots.sts75Center(now: now, st: st, pinned: pinned == .sts75 || shotEarth),
                     now: now, focusKm: focusKm, cameraKm: cameraKm,
                     show: gated(now, until: &stsUntil, close: close, force: pinned == .sts75 || shotEarth, period: 16),
                     spacing: 18, line: true, size: 2.4)

        placeCluster(issLights, center: UFOSpots.issLightsCenter(now: now, st: st, pinned: pinned == .issLights || shotEarth),
                     now: now, focusKm: focusKm, cameraKm: cameraKm,
                     show: gated(now, until: &issUntil, close: close, force: pinned == .issLights || shotEarth, period: 14),
                     spacing: 12, line: false, size: 2.0, twinkle: true)

        placePhoenix(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st,
                     show: gated(now, until: &phoenixUntil, close: close, force: pinned == .phoenix || shotEarth, period: 18),
                     pinned: pinned == .phoenix || shotEarth)

        let showTT = close || pinned == .ticTac || shotEarth
        let ttForce = pinned == .ticTac || shotEarth
        if ttForce { ticUntil = now + 10 }
        let ttOn = ttForce || (showTT && now < ticUntil) || gated(now, until: &ticUntil, close: close, force: ttForce, period: 12)
        ticTac.isHidden = !ttOn
        if ttOn {
            let p = UFOSpots.ticTac(now: now, st: st, pinned: ttForce)
            ticTac.simdPosition = (p - focusKm).sceneUnits
            let d = max(length(p - cameraKm), 1)
            let size = min(max(0.4, d * 0.0045), 8) / SolarRenderer.unitKm
            ticTac.simdScale = SIMD3<Float>(repeating: Float(size))
            let velGuess = cross(p - earth, V3(0, 0, 1))
            if length(velGuess) > 1 {
                let fwd = normalize(Frames.eclToScene * velGuess)
                ticTac.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0),
                                                    to: SIMD3<Float>(Float(fwd.x), Float(fwd.y), Float(fwd.z)))
            }
        }
    }

    private func placePhoenix(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                              st: EphemerisState, show: Bool, pinned: Bool) {
        let c = UFOSpots.phoenixCenter(now: now, st: st, pinned: pinned)
        var along = cross(c - st[.earth], V3(0, 0, 1))
        if length(along) < 1 { along = V3(1, 0, 0) }
        along = normalize(along)
        let up = normalize(c - st[.earth])
        let n = phoenixLights.count
        for i in 0..<n {
            let t = Double(i) - Double(n - 1) / 2
            let p = c + along * (t * 9) + up * (abs(t) * 3.2)
            phoenixLights[i].isHidden = !show
            if show {
                let d = max(length(p - cameraKm), 1)
                let size = min(max(1.2, d * 0.0022), 6) / SolarRenderer.unitKm
                phoenixLights[i].simdPosition = (p - focusKm).sceneUnits
                phoenixLights[i].simdScale = SIMD3<Float>(repeating: Float(size))
            }
        }
    }

    private func placeCluster(_ nodes: [SCNNode], center: V3, now: CFTimeInterval,
                              focusKm: V3, cameraKm: V3, show: Bool,
                              spacing: Double, line: Bool, size: Double, twinkle: Bool = false) {
        for (i, n) in nodes.enumerated() {
            n.isHidden = !show
            guard show else { continue }
            let t = Double(i) - Double(nodes.count - 1) / 2
            let wobble = V3(sin(now * 0.7 + Double(i)), cos(now * 0.5 + Double(i) * 1.3), sin(now * 0.4 + Double(i)))
            let off = line
                ? V3(t * spacing, 0, sin(t * 0.4) * spacing * 0.2) + wobble * 3
                : wobble * (spacing * (0.6 + 0.3 * Double(i % 3)))
            let p = center + off
            let d = max(length(p - cameraKm), 1)
            var s = min(max(size, d * 0.0016), 8) / SolarRenderer.unitKm
            if twinkle { s *= 0.7 + 0.5 * (0.5 + 0.5 * sin(now * 7 + Double(i) * 1.7)) }
            n.simdPosition = (p - focusKm).sceneUnits
            n.simdScale = SIMD3<Float>(repeating: Float(s))
        }
    }

    private func placeSaturn(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                             st: EphemerisState, pinned: UFOSpot?, demo: String?) {
        let close = near(st[.saturn], cameraKm: cameraKm, limit: 800_000)
        let force = pinned == .saturnObject || demo == "ufosaturn"
        let show = force || gated(now, until: &saturnUntil, close: close, force: force, period: 20)
        saturnObj.isHidden = !show
        guard show else { return }
        let p = UFOSpots.saturnObject(now: now, st: st)
        let axis = UFOSpots.saturnAxis(now: now, st: st)
        saturnObj.simdPosition = (p - focusKm).sceneUnits
        let axisS = (Frames.eclToScene * axis)
        let a = SIMD3<Float>(Float(axisS.x), Float(axisS.y), Float(axisS.z))
        saturnObj.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0), to: simd_normalize(a))
        // ~9,000 km long so it reads against the rings from a close Saturn view.
        let len = Float(9_000 / SolarRenderer.unitKm)
        saturnObj.simdScale = SIMD3<Float>(len, len, len)
    }

    private func placeOumuamua(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                               st: EphemerisState, pinned: UFOSpot?, demo: String?) {
        let force = pinned == .oumuamua || demo == "ufoumuamua"
        let (p, axis) = UFOSpots.oumuamua(now: now, pinned: force)
        let d = length(p - cameraKm)
        let show = force || d < 4e7
        oumuamua.isHidden = !show
        guard show else { return }
        oumuamua.simdPosition = (p - focusKm).sceneUnits
        let axisS = Frames.eclToScene * axis
        oumuamua.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0),
                                              to: SIMD3<Float>(Float(axisS.x), Float(axisS.y), Float(axisS.z)))
        oumuamua.simdEulerAngles.x += Float(now * 0.15)
        let len = Float(40 / SolarRenderer.unitKm)   // 40 km cigar
        oumuamua.simdScale = SIMD3<Float>(len, len, len)
    }

    private func placeMoonApollo(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                                 st: EphemerisState, pinned: UFOSpot?, demo: String?) {
        let close = near(st[.moon], cameraKm: cameraKm, limit: 40_000)
        let force = pinned == .apollo || demo == "ufomoon"
        let show = force || gated(now, until: &apolloUntil, close: close, force: force, period: 15)
        let c = UFOSpots.apolloCenter(now: now, st: st, pinned: force)
        var right = cross(c - st[.moon], V3(0, 0, 1))
        if length(right) < 1 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, c - st[.moon]))
        for (i, n) in apolloOrbs.enumerated() {
            n.isHidden = !show
            guard show else { continue }
            let t = Double(i) - 2
            let p = c + right * (t * 22) + up * (sin(now * 0.6 + Double(i)) * 10)
            let d = max(length(p - cameraKm), 1)
            let size = min(max(1.5, d * 0.0028), 12) / SolarRenderer.unitKm
            n.simdPosition = (p - focusKm).sceneUnits
            n.simdScale = SIMD3<Float>(repeating: Float(size))
        }
    }

    private func placeSky(now: CFTimeInterval, pinned: UFOSpot?, demo: String?) {
        let wowA = (pinned == .wow || demo == "ufowow") ? 1.0 : UFOSpots.wowPulse(now: now)
        wowNode.isHidden = wowA < 0.04
        if let m = wowNode.geometry?.firstMaterial {
            m.transparency = CGFloat(1 - 0.15 * wowA)
            m.emission.intensity = CGFloat(0.4 + 2.4 * wowA)
        }
        if let beam = wowNode.childNodes.first, let m = beam.geometry?.firstMaterial {
            m.transparency = CGFloat(1 - 0.45 * wowA)
        }
        let b = (pinned == .tabby || demo == "ufotabby") ? min(UFOSpots.tabbyBrightness(now: now), 0.55) : UFOSpots.tabbyBrightness(now: now)
        let showT = pinned == .tabby || demo == "ufotabby" || b < 0.98 || demo != nil
        // Always quietly present so a fly-to has a star to look at; dimming is the event.
        tabbyNode.isHidden = false
        tabbyRing.isHidden = !(b < 0.85 || pinned == .tabby || demo == "ufotabby")
        if let m = tabbyNode.geometry?.firstMaterial {
            m.emission.intensity = CGFloat(0.3 + 2.2 * b)
            m.transparency = CGFloat(1 - 0.12 * b)
        }
        tabbyRing.opacity = CGFloat(0.25 + 0.45 * (1 - b))
        _ = showT
    }

    private func gated(_ now: CFTimeInterval, until: inout CFTimeInterval, close: Bool,
                       force: Bool, period: Double) -> Bool {
        if force { until = now + period; return true }
        if !close { return false }
        if now >= until {
            until = now + (rnd() < 0.55 ? period * (0.5 + 0.6 * rnd()) : period * (1.2 + rnd()))
        }
        // "until" in the future after a show-start means we are in an on window if the last
        // roll chose a show duration; a simple alternating split of the period keeps it occasional.
        let on = Int(now / (period * 0.5)) % 3 != 0
        return on || now < until && until - now < period * 0.6
    }

    private func seedDemo(now: CFTimeInterval, cameraKm: V3, focusKm: V3, sunKm: V3, sunR: Double) {
        if !crafts[0].active, now > 0.2 {
            spawn(&crafts[0], now: now, cameraKm: cameraKm, focusKm: focusKm, focusRadius: Catalog.body(.sun).radiusKm)
        }
        if let i = crafts.firstIndex(where: { $0.kind == .orbs && !$0.active }), now > 0.4 {
            spawn(&crafts[i], now: now, cameraKm: cameraKm, focusKm: focusKm, focusRadius: Catalog.body(.sun).radiusKm)
            crafts[i].phase = .hover
            crafts[i].vel = .zero
            crafts[i].until = now + 8
        }
        if !siphons[0].active, now > 0.3 {
            appearSiphon(0, now: now, cameraKm: cameraKm, sunKm: sunKm, sunR: sunR)
        }
    }

    // MARK: Geometry helpers

    private func offAxisPoint(cameraKm: V3, focusKm: V3, focusRadius: Double, inward: Bool) -> V3 {
        let look = focusKm - cameraKm
        let dist = max(length(look), 1)
        var right = cross(look, V3(0, 0, 1))
        if length(right) < 1 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, look))
        let az = (rnd() - 0.5) * 1.3
        let el = (rnd() - 0.5) * 0.9
        let bodyAng = atan(focusRadius / dist) + 0.12
        let rad = max(bodyAng + 0.08, 0.22) + rnd() * 0.35
        let dir = normalize(normalize(look) + right * sin(az) * rad + up * sin(el) * rad)
        let d = dist * (inward ? (0.35 + 0.4 * rnd()) : (0.7 + 0.5 * rnd()))
        return cameraKm + dir * d
    }

    private func occludes(_ p: V3, cameraKm: V3, focusKm: V3, focusRadius: Double) -> Bool {
        let look = focusKm - cameraKm
        let to = p - cameraKm
        let dLook = length(look)
        let dTo = length(to)
        if dTo < 1 || dLook < 1 { return true }
        let ang = acos(min(1, max(-1, dot(to, look) / (dTo * dLook))))
        let bodyAng = atan(focusRadius / dLook) + 0.06
        return ang < bodyAng && dTo < dLook * 1.08
    }

    private func perp(_ v: V3) -> V3 {
        var p = cross(v, V3(0, 0, 1))
        if length(p) < 1e-8 { p = cross(v, V3(1, 0, 0)) }
        if length(p) < 1e-8 { return V3(1, 0, 0) }
        return normalize(p)
    }

    private func rnd() -> Double { Double.random(in: 0...1) }
}

private extension V3 {
    var sceneUnitsSafe: SIMD3<Float> {
        let s = sceneUnits
        let L = simd_length(s)
        return L > 1e-8 ? s / L : SIMD3<Float>(0, 1, 0)
    }
}
