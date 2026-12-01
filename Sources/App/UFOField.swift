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
    private var pinned: UFOEntity?
    /// Live tracks for the camera, hit-testing and UFO view. Never culled by distance.
    private(set) var tracks: [UFOTrack] = []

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
        var zigAmp = 0.0
        var zigAxis = V3(0, 0, 1)
        var members: [SCNNode] = []
        var memberOff: [V3] = []
        var active = false
    }
    private enum Kind { case saucer, orbs }
    private enum Phase { case away, arrive, hover, cruise, zig, dash, depart }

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
                st: EphemerisState, focusRadius: Double, pinned: UFOEntity?, demo: String?) {
        self.pinned = pinned
        if !enabled {
            if built { root.isHidden = true }
            setSurfacesVisible(false)
            wowNode.isHidden = true
            tabbyNode.isHidden = true
            tabbyRing.isHidden = true
            tracks = []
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
        let forceSiphon = pinned?.spot == .sunAnomalies || demo == "ufo"
        stepSiphons(dt: dt, now: now, focusKm: focusKm, cameraKm: cameraKm, st: st,
                    sunKm: sunKm, sunR: sunR, force: forceSiphon)
        placeNearSun(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeEarthVisitors(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeSaturn(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeOumuamua(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeMoonApollo(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st, pinned: pinned, demo: demo)
        placeSky(now: now, pinned: pinned, demo: demo)
        publishTracks(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st)
        animateSiphonFlow(now: now)
        orientCydonia(st: st)
    }


    private func animateSiphonFlow(now: CFTimeInterval) {
        let phase = CGFloat((-now * 0.28).truncatingRemainder(dividingBy: 1))
        let xform = SCNMatrix4MakeTranslation(0, phase, 0)
        for s in siphons {
            if let flow = s.beam.childNode(withName: "flow", recursively: true),
               let m = flow.geometry?.firstMaterial {
                m.emission.contentsTransform = xform
                m.transparent.contentsTransform = xform
            }
        }
    }

    /// Yaw the Cydonia patch so the Viking "west" scarp (photo left, local -X) faces the sun.
    private func orientCydonia(st: EphemerisState) {
        guard let spin = cydoniaRoot.childNode(withName: "cydoniaSpin", recursively: false) else { return }
        let p = UFOSpots.localSurface(id: .mars, lat: 40.75, lonEast: -9.46, altitude: 0)
        let nrm = UFOSpots.outwardNormal(id: .mars, local: p)
        // Sun in the body-fixed frame (this node is already under Mars' orient node).
        let R = Ephemeris.orientation(.mars, state: st)
        let sunB = R.transposed * (st[.sun] - st[.mars])
        var sunH = sunB - nrm * dot(sunB, nrm)
        if length(sunH) < 1e-8 { sunH = V3(1, 0, 0) } else { sunH = normalize(sunH) }
        // local +X = photo east = -sunH (scarp on the left faces the sun).
        let x = normalize(-sunH)
        var z = cross(x, nrm) // local +Z should be photo-south
        if length(z) < 1e-8 { z = V3(0, 1, 0) }
        z = normalize(z)
        let y = nrm
        let e = bodyDir(x), n = bodyDir(y), s = bodyDir(z)
        spin.simdOrientation = simd_quatf(simd_float3x3(e, n, s))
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
            let body = UFOVisuals.siphonSphere()
            let beam = UFOVisuals.wavyTether()
            body.isHidden = true
            beam.isHidden = true
            root.addChildNode(body)
            root.addChildNode(beam)
            siphons.append(Siphon(body: body, beam: beam, until: 0, fade: 0, appearing: false, active: false))
        }
        nextSiphon = 4

        sohoSphere = UFOVisuals.siphonSphere()
        sohoSphere.isHidden = true
        root.addChildNode(sohoSphere)
        sohoCube = makeCube()
        sohoCube.isHidden = true
        root.addChildNode(sohoCube)

        blackKnight = UFOVisuals.foilBlackKnight()
        blackKnight.isHidden = true
        root.addChildNode(blackKnight)
        saturnObj = UFOVisuals.saturnElongated()
        saturnObj.isHidden = true
        root.addChildNode(saturnObj)
        oumuamua = UFOVisuals.oumuamuaRock()
        oumuamua.isHidden = true
        root.addChildNode(oumuamua)
        ticTac = UFOVisuals.ticTac()
        ticTac.isHidden = true
        root.addChildNode(ticTac)

        for _ in 0..<5 {
            let o = UFOVisuals.glowingOrb(color: UIColor(red: 0.85, green: 0.95, blue: 1, alpha: 1))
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

    private func makeSaucer() -> SCNNode { UFOVisuals.saucer() }

    private func makeOrb(color: UIColor, glow: Double = 1.45) -> SCNNode {
        UFOVisuals.glowingOrb(color: color)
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
        // Local Y-up terrain (photo-east = +X, photo-south = +Z) sits at the Face
        // and is yawed each frame so the 1976 western scarp faces the sun.
        let p = UFOSpots.localSurface(id: .mars, lat: 40.75, lonEast: -9.46, altitude: 0)
        let nrm = UFOSpots.outwardNormal(id: .mars, local: p)
        let spin = SCNNode()
        spin.name = "cydoniaSpin"
        spin.simdPosition = bodyPos(p)
        let zhat = V3(0, 0, 1) // body north
        var eastV = cross(zhat, nrm)
        if length(eastV) < 1e-8 { eastV = V3(1, 0, 0) }
        eastV = normalize(eastV)
        let southV = normalize(cross(eastV, nrm)) // or -north
        // Map local (1,0,0)->east, (0,1,0)->normal, (0,0,1)->south
        let e = bodyDir(eastV), n = bodyDir(nrm), s = bodyDir(southV)
        let m = simd_float3x3(e, n, s)
        spin.simdOrientation = simd_quatf(m)
        let terrain = UFOVisuals.cydoniaTerrain()
        spin.addChildNode(terrain)
        root.addChildNode(spin)
        return root
    }

    private func makeMoonBase() -> SCNNode {
        let root = SCNNode()
        // Weathered hab modules, a few hundred metres across, sitting in the regolith.
        let spots: [(Double, Double, Double, Double, Double)] = [
            (-15.00, 178.00, 0.22, 0.07, 0.16),
            (-15.04, 178.08, 0.14, 0.055, 0.12),
            (-14.97, 177.93, 0.16, 0.045, 0.11),
            (-15.06, 177.98, 0.10, 0.04, 0.09),
            (-14.98, 178.12, 0.12, 0.035, 0.08)
        ]
        for (lat, lon, w, h, l) in spots {
            let n = UFOVisuals.weatheredModule(width: w, height: h, length: l)
            let p = UFOSpots.localSurface(id: .moon, lat: lat, lonEast: lon, altitude: h * 0.5)
            let nrm = UFOSpots.outwardNormal(id: .moon, local: p)
            n.simdPosition = bodyPos(p)
            n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: bodyDir(nrm))
            root.addChildNode(n)
        }
        let pad = SCNCylinder(radius: 0.32 / SolarRenderer.unitKm, height: 0.012 / SolarRenderer.unitKm)
        pad.radialSegmentCount = 16
        let padN = SCNNode(geometry: pad)
        padN.geometry?.firstMaterial = UFOVisuals.pbr(
            albedo: UFOVisuals.tex("ufo_regolith.jpg") ?? UIColor(white: 0.18, alpha: 1),
            roughness: 0.92, metalness: 0.08)
        let pp = UFOSpots.localSurface(id: .moon, lat: -15.01, lonEast: 178.02, altitude: 0.004)
        let pn = UFOSpots.outwardNormal(id: .moon, local: pp)
        padN.simdPosition = bodyPos(pp)
        padN.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: bodyDir(pn))
        root.addChildNode(padN)
        return root
    }

    private func makeMonolith() -> SCNNode {
        // The reported Phobos monolith is a boulder-sized slab (~90 m).
        let h = 0.09
        let n = UFOVisuals.phobosSlab(heightKm: h)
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

    // MARK: Motion — roaming saucers / orbs
    // Appear by flying in from far away; leave by flying out. Never blink or pop hidden.
    // An observed (pinned) craft never departs. Models stay at true size: never enlarged
    // and never given a marker. Distance must not hide an object that would cover at
    // least ~1 screen pixel (sub-pixel at extreme range may naturally be invisible).

    private func craftEntity(_ i: Int) -> UFOEntity {
        crafts[i].kind == .orbs ? .orbs : .saucer(i)
    }

    private func isObserved(_ entity: UFOEntity) -> Bool { pinned == entity }

    private func stepCraft(_ i: Int, dt: CFTimeInterval, now: CFTimeInterval,
                           focusKm: V3, cameraKm: V3, sunKm: V3, focusRadius: Double) {
        var c = crafts[i]
        let entity = craftEntity(i)
        if !c.active {
            if now >= c.until {
                spawn(&c, now: now, cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius, arriving: true)
            }
            crafts[i] = c
            place(c, entity: entity, focusKm: focusKm, cameraKm: cameraKm)
            return
        }
        if now >= c.until, !isObserved(entity) {
            switchPhase(&c, now: now, cameraKm: cameraKm, focusKm: focusKm)
        }
        switch c.phase {
        case .away:
            break
        case .hover:
            break
        case .arrive, .cruise, .dash, .depart:
            c.pos = c.pos + c.vel * dt
        case .zig:
            c.pos = c.pos + c.vel * dt
            let w = 14.0 + Double(i)
            c.pos = c.pos + c.zigAxis * (c.zigAmp * sin(now * w) * dt * w)
        }
        if occludes(c.pos, cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius) {
            // Steer around the body; do not vanish.
            rightAngle(&c, camDist: max(length(focusKm - cameraKm), 1_000))
        }
        if c.phase == .depart, !isObserved(entity) {
            let far = length(c.pos - cameraKm) > length(focusKm - cameraKm) * 8 + 2e7
            if far { finishDepart(&c, now: now) }
        }
        crafts[i] = c
        place(c, entity: entity, focusKm: focusKm, cameraKm: cameraKm)
    }

    private func spawn(_ c: inout Craft, now: CFTimeInterval, cameraKm: V3, focusKm: V3,
                       focusRadius: Double, arriving: Bool) {
        // Start well off-axis and far, then fly in so the craft never pops into existence.
        var p = offAxisPoint(cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius, inward: false)
        p = cameraKm + (p - cameraKm) * 2.4
        if occludes(p, cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius) {
            p = offAxisPoint(cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius, inward: false)
        }
        c.pos = p
        let dest = offAxisPoint(cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius, inward: true)
        var dir = dest - p
        if length(dir) < 1 { dir = V3(1, 0, 0) }
        let camDist = max(length(focusKm - cameraKm), 1_000)
        let speed = camDist * (0.55 + 0.7 * rnd())
        c.vel = normalize(dir) * speed
        c.active = true
        c.node.isHidden = false
        if c.kind == .orbs {
            arrangeFormation(&c, scale: camDist * 0.012)
        }
        c.phase = arriving ? .arrive : .cruise
        c.until = now + (arriving ? 1.4 + rnd() * 1.2 : 0.6 + rnd() * 1.6)
    }

    private func switchPhase(_ c: inout Craft, now: CFTimeInterval, cameraKm: V3, focusKm: V3) {
        let camDist = max(length(focusKm - cameraKm), 1_000)
        let roll = rnd()
        switch c.phase {
        case .away:
            spawn(&c, now: now, cameraKm: cameraKm, focusKm: focusKm, focusRadius: 1, arriving: true)
        case .arrive:
            c.phase = roll < 0.45 ? .hover : .cruise
            if c.phase == .hover { c.vel = c.vel * 0.15 }
            c.until = now + 0.5 + rnd() * 1.6
        case .cruise:
            if roll < 0.22 {
                c.phase = .hover; c.vel = .zero; c.until = now + 0.35 + rnd() * 1.4
            } else if roll < 0.52 {
                rightAngle(&c, camDist: camDist)
                c.phase = .cruise; c.until = now + 0.4 + rnd() * 1.2
            } else if roll < 0.72 {
                c.phase = .dash
                c.vel = c.vel * (8 + 16 * rnd())
                if length(c.vel) < 1 { c.vel = V3(1, 0, 0) * camDist * 8 }
                c.until = now + 0.18 + rnd() * 0.35
            } else if roll < 0.90 {
                c.phase = .zig
                c.zigAmp = camDist * (0.04 + 0.06 * rnd())
                c.zigAxis = perp(c.vel)
                c.until = now + 0.4 + rnd() * 1.0
            } else {
                beginDepart(&c, now: now, cameraKm: cameraKm, focusKm: focusKm)
            }
        case .hover:
            if roll < 0.6 {
                rightAngle(&c, camDist: camDist)
                c.phase = .cruise; c.until = now + 0.5 + rnd() * 1.3
            } else {
                c.phase = .dash
                let dir = perp(V3(rnd() - 0.5, rnd() - 0.5, rnd() - 0.5))
                c.vel = dir * camDist * (6 + 14 * rnd())
                c.until = now + 0.18 + rnd() * 0.3
            }
        case .zig:
            if roll < 0.55 { rightAngle(&c, camDist: camDist); c.phase = .cruise; c.until = now + 0.5 + rnd() }
            else { beginDepart(&c, now: now, cameraKm: cameraKm, focusKm: focusKm) }
        case .dash:
            if roll < 0.5 { c.phase = .cruise; c.vel = c.vel * 0.2; c.until = now + 0.6 + rnd() }
            else { beginDepart(&c, now: now, cameraKm: cameraKm, focusKm: focusKm) }
        case .depart:
            finishDepart(&c, now: now)
        }
    }

    private func beginDepart(_ c: inout Craft, now: CFTimeInterval, cameraKm: V3, focusKm: V3) {
        c.phase = .depart
        c.active = true
        c.node.isHidden = false
        let away = normalize(c.pos - cameraKm)
        let camDist = max(length(focusKm - cameraKm), 1_000)
        let spd = max(length(c.vel), camDist * 4) * (2.5 + 3 * rnd())
        c.vel = away * spd
        c.until = now + 2.5 + rnd() * 2.0
    }

    private func finishDepart(_ c: inout Craft, now: CFTimeInterval) {
        c.active = false
        c.phase = .away
        c.node.isHidden = true
        c.vel = .zero
        c.until = now + (demo ? 0.6 : 4 + rnd() * 12)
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

    private func place(_ c: Craft, entity: UFOEntity, focusKm: V3, cameraKm: V3) {
        let size = UFOSpots.trueRadiusKm(entity) / SolarRenderer.unitKm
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
                m.simdScale = SIMD3<Float>(repeating: Float(size))
            }
        }
        c.node.isHidden = !c.active
    }

    // MARK: Siphons

    private func stepSiphons(dt: CFTimeInterval, now: CFTimeInterval, focusKm: V3,
                             cameraKm: V3, st: EphemerisState,
                             sunKm: V3, sunR: Double, force: Bool) {
        // Keep at least the cinematic siphon present when UFO mode is on so it never
        // pops out of existence, including from far away. A second siphon may join it.
        if force || demo {
            if !siphons[0].active { appearSiphon(0, now: now, st: st) }
            siphons[0].until = now + 30
        } else if !siphons[0].active, now >= nextSiphon {
            appearSiphon(0, now: now, st: st)
        }
        if siphons[0].active, !siphons[1].active, now >= nextSiphon + 6, !force, !demo {
            appearSiphon(1, now: now, st: st)
        }
        for i in siphons.indices {
            var s = siphons[i]
            if !s.active {
                s.body.isHidden = true
                s.beam.isHidden = true
                siphons[i] = s
                continue
            }
            let L = UFOSpots.siphonLayout(st: st, index: i)
            if force || demo, i == 0 {
                s.pos = L.sphere
            } else if now >= s.until, !force, !isObserved(.spot(.sunAnomalies)) {
                // Fly the sphere off the limb into space; hide only once it is far.
                let out = normalize(s.pos - sunKm)
                s.pos = s.pos + out * (sunR * 0.8 * dt)
                if length(s.pos - sunKm) > sunR * 18 {
                    s.active = false
                    s.body.isHidden = true
                    s.beam.isHidden = true
                    nextSiphon = now + (demo ? 3 : 8 + rnd() * 18)
                    siphons[i] = s
                    continue
                }
            } else {
                // Tiny limb drift, still overlapping the photosphere.
                s.pos = L.sphere
            }
            let attach = (force || demo) && i == 0 ? L.attach : sunKm + normalize(s.pos - sunKm) * sunR
            let tubeFrom = (force || demo) && i == 0 ? L.tubeFrom : s.pos + normalize(attach - s.pos) * (L.sphereRadiusKm * 0.92)
            let sphereR = (force || demo) && i == 0 ? L.sphereRadiusKm : UFOSpots.siphonLayout(st: st, index: i).sphereRadiusKm

            s.body.isHidden = false
            s.body.simdPosition = (s.pos - focusKm).sceneUnits
            s.body.simdScale = SIMD3<Float>(repeating: Float(sphereR / SolarRenderer.unitKm))

            let along = attach - tubeFrom
            let len = length(along) / SolarRenderer.unitKm
            s.beam.isHidden = false
            s.beam.simdPosition = (tubeFrom - focusKm).sceneUnits
            let dirS = along.sceneUnits
            let dlen = simd_length(dirS)
            if dlen > 1e-8 {
                s.beam.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: dirS / dlen)
            }
            let thick = (sphereR * 2.6) / SolarRenderer.unitKm  // visible tube ~6% of the sphere diameter
            s.beam.simdScale = SIMD3<Float>(Float(thick), Float(max(len, 1e-6)), Float(thick))
            siphons[i] = s
        }
    }

    private func appearSiphon(_ i: Int, now: CFTimeInterval, st: EphemerisState) {
        var s = siphons[i]
        let L = UFOSpots.siphonLayout(st: st, index: i)
        s.pos = L.sphere
        s.active = true
        s.fade = now
        s.until = now + (demo ? 20 : 8 + rnd() * 10)
        s.body.isHidden = false
        s.beam.isHidden = false
        siphons[i] = s
        nextSiphon = s.until + (demo ? 3 : 8 + rnd() * 18)
    }

    // MARK: Located anomalies
    // Always keep the 3D models in the scene at true size when UFO mode is on.
    // Never hide them because the camera is far, and never enlarge them to a minimum size.

    private func placeNearSun(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                              st: EphemerisState, pinned: UFOEntity?, demo: String?) {
        let sunR = Catalog.body(.sun).radiusKm
        sohoSphere.isHidden = false
        sohoCube.isHidden = false
        let sp = UFOSpots.sohoSphere(now: now, st: st, cam: cameraKm)
        let cu = UFOSpots.sohoCube(now: now, st: st, cam: cameraKm)
        sohoSphere.simdPosition = (sp - focusKm).sceneUnits
        sohoCube.simdPosition = (cu - focusKm).sceneUnits
        // Reported "planet-sized" near-Sun objects, fixed (not distance-scaled).
        let rs = Float(sunR * 0.22 / SolarRenderer.unitKm)
        let rc = Float(sunR * 0.18 / SolarRenderer.unitKm)
        sohoSphere.simdScale = SIMD3<Float>(repeating: rs)
        sohoCube.simdScale = SIMD3<Float>(repeating: rc)
        sohoCube.simdEulerAngles = SIMD3<Float>(0.3, Float(now * 0.08), 0.2)
        _ = pinned; _ = demo
    }

    private func placeEarthVisitors(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                                    st: EphemerisState, pinned: UFOEntity?, demo: String?) {
        let earth = st[.earth]
        let shotEarth = demo == "ufoearth"
        let pinBK = pinned?.spot == .blackKnight || shotEarth
        let p = UFOSpots.blackKnight(now: now, st: st)
        blackKnight.isHidden = false
        blackKnight.simdPosition = (p - focusKm).sceneUnits
        let bk = Float(UFOSpots.trueRadiusKm(.spot(.blackKnight)) / SolarRenderer.unitKm)
        blackKnight.simdScale = SIMD3<Float>(repeating: bk)
        _ = pinBK

        placeCluster(stsDots, center: UFOSpots.sts75Center(now: now, st: st,
                                                           pinned: pinned?.spot == .sts75 || shotEarth || demo == "ufosts75"),
                     now: now, focusKm: focusKm, cameraKm: cameraKm,
                     spacing: 0.8, line: true,
                     sizeKm: UFOSpots.trueRadiusKm(.spot(.sts75)))

        placeCluster(issLights, center: UFOSpots.issLightsCenter(now: now, st: st,
                                                                 pinned: pinned?.spot == .issLights || shotEarth || demo == "ufoiss"),
                     now: now, focusKm: focusKm, cameraKm: cameraKm,
                     spacing: 0.35, line: false,
                     sizeKm: UFOSpots.trueRadiusKm(.spot(.issLights)), twinkle: true)

        placePhoenix(now: now, focusKm: focusKm, cameraKm: cameraKm, st: st,
                     pinned: pinned?.spot == .phoenix || shotEarth || demo == "ufophoenix")

        let ttPin = pinned?.spot == .ticTac || shotEarth || demo == "ufotictac"
        let tp = UFOSpots.ticTac(now: now, st: st, pinned: ttPin)
        ticTac.isHidden = false
        ticTac.simdPosition = (tp - focusKm).sceneUnits
        let ts = Float(UFOSpots.trueRadiusKm(.spot(.ticTac)) * 2 / SolarRenderer.unitKm) // capsule length ~ 2 r
        ticTac.simdScale = SIMD3<Float>(repeating: ts)
        let velGuess = cross(tp - earth, V3(0, 0, 1))
        if length(velGuess) > 1 {
            let fwd = normalize(Frames.eclToScene * velGuess)
            ticTac.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0),
                                                to: SIMD3<Float>(Float(fwd.x), Float(fwd.y), Float(fwd.z)))
        }
    }

    private func placePhoenix(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                              st: EphemerisState, pinned: Bool) {
        let c = UFOSpots.phoenixCenter(now: now, st: st, pinned: pinned)
        var along = cross(c - st[.earth], V3(0, 0, 1))
        if length(along) < 1 { along = V3(1, 0, 0) }
        along = normalize(along)
        let up = normalize(c - st[.earth])
        let n = phoenixLights.count
        let sizeKm = UFOSpots.trueRadiusKm(.spot(.phoenix))
        for i in 0..<n {
            let t = Double(i) - Double(n - 1) / 2
            let p = c + along * (t * 0.35) + up * (abs(t) * 0.12)
            phoenixLights[i].isHidden = false
            let size = sizeKm / SolarRenderer.unitKm
            phoenixLights[i].simdPosition = (p - focusKm).sceneUnits
            phoenixLights[i].simdScale = SIMD3<Float>(repeating: Float(size))
        }
        _ = cameraKm
    }

    private func placeCluster(_ nodes: [SCNNode], center: V3, now: CFTimeInterval,
                              focusKm: V3, cameraKm: V3,
                              spacing: Double, line: Bool, sizeKm: Double, twinkle: Bool = false) {
        for (i, n) in nodes.enumerated() {
            n.isHidden = false
            let t = Double(i) - Double(nodes.count - 1) / 2
            let wobble = V3(sin(now * 0.7 + Double(i)), cos(now * 0.5 + Double(i) * 1.3), sin(now * 0.4 + Double(i)))
            let off = line
                ? V3(t * spacing, 0, sin(t * 0.4) * spacing * 0.2) + wobble * (spacing * 0.15)
                : wobble * (spacing * (0.6 + 0.3 * Double(i % 3)))
            let p = center + off
            var s = sizeKm / SolarRenderer.unitKm
            if twinkle { s *= 0.7 + 0.5 * (0.5 + 0.5 * sin(now * 7 + Double(i) * 1.7)) }
            n.simdPosition = (p - focusKm).sceneUnits
            n.simdScale = SIMD3<Float>(repeating: Float(s))
        }
        _ = cameraKm
    }

    private func placeSaturn(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                             st: EphemerisState, pinned: UFOEntity?, demo: String?) {
        let p = UFOSpots.saturnObject(now: now, st: st)
        let axis = UFOSpots.saturnAxis(now: now, st: st)
        saturnObj.isHidden = false
        saturnObj.simdPosition = (p - focusKm).sceneUnits
        let axisS = (Frames.eclToScene * axis)
        let a = SIMD3<Float>(Float(axisS.x), Float(axisS.y), Float(axisS.z))
        saturnObj.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0), to: simd_normalize(a))
        let len = Float(UFOSpots.trueRadiusKm(.spot(.saturnObject)) * 2 / SolarRenderer.unitKm)
        saturnObj.simdScale = SIMD3<Float>(len, len, len)
        _ = pinned; _ = demo; _ = cameraKm
    }

    private func placeOumuamua(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                               st: EphemerisState, pinned: UFOEntity?, demo: String?) {
        let force = pinned?.spot == .oumuamua || demo == "ufoumuamua"
        let (p, axis) = UFOSpots.oumuamua(now: now, pinned: force)
        oumuamua.isHidden = false
        oumuamua.simdPosition = (p - focusKm).sceneUnits
        let axisS = Frames.eclToScene * axis
        oumuamua.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0),
                                              to: SIMD3<Float>(Float(axisS.x), Float(axisS.y), Float(axisS.z)))
        oumuamua.simdEulerAngles.x += Float(now * 0.15)
        let len = Float(UFOSpots.trueRadiusKm(.spot(.oumuamua)) * 2 / SolarRenderer.unitKm)
        oumuamua.simdScale = SIMD3<Float>(len, len, len)
        _ = cameraKm
    }

    private func placeMoonApollo(now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                                 st: EphemerisState, pinned: UFOEntity?, demo: String?) {
        let force = pinned?.spot == .apollo || demo == "ufoapollo"
        let c = UFOSpots.apolloCenter(now: now, st: st, pinned: force)
        var right = cross(c - st[.moon], V3(0, 0, 1))
        if length(right) < 1 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, c - st[.moon]))
        let sizeKm = UFOSpots.trueRadiusKm(.spot(.apollo))
        for (i, n) in apolloOrbs.enumerated() {
            n.isHidden = false
            let t = Double(i) - 2
            let p = c + right * (t * 0.25) + up * (sin(now * 0.6 + Double(i)) * 0.08)
            let size = sizeKm / SolarRenderer.unitKm
            n.simdPosition = (p - focusKm).sceneUnits
            n.simdScale = SIMD3<Float>(repeating: Float(size))
        }
        _ = cameraKm
    }

    private func placeSky(now: CFTimeInterval, pinned: UFOEntity?, demo: String?) {
        let wowA = (pinned?.spot == .wow || demo == "ufowow") ? 1.0 : UFOSpots.wowPulse(now: now)
        // Stay in the sky at all times; the pulse only changes brightness (no pop-in).
        wowNode.isHidden = false
        if let m = wowNode.geometry?.firstMaterial {
            m.transparency = CGFloat(1 - 0.15 * max(wowA, 0.08))
            m.emission.intensity = CGFloat(0.4 + 2.4 * wowA)
        }
        if let beam = wowNode.childNodes.first, let m = beam.geometry?.firstMaterial {
            m.transparency = CGFloat(1 - 0.45 * max(wowA, 0.08))
        }
        let b = (pinned?.spot == .tabby || demo == "ufotabby") ? min(UFOSpots.tabbyBrightness(now: now), 0.55) : UFOSpots.tabbyBrightness(now: now)
        tabbyNode.isHidden = false
        tabbyRing.isHidden = false
        if let m = tabbyNode.geometry?.firstMaterial {
            m.emission.intensity = CGFloat(0.3 + 2.2 * b)
            m.transparency = CGFloat(1 - 0.12 * max(b, 0.15))
        }
        tabbyRing.opacity = CGFloat(0.25 + 0.45 * (1 - b))
    }

    private func seedDemo(now: CFTimeInterval, cameraKm: V3, focusKm: V3, sunKm: V3, sunR: Double) {
        if !crafts[0].active, now > 0.2 {
            spawn(&crafts[0], now: now, cameraKm: cameraKm, focusKm: focusKm,
                  focusRadius: Catalog.body(.sun).radiusKm, arriving: false)
        }
        if let i = crafts.firstIndex(where: { $0.kind == .orbs && !$0.active }), now > 0.4 {
            spawn(&crafts[i], now: now, cameraKm: cameraKm, focusKm: focusKm,
                  focusRadius: Catalog.body(.sun).radiusKm, arriving: false)
            crafts[i].phase = .hover
            crafts[i].vel = .zero
            crafts[i].until = now + 8
        }
        if !siphons[0].active, now > 0.3 {
            appearSiphon(0, now: now, st: Ephemeris.state(jd: 2_460_000))
        }
        _ = sunKm; _ = sunR
    }

    private func publishTracks(now: CFTimeInterval, focusKm: V3, cameraKm: V3, st: EphemerisState) {
        var out: [UFOTrack] = []
        func add(_ entity: UFOEntity, _ pos: V3, _ vel: V3, _ fwd: V3) {
            var f = fwd
            if length(f) < 1e-8 { f = length(vel) > 1 ? vel : V3(1, 0, 0) }
            out.append(UFOTrack(entity: entity, position: pos, velocity: vel,
                                radiusKm: UFOSpots.trueRadiusKm(entity), forward: normalize(f)))
        }
        for i in crafts.indices where crafts[i].active {
            add(craftEntity(i), crafts[i].pos, crafts[i].vel, crafts[i].vel)
        }
        if siphons[0].active {
            add(.spot(.sunAnomalies), siphons[0].pos, .zero, siphons[0].pos - st[.sun])
        }
        add(.spot(.blackKnight), UFOSpots.blackKnight(now: now, st: st), .zero,
            cross(UFOSpots.blackKnight(now: now, st: st) - st[.earth], V3(0, 0, 1)))
        add(.spot(.saturnObject), UFOSpots.saturnObject(now: now, st: st), .zero,
            UFOSpots.saturnAxis(now: now, st: st))
        let (op, oa) = UFOSpots.oumuamua(now: now, pinned: pinned?.spot == .oumuamua)
        add(.spot(.oumuamua), op, oa * 20, oa)
        add(.spot(.ticTac), UFOSpots.ticTac(now: now, st: st, pinned: pinned?.spot == .ticTac), .zero,
            cross(UFOSpots.ticTac(now: now, st: st, pinned: pinned?.spot == .ticTac) - st[.earth], V3(0, 0, 1)))
        add(.spot(.sts75), UFOSpots.sts75Center(now: now, st: st, pinned: pinned?.spot == .sts75), .zero, V3(1, 0, 0))
        add(.spot(.issLights), UFOSpots.issLightsCenter(now: now, st: st, pinned: pinned?.spot == .issLights), .zero, V3(1, 0, 0))
        add(.spot(.phoenix), UFOSpots.phoenixCenter(now: now, st: st, pinned: pinned?.spot == .phoenix), .zero, V3(1, 0, 0))
        add(.spot(.apollo), UFOSpots.apolloCenter(now: now, st: st, pinned: pinned?.spot == .apollo), .zero, V3(1, 0, 0))
        let cyd = surfaceEcl(.mars, lat: 40.75, lonEast: -9.46, st: st)
        add(.spot(.cydonia), cyd, .zero, cyd - st[.mars])
        let mb = surfaceEcl(.moon, lat: -15, lonEast: 178, st: st)
        add(.spot(.moonBase), mb, .zero, mb - st[.moon])
        let ph = surfaceEcl(.phobos, lat: 7.4, lonEast: -159.6, st: st)
        add(.spot(.phobosMonolith), ph, .zero, ph - st[.phobos])
        add(.spot(.wow), st[.earth] + UFOSpots.wowDir * (Catalog.body(.earth).radiusKm * 4), .zero, UFOSpots.wowDir)
        add(.spot(.tabby), st[.sun] + UFOSpots.tabbyDir * 2.4e7, .zero, UFOSpots.tabbyDir)
        tracks = out
        _ = focusKm; _ = cameraKm
    }

    private func surfaceEcl(_ id: BodyID, lat: Double, lonEast: Double, st: EphemerisState) -> V3 {
        let R = Ephemeris.orientation(id, state: st)
        return st[id] + R * UFOSpots.localSurface(id: id, lat: lat, lonEast: lonEast, altitude: 0)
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
