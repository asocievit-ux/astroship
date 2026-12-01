import simd
import SceneKit
import SpriteKit
import UIKit
import AstroCore

/// Builds the solar-system scene and updates it every frame on SceneKit's render thread.
///
/// Scale is true: real radii and distances. Precision is kept with a floating origin: every
/// frame, positions are computed in Double (km) and the focused body is placed at the scene origin.
/// 1 scene unit = 1000 km.
final class SolarRenderer: NSObject, SCNSceneRendererDelegate {
    static let unitKm = 1000.0

    let state: ViewerState
    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let skyRoot = SCNNode()
    private let sunLight = SCNNode()
    private var containers: [SCNNode] = []      // per body, positioned
    private var orientNodes: [SCNNode] = []     // per body, rotated
    private var meshNodes: [SCNNode] = []       // per body, scaled mesh
    private var orbitNodes: [BodyID: SCNNode] = [:]
    private var trailNodes: [BodyID: SCNNode] = [:]
    private struct TrailCache {
        var h: Double
        var points: [Int: V3] = [:]
        var builtLast = Int.min
        var anchorJD = 0.0
        var color = SIMD3<Float>(1, 1, 1)
        init(h: Double) { self.h = h }
    }
    private var trailCache: [BodyID: TrailCache] = [:]
    private var trailHeads: [BodyID: SCNNode] = [:]
    private var orbitBuiltRel: [BodyID: V3] = [:]
    private var orbitHeads: [BodyID: SCNNode] = [:]
    private var orbitFineNodes: [BodyID: SCNNode] = [:]
    private var headColor: [BodyID: SIMD3<Float>] = [:]
    private var orbitBuiltAt: [BodyID: Double] = [:]
    private let sunTrailNode = SCNNode()
    private let motionArrow = SCNNode()
    private let beltNode = SCNNode()
    private var belt: [(a: Float, n: Float, m0: Float, rot: simd_float3x3)] = []
    private var beltBuiltJD = -1.0
    private var cometTails: [BodyID: SCNNode] = [:]
    private var sunGlow = SCNNode()
    private var sdoOverlay = SCNNode()
    private var sdoLimb = SCNNode()
    private var sdoFade: Double = 0
    private var smoothZNear: Double = 0.01
    private var smoothGlow: Double = 1
    private var lastRenderTime: CFTimeInterval = 0
    private var lastMode: FrameMode?
    weak var view: SCNView?
    /// Called on the main queue ~4x per second with the latest ephemeris (for the info panel).
    var onSnapshot: (@MainActor (EphemerisState) -> Void)?
    private var lastSnapshot: CFTimeInterval = 0
    private let ufos = UFOField()

    init(state: ViewerState) {
        self.state = state
        super.init()
        build()
    }

    // MARK: Build

    private func build() {
        scene.background.contents = UIColor.black
        let cam = SCNCamera()
        cam.fieldOfView = 50
        cam.projectionDirection = .vertical
        cam.automaticallyAdjustsZRange = false
        cam.zNear = 0.01
        cam.zFar = 1e9
        cam.wantsHDR = false
        cameraNode.camera = cam
        scene.rootNode.addChildNode(cameraNode)

        // Sky: Milky Way glow sphere and the bright-star catalogue, both at "infinity" around the camera.
        let skyMesh = Geo.sphere(segments: 72, rings: 36, inward: true)
        let skyMat = SCNMaterial()
        skyMat.lightingModel = .constant
        skyMat.diffuse.contents = Geo.texture("sky_milkyway.jpg")
        skyMat.diffuse.mipFilter = .linear
        skyMat.isDoubleSided = true
        skyMat.writesToDepthBuffer = false
        skyMat.readsFromDepthBuffer = false
        skyMesh.firstMaterial = skyMat
        let skyNode = SCNNode(geometry: skyMesh)
        skyNode.renderingOrder = -100
        skyRoot.addChildNode(skyNode)
        if let stars = Geo.starField() {
            let starNode = SCNNode(geometry: stars)
            starNode.renderingOrder = -99
            skyRoot.addChildNode(starNode)
        }
        skyRoot.simdOrientation = Mat3.identity.sceneQuaternion   // ecliptic axes
        scene.rootNode.addChildNode(skyRoot)
        ufos.root.renderingOrder = 18
        scene.rootNode.addChildNode(ufos.root)
        ufos.attachSky(skyRoot)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light!.type = .ambient
        ambient.light!.intensity = 35
        scene.rootNode.addChildNode(ambient)
        sunLight.light = SCNLight()
        sunLight.light!.type = .omni
        sunLight.light!.intensity = 1150
        sunLight.light!.attenuationStartDistance = 0
        sunLight.light!.attenuationEndDistance = 0
        scene.rootNode.addChildNode(sunLight)

        for body in Catalog.all { addBody(body) }
        ufos.attachSurfaces(mars: orientNodes[BodyID.mars.rawValue],
                            moon: orientNodes[BodyID.moon.rawValue],
                            phobos: orientNodes[BodyID.phobos.rawValue])
        attachSDOOverlay()

        let glow = SCNPlane(width: 1, height: 1)
        let gm = SCNMaterial()
        gm.lightingModel = .constant
        gm.diffuse.contents = Geo.texture("sun_glow.png")
        gm.blendMode = .add
        gm.writesToDepthBuffer = false
        gm.isDoubleSided = true
        glow.firstMaterial = gm
        sunGlow = SCNNode(geometry: glow)
        sunGlow.constraints = [SCNBillboardConstraint()]
        sunGlow.renderingOrder = 50
        containers[BodyID.sun.rawValue].addChildNode(sunGlow)

        buildBelt()
        scene.rootNode.addChildNode(beltNode)
        scene.rootNode.addChildNode(sunTrailNode)
    }

    private func addBody(_ body: Body) {
        let container = SCNNode()
        container.name = body.key
        let orient = SCNNode()
        let mesh = SCNNode(geometry: Geo.sphere(segments: body.kind == .planet || body.kind == .star ? 96 : 48,
                                                rings: body.kind == .planet || body.kind == .star ? 48 : 24))
        mesh.name = body.key
        let r = Float(body.radiusKm / Self.unitKm)
        mesh.simdScale = SIMD3<Float>(Float(body.shape.x), Float(body.shape.y), Float(body.shape.z)) * r
        let m = SCNMaterial()
        if body.kind == .star {
            m.lightingModel = .constant
            m.diffuse.contents = Geo.texture("sun.jpg")
            m.multiply.contents = UIColor(red: 1, green: 0.93, blue: 0.8, alpha: 1)
        } else {
            m.lightingModel = .lambert
            if let t = body.texture, let img = Geo.texture("\(t).jpg") {
                m.diffuse.contents = img
                if t == "moon" && body.id != .moon {
                    m.multiply.contents = UIColor(red: body.color.0, green: body.color.1, blue: body.color.2, alpha: 1)
                }
            } else {
                m.diffuse.contents = UIColor(red: body.color.0, green: body.color.1, blue: body.color.2, alpha: 1)
            }
        }
        m.diffuse.mipFilter = .linear
        m.diffuse.minificationFilter = .linear
        m.diffuse.magnificationFilter = .linear
        m.diffuse.maxAnisotropy = 8
        mesh.geometry?.firstMaterial = m
        orient.addChildNode(mesh)

        if body.id == .earth, let clouds = Geo.texture("earth_clouds.jpg") {
            let c = SCNNode(geometry: Geo.sphere())
            let cm = SCNMaterial()
            cm.lightingModel = .lambert
            cm.diffuse.contents = clouds          // white clouds on black, added on top of the lit surface
            cm.blendMode = .add
            cm.writesToDepthBuffer = false
            c.geometry?.firstMaterial = cm
            c.simdScale = SIMD3<Float>(repeating: r * 1.006)
            c.renderingOrder = 10
            orient.addChildNode(c)
        }
        if body.id == .saturn, let ring = Geo.texture("saturn_ring.png") {
            let g = Geo.ring(inner: Float(74_500 / Self.unitKm), outer: Float(140_220 / Self.unitKm))
            let rm = SCNMaterial()
            rm.lightingModel = .lambert
            rm.diffuse.contents = ring
            rm.isDoubleSided = true
            rm.transparencyMode = .aOne
            rm.writesToDepthBuffer = false
            g.firstMaterial = rm
            let n = SCNNode(geometry: g)
            n.renderingOrder = 20
            orient.addChildNode(n)
        }
        if body.kind == .comet {
            let tail = cometTailNode()
            tail.renderingOrder = 30
            tail.isHidden = true
            container.addChildNode(tail)
            cometTails[body.id] = tail
        }
        container.addChildNode(orient)
        scene.rootNode.addChildNode(container)
        containers.append(container)
        orientNodes.append(orient)
        meshNodes.append(mesh)
    }

    /// Comet tail along +Y from the nucleus at the origin (unit length; scaled per frame): a narrow blue
    /// ion tail and a wider, slightly curved, warm dust tail, each three crossed additive sprites that
    /// fade with distance from the nucleus and towards their edges, plus a small soft coma.
    private func cometTailNode() -> SCNNode {
        let root = SCNNode()
        func sprite(_ tex: String, width: CGFloat, height: CGFloat) -> SCNNode {
            let n = SCNNode()
            // One plane per tail; each frame it is spun about the tail axis to face the camera
            // (crossed planes showed hard lines when seen edge-on).
            let plane = SCNPlane(width: width, height: height)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = Geo.texture(tex)
            m.blendMode = .add
            m.writesToDepthBuffer = false
            m.isDoubleSided = true
            plane.firstMaterial = m
            let p = SCNNode(geometry: plane)
            p.position = SCNVector3(0, Float(height) / 2, 0)
            n.addChildNode(p)
            return n
        }
        let ion = sprite("comet_ion.png", width: 0.09, height: 1.0)
        root.addChildNode(ion)
        let dust = sprite("comet_dust.png", width: 0.22, height: 0.7)
        dust.eulerAngles.z = 0.22          // dust lags behind the orbit: a gentle offset from the ion tail
        root.addChildNode(dust)
        let coma = SCNPlane(width: 0.014, height: 0.014)
        let cm = SCNMaterial()
        cm.lightingModel = .constant
        cm.diffuse.contents = Geo.texture("comet_coma.png")
        cm.blendMode = .add
        cm.writesToDepthBuffer = false
        coma.firstMaterial = cm
        let comaNode = SCNNode(geometry: coma)
        comaNode.constraints = [SCNBillboardConstraint()]
        root.addChildNode(comaNode)
        return root
    }

    private func buildMotionArrow() {
        let shaft = SCNCylinder(radius: 0.02, height: 1)
        let head = SCNCone(topRadius: 0, bottomRadius: 0.07, height: 0.18)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = UIColor(red: 1, green: 0.8, blue: 0.3, alpha: 1)
        m.blendMode = .add
        shaft.firstMaterial = m; head.firstMaterial = m
        let s = SCNNode(geometry: shaft); s.position = SCNVector3(0, 0.5, 0)
        let h = SCNNode(geometry: head); h.position = SCNVector3(0, 1.09, 0)
        motionArrow.addChildNode(s); motionArrow.addChildNode(h)
        motionArrow.isHidden = true
    }

    private func buildBelt() {
        var rng = SystemRandomNumberGenerator()
        belt.removeAll()
        for _ in 0..<2600 {
            // main belt 2.1 - 3.3 au, avoiding the Kirkwood gaps roughly
            var a = Float.random(in: 2.1...3.3, using: &rng)
            if abs(a - 2.5) < 0.03 || abs(a - 2.82) < 0.03 || abs(a - 2.95) < 0.02 { a += 0.06 }
            let inc = Float.random(in: -1...1, using: &rng) * Float.random(in: 0...1, using: &rng) * 0.3
            let node = Float.random(in: 0...(2 * .pi), using: &rng)
            let m0 = Float.random(in: 0...(2 * .pi), using: &rng)
            let n = Float(Kepler.gaussK) / powf(a, 1.5)          // rad/day
            let rz = simd_float3x3(simd_quatf(angle: node, axis: SIMD3(0, 0, 1)))
            let rx = simd_float3x3(simd_quatf(angle: inc, axis: SIMD3(1, 0, 0)))
            belt.append((a, n, m0, rz * rx))
        }
        beltNode.simdOrientation = Mat3.identity.sceneQuaternion
    }

    private func updateBelt(jd: Double) {
        guard abs(jd - beltBuiltJD) > 0.05 || beltNode.geometry == nil else { return }
        beltBuiltJD = jd
        let d = Float((jd - AstroTime.j2000).truncatingRemainder(dividingBy: 1_000_000))
        let au = Float(Frames.au / Self.unitKm)
        let pts: [SIMD3<Float>] = belt.map { b in
            let m = b.m0 + b.n * d
            return b.rot * SIMD3<Float>(cos(m) * b.a * au, sin(m) * b.a * au, 0)
        }
        beltNode.geometry = Geo.points(pts, size: 2.6, color: UIColor(white: 0.72, alpha: 1))
    }

    // MARK: Orbits and trails

    private func visible(_ body: Body, _ o: DisplayOptions) -> Bool {
        switch body.kind {
        case .moon: return o.moons
        case .dwarf: return o.dwarfs
        case .comet: return o.comets
        default: return true
        }
    }

    /// How often to regenerate an orbit from the current ephemeris. Fast time and the Moon
    /// refresh every frame (or almost); other moons are nearly fixed circles.
    private func orbitRefreshDays(_ b: Body) -> Double {
        if abs(state.clock.rate) >= 86_400 { return 0 }
        if b.id == .moon { return 0.02 }
        if b.kind == .moon { return 30 }
        if b.kind == .comet { return 0.5 }
        return 0.05
    }

    private func orbitSegmentCount(_ b: Body) -> Int {
        switch b.kind {
        case .comet: return 2160
        case .moon: return b.id == .moon ? 1440 : 960
        default: return 1440
        }
    }

    private func rebuildOrbits(jd: Double, cameraKm: V3) {
        for body in Catalog.all where body.kind != .star {
            if let t = orbitBuiltAt[body.id], abs(jd - t) < orbitRefreshDays(body) { continue }
            orbitBuiltAt[body.id] = jd
            let pts = Ephemeris.orbitPolyline(body.id, jd: jd, count: orbitSegmentCount(body))
            guard let first = pts.first else { continue }
            orbitBuiltRel[body.id] = first
            let f = pts.map { $0.sceneUnits }
            let c = SIMD3<Float>(Float(body.color.0), Float(body.color.1), Float(body.color.2)) * (body.kind == .moon ? 0.35 : 0.45)
            let g = Geo.lineStrip(f, colors: Array(repeating: c, count: f.count), closed: true)
            let node = lineNode(&orbitNodes, body.id, order: 5)
            node.geometry = g
        }
        refineOrbitsNearCamera(jd: jd, cameraKm: cameraKm)
    }

    /// When the camera is close to an orbit, the full-loop polyline is too coarse
    /// (segments look like chords). Overlay a densely sampled open arc around the
    /// body, covering the visible stretch, so the path stays a smooth ellipse.
    private func refineOrbitsNearCamera(jd: Double, cameraKm: V3) {
        for body in Catalog.all where body.kind != .star {
            let fine = lineNode(&orbitFineNodes, body.id, order: 6)
            let parentNode = orbitNodes[body.id]
            let hidden = parentNode?.isHidden ?? true
            fine.isHidden = hidden
            guard !hidden else { continue }
            fine.simdPosition = parentNode?.simdPosition ?? .zero
            let parentKm: V3
            if let p = body.parent {
                parentKm = Ephemeris.position(p, jd: jd)
            } else {
                parentKm = .zero
            }
            let rel = Ephemeris.relativeToParent(body.id, jd: jd)
            let a = max(length(rel), 1)
            let camRel = cameraKm - parentKm
            let camDist = max(length(camRel - rel), 1)
            let coarseSeg = 2 * .pi * a / Double(orbitSegmentCount(body))
            // A coarse segment subtending more than ~1.5° at the camera is visibly polygonal.
            guard coarseSeg > camDist * 0.026 else { fine.isHidden = true; continue }
            let halfVis = camDist * tan(ScenicFraming.fovY / 2) * 1.6
            let windowKm = max(halfVis * 2.4, camDist * 0.8)
            let frac = min(0.25, windowKm / (2 * .pi * a))
            let targetSeg = max(camDist * 0.012, 1)
            let n = min(2048, max(257, Int((2 * windowKm) / targetSeg) + 1)) | 1
            let pts = Ephemeris.orbitArc(body.id, jd: jd, fromFraction: -frac, toFraction: frac, count: n)
            guard pts.count >= 2 else { fine.isHidden = true; continue }
            let c = SIMD3<Float>(Float(body.color.0), Float(body.color.1), Float(body.color.2)) * (body.kind == .moon ? 0.35 : 0.45)
            let f = pts.map { $0.sceneUnits }
            fine.geometry = Geo.lineStrip(f, colors: Array(repeating: c, count: f.count), closed: false)
            if let m = parentNode?.geometry?.firstMaterial { fine.geometry?.firstMaterial = m }
        }
    }

    private func orbitHead(_ id: BodyID) -> SCNNode {
        if let n = orbitHeads[id] { return n }
        let n = SCNNode()
        n.renderingOrder = 5
        scene.rootNode.addChildNode(n)
        orbitHeads[id] = n
        return n
    }

    private func trailHead(_ id: BodyID) -> SCNNode {
        if let n = trailHeads[id] { return n }
        let n = SCNNode()
        n.renderingOrder = 6
        scene.rootNode.addChildNode(n)
        trailHeads[id] = n
        return n
    }

    private func lineNode(_ dict: inout [BodyID: SCNNode], _ id: BodyID, order: Int) -> SCNNode {
        if let n = dict[id] { return n }
        let n = SCNNode()
        n.renderingOrder = order
        scene.rootNode.addChildNode(n)
        dict[id] = n
        return n
    }

    private func trailDuration(_ id: BodyID) -> Double {
        let p = Catalog.periodDays(id) ?? 365
        switch Catalog.body(id).kind {
        case .moon: return p * 2
        case .comet: return min(p, 365.25 * 80)
        default: return min(p * 1.5, 365.25 * 60)
        }
    }

    private static let trailBodies: [BodyID] = [.mercury, .venus, .earth, .moon, .mars, .jupiter, .saturn, .uranus, .neptune,
                                                .pluto, .ceres, .eris, .haumea, .makemake, .halley, .encke, .swiftTuttle]

    /// Galactic-frame trails, smooth at every speed:
    /// - samples sit on a fixed time grid (multiples of `h`), so the curve never "swims" when rebuilt;
    /// - heliocentric sample positions are cached, so only new grid points are computed each frame;
    /// - the strip is rebuilt whenever a grid point is added (every frame at high speed, no round-robin cap);
    /// - a short head segment joins the last grid point to the body's exact position every frame.
    private func updateTrails(jd: Double, sunRel: SIMD3<Float>, options: DisplayOptions, show: Bool) {
        let vKmPerDay = GalacticMotion.velocityEcliptic * 86_400
        // Simulated days per display frame: at high speed the grid is coarsened (in powers of two, so
        // it stays stable) to about four new points per frame, but never below 48 points per orbit.
        let daysPerFrame = abs(state.clock.rate) / 86_400 / 60
        for id in Self.trailBodies {
            let body = Catalog.body(id)
            let node = lineNode(&trailNodes, id, order: 6)
            let head = trailHead(id)
            let on = show && visible(body, options)
            node.isHidden = !on
            head.isHidden = !on
            guard on else { continue }
            let dur = trailDuration(id)
            let baseSamples = body.kind == .comet ? 1200 : (id == .moon ? 360 : 720)
            let baseH = dur / Double(baseSamples)
            let period = Catalog.periodDays(id) ?? dur
            var h = baseH
            while h < daysPerFrame / 4, h * 2 <= period / 48 { h *= 2 }
            let samples = max(2, Int((dur / h).rounded()))
            let last = Int((jd / h).rounded(.down))
            let first = last - samples + 1
            var cache = trailCache[id] ?? TrailCache(h: h)
            if cache.h != h { cache = TrailCache(h: h) }
            if cache.builtLast != last || node.geometry == nil {
                // drop old grid points, compute only the missing ones
                cache.points = cache.points.filter { $0.key >= first && $0.key <= last }
                var pts: [SIMD3<Float>] = []
                pts.reserveCapacity(samples)
                for i in first...last {
                    let t = Double(i) * h
                    let helio: V3
                    if let c = cache.points[i] { helio = c } else {
                        helio = Ephemeris.position(id, jd: t)
                        cache.points[i] = helio
                    }
                    pts.append((helio + vKmPerDay * (t - jd)).sceneUnits)
                }
                let base = SIMD3<Float>(Float(body.color.0), Float(body.color.1), Float(body.color.2))
                let n = pts.count
                var colors = [SIMD3<Float>](); colors.reserveCapacity(n)
                for i in 0..<n {
                    let t = Float(i) / Float(max(n - 1, 1))
                    colors.append(base * (0.08 + 0.92 * t * t))
                }
                node.geometry = Geo.lineStrip(pts, colors: colors, closed: false)
                cache.builtLast = last
                cache.anchorJD = jd
                cache.color = base
                trailCache[id] = cache
            }
            // Vertices are relative to the Sun at anchorJD; the Sun has moved since.
            node.simdPosition = sunRel + (vKmPerDay * (cache.anchorJD - jd)).sceneUnits
            // Head: last grid point -> exact current position (relative to the current Sun).
            let tLast = Double(last) * h
            let pLast = (cache.points[last] ?? Ephemeris.position(id, jd: tLast)) + vKmPerDay * (tLast - jd)
            let pNow = Ephemeris.position(id, jd: jd)
            let a = pLast.sceneUnits, b = pNow.sceneUnits
            let d = b - a
            let len = simd_length(d)
            if len > 0 {
                head.simdPosition = sunRel + a
                head.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0), to: d / len)
                head.simdScale = SIMD3<Float>(repeating: len)
                if head.geometry == nil || headColor[id] != cache.color {
                    headColor[id] = cache.color
                    head.geometry = Geo.lineStrip([.zero, SIMD3<Float>(1, 0, 0)], colors: [cache.color, cache.color], closed: false)
                }
            }
        }

        // The Sun's own straight path and its direction of travel.
        sunTrailNode.isHidden = !show
        if show {
            if sunTrailNode.geometry == nil {
                let len = 365.25 * 60 * 86_400
                let p0 = (GalacticMotion.velocityEcliptic * -len).sceneUnits
                sunTrailNode.geometry = Geo.lineStrip([p0, .zero],
                                                      colors: [SIMD3<Float>(0, 0, 0), SIMD3<Float>(1.0, 0.75, 0.3)], closed: false)
            }
            sunTrailNode.simdPosition = sunRel
        }
    }

    // MARK: Per frame

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let jd = state.clock.jd
        let st = Ephemeris.state(jd: jd)
        let options = state.options
        let mode = state.mode
        let now = CACurrentMediaTime()

        // Focus (floating origin), including a fly-to transition.
        var focusKm = st[state.focus]
        var dist = state.distanceKm
        if let fly = state.fly {
            let s = min(1, (now - fly.start) / fly.duration)
            let e = s * s * (3 - 2 * s)
            let pa = st[fly.from], pb = st[fly.to]
            focusKm = pa + (pb - pa) * e
            let gap = length(pb - pa)
            let bump = log(max(1, gap / max(fly.d0, fly.d1))) * 0.55
            dist = exp(log(fly.d0) + (log(fly.d1) - log(fly.d0)) * e + bump * sin(.pi * s))
            if s >= 1 {
                state.fly = nil
                state.distanceKm = fly.d1
                dist = fly.d1
            }
        }

        // Bodies
        for body in Catalog.all {
            let i = body.id.rawValue
            let rel = (st.positions[i] - focusKm).sceneUnits
            containers[i].simdPosition = rel
            containers[i].isHidden = !visible(body, options)
            orientNodes[i].simdOrientation = Ephemeris.orientation(body.id, state: st).sceneQuaternion
        }
        let sunRel = containers[BodyID.sun.rawValue].simdPosition
        sunLight.simdPosition = sunRel

        // Camera: tour / launch / sleep / picker approach may supply an explicit ecliptic pose;
        // otherwise orbit the focus. Tour is evaluated from this same `st` (after the bodies
        // were placed) so a tiny, fast moon is followed rigidly with no float jitter.
        let camPos: SIMD3<Float>
        let zNear: Double
        let locked: CameraPose? = {
            if let pose = state.approachPose(now: now) {
                if state.approachHold == nil, let fly = state.approachFly,
                   now - fly.start >= fly.duration {
                    state.finishApproach(pose, at: st)
                }
                return pose
            }
            // Continue the arrival pose, locked to the moving body — do not snap to the orbit camera.
            if let pose = state.followPose() { return pose }
            if let pose = state.tourPose(state: st, now: now) { return pose }
            if let p = state.customPose { return p }
            if state.sleepFraming {
                let p = SleepFraming.pose(sun: st[.sun], saturn: st[.saturn])
                return CameraPose(position: p.position, lookAt: p.lookAt)
            }
            if let shot = state.scenicShot {
                return state.scenicCenterOnBody
                    ? ScenicFraming.tourPose(shot, state: st, drift: state.scenicDrift)
                    : ScenicFraming.pose(shot, state: st, drift: state.scenicDrift)
            }
            return nil
        }()
        if let pose = locked {
            camPos = (pose.position - focusKm).sceneUnits
            let lookPos = (pose.lookAt - focusKm).sceneUnits
            let upS = (Frames.eclToScene * pose.up)
            let up = SIMD3<Float>(Float(upS.x), Float(upS.y), Float(upS.z))
            cameraNode.simdPosition = camPos
            cameraNode.simdLook(at: lookPos, up: up, localFront: SIMD3<Float>(0, 0, -1))
            let z = Double(simd_length(lookPos - camPos))
            zNear = max(z * 0.04, 1e-5)
        } else {
            let yaw = state.yaw, pitch = state.pitch
            let dUnits = dist / Self.unitKm
            let dir = SIMD3<Double>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
            camPos = SIMD3<Float>(Float(dir.x * dUnits), Float(dir.y * dUnits), Float(dir.z * dUnits))
            cameraNode.simdPosition = camPos
            cameraNode.simdLook(at: .zero, up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
            let focusBody = Catalog.body(state.fly?.to ?? state.focus)
            let surface = max(dUnits - focusBody.radiusKm / Self.unitKm, focusBody.radiusKm / Self.unitKm * 0.05)
            zNear = max(surface * 0.05, 1e-5)
        }
        // Smooth z-near / glow so a tour departure or arrival cannot flash the exposure
        // or pop a texture/LOD clip. z-far is always large enough that true-size UFOs
        // in the solar system are not clipped when the camera is far away.
        let dt = lastRenderTime > 0 ? min(max(now - lastRenderTime, 0), 0.08) : 1.0 / 60
        lastRenderTime = now
        if smoothZNear <= 0 { smoothZNear = zNear }
        let a = 1 - exp(-dt / 0.12)
        // Never clip the look-at point; ease toward the target.
        let safeNear = min(zNear, max(zNear, 1e-5))
        smoothZNear = smoothZNear * (1 - a) + safeNear * a
        smoothZNear = min(smoothZNear, zNear * 1.25)
        let zN = max(smoothZNear, 1e-5)
        let zF = max(zN * 1e7, 1e8)   // ≥ 1e8 units = 1e11 km, well past the heliopause
        cameraNode.camera?.zNear = zN
        cameraNode.camera?.zFar = zF
        skyRoot.simdPosition = camPos
        skyRoot.simdScale = SIMD3<Float>(repeating: Float(zN * 1e8))

        // Sun glow: at least a few percent of the screen so the Sun is findable from far away.
        let sunDist = Double(simd_length(sunRel - camPos))
        let glowSize = max(BodyID.sun.radiusUnits * 9, sunDist * 0.07)
        if smoothGlow <= 0 { smoothGlow = glowSize }
        smoothGlow = smoothGlow * (1 - a) + glowSize * a
        sunGlow.simdScale = SIMD3<Float>(repeating: Float(smoothGlow))
        updateSDOOverlay(want: state.sdoLook, dt: dt)

        // Orbits / trails / belt
        if mode != lastMode { lastMode = mode; trailCache.removeAll() }
        let camEcl = focusKm + V3(Double(camPos.x), -Double(camPos.z), Double(camPos.y)) * Self.unitKm
        rebuildOrbits(jd: jd, cameraKm: camEcl)
        let showOrbits = options.orbits && mode == .heliocentric
        for (id, node) in orbitNodes {
            let body = Catalog.body(id)
            node.isHidden = !(showOrbits && visible(body, options))
            if node.isHidden {
                orbitHeads[id]?.isHidden = true
                orbitFineNodes[id]?.isHidden = true
                continue
            }
            let parentRel = body.parent.map { containers[$0.rawValue].simdPosition } ?? sunRel
            node.simdPosition = parentRel
            orbitFineNodes[id]?.simdPosition = parentRel
            if body.kind == .moon, body.parent != nil {
                // only near the parent, so moon orbits do not clutter the overview
                let a = length(Ephemeris.relativeToParent(id, jd: jd)) / Self.unitKm
                node.isHidden = Double(simd_length(parentRel - camPos)) > a * 60
                if node.isHidden { orbitFineNodes[id]?.isHidden = true }
            }
            // Live head: join the path (built at orbitBuiltAt) to the body's exact
            // parent-relative position this frame, so the planet cannot sit off the line.
            let head = orbitHead(id)
            head.isHidden = node.isHidden
            if !node.isHidden, let built = orbitBuiltRel[id] {
                let now = Ephemeris.relativeToParent(id, jd: jd)
                let a = built.sceneUnits, b = now.sceneUnits
                let d = b - a
                let len = simd_length(d)
                if len > 1e-6 {
                    head.simdPosition = parentRel + a
                    head.simdOrientation = simd_quatf(from: SIMD3<Float>(1, 0, 0), to: d / len)
                    head.simdScale = SIMD3<Float>(repeating: len)
                    if head.geometry == nil {
                        head.geometry = Geo.lineStrip([.zero, SIMD3<Float>(1, 0, 0)],
                                                      colors: [SIMD3<Float>(1, 1, 1), SIMD3<Float>(1, 1, 1)], closed: false)
                        if let m = node.geometry?.firstMaterial { head.geometry?.firstMaterial = m }
                    }
                } else {
                    head.isHidden = true
                }
            }
        }
        updateTrails(jd: jd, sunRel: sunRel, options: options, show: options.trails && mode == .galactic)
        if mode == .galactic {
            let v = normalize(Frames.eclToScene * GalacticMotion.velocityEcliptic)
            motionArrow.simdPosition = sunRel
            motionArrow.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0),
                                                     to: SIMD3<Float>(Float(v.x), Float(v.y), Float(v.z)))
            let s = Float(max(sunDist * 0.18, 2e5))
            motionArrow.simdScale = SIMD3<Float>(s, s, s)
        }
        // From far away (> 40 AU) the belt would read as a ring around the Sun: hide it there.
        beltNode.isHidden = !options.belt || sunDist > 6.0e6
        if !beltNode.isHidden {
            beltNode.simdPosition = sunRel
            updateBelt(jd: jd)
        }

        // Comet tails point away from the Sun; length grows near perihelion.
        for (id, tail) in cometTails {
            let p = st[id]
            let rAU = length(p) / Frames.au
            tail.isHidden = rAU > 5 || !options.comets
            if tail.isHidden { continue }
            let len = min(1.5e8, 2.0e7 / pow(max(rAU, 0.3), 2)) / Self.unitKm
            let away = normalize(Frames.eclToScene * p)
            let yAx = SIMD3<Float>(Float(away.x), Float(away.y), Float(away.z))
            let nucleus = tail.parent?.simdWorldPosition ?? .zero
            var toCam = camPos - nucleus
            toCam -= dot(toCam, yAx) * yAx
            if length(toCam) < 1e-6 { toCam = abs(yAx.y) < 0.9 ? SIMD3<Float>(0, 1, 0) - yAx.y * yAx : SIMD3<Float>(1, 0, 0) - yAx.x * yAx }
            let zAx = normalize(toCam)
            let xAx = cross(yAx, zAx)
            tail.simdOrientation = simd_quatf(simd_float3x3(columns: (xAx, yAx, zAx)))
            tail.simdScale = SIMD3<Float>(Float(len), Float(len), Float(len))
            tail.simdPosition = .zero          // the tail starts at the nucleus
        }

        let items = LabelLayout.compute(renderer: self, state: st, cameraPos: camPos, options: options, focus: state.focus)
        state.labels = items
        state.markers = items.map { ScreenMarker(id: $0.id, point: $0.point, radius: $0.radius) }

        let args = ProcessInfo.processInfo.arguments
        let shotDemo: String? = {
            guard args.contains("-shot") else { return nil }
            for name in ["ufoumuamua", "ufoearth", "ufosaturn", "ufomars", "ufomoon",
                         "ufophobos", "ufowow", "ufotabby", "ufospots", "ufo",
                         "ufoapollo", "ufosts75", "ufoiss", "ufotictac", "ufophoenix",
                         "ufoinfo", "ufoview"] {
                if args.contains(name) { return name }
            }
            return nil
        }()
        ufos.update(enabled: state.ufoMode, now: now, focusKm: focusKm, cameraKm: camEcl,
                    sunKm: st[.sun], st: st, focusRadius: Catalog.body(state.focus).radiusKm,
                    pinned: state.ufoEntity, demo: shotDemo)
        state.ufoTracks = ufos.tracks
        // Invisible hit areas only. UFOs stay at true size: no glowing point, no minimum
        // pixel enlargement. Do not cull by distance; if a model would cover ~1 px it
        // must still draw (z-far is set generously above). Sub-pixel dots may vanish naturally.
        if state.ufoMode {
            let viewSize = state.viewSize
            let fovHalfTan = tan(cameraFovRadians / 2)
            var marks: [UFOMarker] = []
            for tr in ufos.tracks {
                let p = (tr.position - focusKm).sceneUnits
                guard let (pt, depth) = project(p, viewSize: viewSize) else { continue }
                let pixR = CGFloat(Float(tr.radiusKm / Self.unitKm) / (depth * fovHalfTan)) * viewSize.height / 2
                marks.append(UFOMarker(entity: tr.entity, point: pt, radius: max(0, pixR)))
            }
            state.ufoMarkers = marks
        } else {
            state.ufoMarkers = []
        }

        if now - lastSnapshot > 0.25 {
            lastSnapshot = now
            let cb = onSnapshot
            Task { @MainActor in cb?(st) }
        }
    }


    private func attachSDOOverlay() {
        let sun = containers[BodyID.sun.rawValue]
        let r = Float(Catalog.body(.sun).radiusKm / Self.unitKm)
        let sphere = SCNSphere(radius: CGFloat(r * 1.002))
        sphere.segmentCount = 192
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = Geo.texture("ufo_sdo_aia171.jpg")
        mat.diffuse.mipFilter = .linear
        mat.diffuse.minificationFilter = .linear
        mat.diffuse.magnificationFilter = .linear
        mat.transparency = 1
        // View-space limb brightening (AIA 171-style rim), not a baked equator texture.
        mat.shaderModifiers = [
            .surface: """
            #pragma body
            float ndv = clamp(dot(_surface.normal, _surface.view), 0.0, 1.0);
            float rim = pow(1.0 - ndv, 2.6);
            _surface.emission = _surface.emission + float4(1.15, 0.82, 0.22, 1.0) * rim * 1.6;
            """
        ]
        sphere.firstMaterial = mat
        sdoOverlay = SCNNode(geometry: sphere)
        sdoOverlay.renderingOrder = 8
        sdoOverlay.opacity = 0
        sdoOverlay.isHidden = true
        sun.addChildNode(sdoOverlay)

        let limb = SCNSphere(radius: CGFloat(r * 1.006))
        limb.segmentCount = 96
        let lm = SCNMaterial()
        lm.lightingModel = .constant
        lm.diffuse.contents = UIColor.clear
        lm.emission.contents = Geo.texture("ufo_sdo_limb.png")
        lm.emission.intensity = 1.1
        lm.transparent.contents = Geo.texture("ufo_sdo_limb.png")
        lm.blendMode = .add
        lm.writesToDepthBuffer = false
        limb.firstMaterial = lm
        sdoLimb = SCNNode(geometry: limb)
        sdoLimb.renderingOrder = 9
        sdoLimb.opacity = 0
        sdoLimb.isHidden = true
        sun.addChildNode(sdoLimb)
    }

    private func updateSDOOverlay(want: Bool, dt: CFTimeInterval) {
        let a = 1 - exp(-dt / 0.45)
        sdoFade = sdoFade * (1 - a) + (want ? 1 : 0) * a
        let on = sdoFade > 0.01
        sdoOverlay.isHidden = !on
        sdoLimb.isHidden = !on
        sdoOverlay.opacity = CGFloat(sdoFade)
        sdoLimb.opacity = CGFloat(sdoFade)
    }

    // MARK: Projection helpers (render thread)

    /// Screen position in UIKit points (origin top-left) and the camera-space depth; nil when behind the camera.
    func project(_ p: SIMD3<Float>, viewSize: CGSize) -> (CGPoint, Float)? {
        let inv = cameraNode.simdWorldTransform.inverse
        let c = inv * SIMD4<Float>(p.x, p.y, p.z, 1)
        guard c.z < 0 else { return nil }
        let fov = Float((cameraNode.camera?.fieldOfView ?? 50) * .pi / 180)
        let f = Float(viewSize.height) / 2 / tan(fov / 2)
        let x = Float(viewSize.width) / 2 + c.x * f / -c.z
        let y = Float(viewSize.height) / 2 - c.y * f / -c.z
        return (CGPoint(x: CGFloat(x), y: CGFloat(y)), -c.z)
    }

    func containerPosition(_ id: BodyID) -> SIMD3<Float> { containers[id.rawValue].simdPosition }
    var cameraFovRadians: Float { Float((cameraNode.camera?.fieldOfView ?? 50) * .pi / 180) }
}

extension BodyID {
    var radiusUnits: Double { Catalog.body(self).radiusKm / SolarRenderer.unitKm }
}
