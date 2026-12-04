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
    private var trailNodes: [BodyID: SCNNode] = [:]
    private struct TrailCache {
        var h: Double
        var points: [Int: V3] = [:]
        var builtLast = Int.min
        var anchorJD = 0.0
        var color = SIMD3<Float>(1, 1, 1)
        /// Drawn vertices (scene units, relative to the node), kept for tap picking.
        var local: [SIMD3<Float>] = []
        init(h: Double) { self.h = h }
    }
    private var trailCache: [BodyID: TrailCache] = [:]
    private var trailHeads: [BodyID: SCNNode] = [:]
    /// One drawn orbit: the closed osculating ellipse (Double, parent frame) and its Float
    /// vertices relative to a floating origin — the vertex nearest the camera when built.
    private struct OrbitLine {
        let node: SCNNode
        var ptsKm: [V3] = []
        var local: [SIMD3<Float>] = []
        var originKm = V3.zero
        var originCamKm = 0.0
        var builtJd = -Double.greatestFiniteMagnitude
        var detailed = false
        var color = SIMD3<Float>(1, 1, 1)
    }
    private var orbits: [BodyID: OrbitLine] = [:]
    private var headColor: [BodyID: SIMD3<Float>] = [:]
    private var appearAt: [BodyID: CFTimeInterval] = [:]
    private static let appearFadeSeconds: CFTimeInterval = 1.5
    private let sunTrailNode = SCNNode()
    private let beltNode = SCNNode()
    /// Main asteroid belt exactly as in App Store version 1.0.0 (build 21): 2600 random points
    /// between 2.1 and 3.3 au, additive grey dots of 0.8-2.6 pt, hidden beyond 40 au.
    private var belt: [(a: Float, n: Float, m0: Float, rot: simd_float3x3)] = []
    private var beltBuiltJD = -1.0
    private var cometTails: [BodyID: SCNNode] = [:]
    private var sunGlow = SCNNode()
    /// One procedural saucer parented to each of the eight planets (build 44 event).
    private var ufoNodes: [BodyID: SCNNode] = [:]
    private var lastMode: FrameMode?
    weak var view: SCNView?
    /// Called on the main queue ~4x per second with the latest ephemeris (for the info panel).
    var onSnapshot: (@MainActor (EphemerisState) -> Void)?
    private var lastSnapshot: CFTimeInterval = 0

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
        for id in UFOEvent.planets {
            let n = UFOCraft.node()
            n.isHidden = true
            n.name = "ufo.\(id)"
            containers[id.rawValue].addChildNode(n)
            ufoNodes[id] = n
        }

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


    /// Hover a small glowing saucer beside each planet for 30 s at every :00 and :30 local time.
    private func updateUFOs(camPos: SIMD3<Float>) {
        let alpha = FlightTiming.ufoEnabled ? UFOEvent.opacity(at: UFOEvent.now()) : 0
        let t = UFOEvent.now().timeIntervalSinceReferenceDate
        for id in UFOEvent.planets {
            guard let node = ufoNodes[id] else { continue }
            if alpha <= 0 {
                node.isHidden = true
                continue
            }
            let body = Catalog.body(id)
            let R = body.radiusKm / Self.unitKm
            // Saturn's rings reach ~2.4 radii; sit just outside. Other planets: a close hover.
            let orbitR = R * (id == .saturn ? 3.4 : 2.5)
            let size = R * 0.12
            if UFOEvent.screenshotBesideCamera == id {
                let planet = containers[id.rawValue].simdPosition
                var toCam = camPos - planet
                let len = simd_length(toCam)
                if len > 1e-5 {
                    toCam /= len
                    var up = SIMD3<Float>(0, 1, 0)
                    if abs(simd_dot(up, toCam)) > 0.92 { up = SIMD3<Float>(1, 0, 0) }
                    var side = simd_normalize(simd_cross(toCam, up))
                    // Offset sideways and a little toward the camera so the craft sits
                    // beside the globe (outside Saturn's rings) and in front of it.
                    let lateral: Float = id == .saturn ? 3.15 : 1.85
                    let toward: Float = id == .saturn ? 1.15 : 0.85
                    node.simdPosition = side * Float(R) * lateral + toCam * Float(R) * toward
                    node.simdScale = SIMD3<Float>(repeating: Float(size))
                    node.opacity = 1
                    node.isHidden = false
                    continue
                }
            }
            let phase = Double(id.rawValue) * 1.73
            let period = 28.0 + Double(id.rawValue % 4) * 3
            let ang = t / period * 2 * .pi + phase
            let inc = Float(0.30 + 0.04 * Double(id.rawValue % 5))
            let bob = Float(sin(t * 1.1 + phase) * orbitR * 0.06)
            let c = Float(cos(ang)), s = Float(sin(ang))
            node.simdPosition = SIMD3<Float>(c * Float(orbitR),
                                             s * sin(inc) * Float(orbitR) + bob,
                                             s * cos(inc) * Float(orbitR))
            node.simdScale = SIMD3<Float>(repeating: Float(size))
            node.opacity = CGFloat(alpha)
            node.isHidden = false
            // Gentle blink on the rim lamps.
            let pulse = 0.55 + 0.45 * sin(t * 6 + phase)
            for child in node.childNodes where child.name == "lamp" {
                child.opacity = CGFloat(pulse)
            }
        }
    }

    private func visible(_ body: Body, _ o: DisplayOptions) -> Bool {
        switch body.kind {
        case .moon: return o.moons
        case .dwarf: return o.dwarfs
        case .comet: return o.comets
        default: return true
        }
    }

    /// How long a drawn ellipse stays valid before the elements are re-read (simulated days).
    /// The Moon's osculating ellipse changes quickly; Kepler bodies hardly at all.
    private func orbitMaxAgeDays(_ b: Body) -> Double {
        if b.id == .moon { return 0.05 }
        if b.kind == .comet { return 0.5 }
        return 1
    }

    /// Draw every visible orbit as one closed line strip (shared material, vertex colours).
    /// Rebuilt only when the ellipse is stale, the body has moved off vertex 0 by a visible
    /// amount, or the detail level changes; re-based on a new floating origin when the camera
    /// has moved away from the old one. No per-frame tessellation.
    private func updateOrbits(st: EphemerisState, focusKm: V3, cameraKm: V3, options: DisplayOptions,
                              show: Bool, tap: inout [BodyID: TapLine]) {
        let jd = st.jd
        for body in Catalog.all where body.kind != .star {
            let id = body.id
            let parentKm: V3 = body.parent.map { st[$0] } ?? .zero
            let bodyRel = st[id] - parentKm
            var on = show && visible(body, options)
            if on, body.kind == .moon, body.parent != nil {
                // Moon orbits only near their planet, so they do not clutter the overview.
                on = length(cameraKm - parentKm) < length(bodyRel) * 60
            }
            guard on else {
                orbits[id]?.node.isHidden = true
                continue
            }
            var line = orbits[id] ?? {
                let n = SCNNode()
                n.renderingOrder = 5
                self.scene.rootNode.addChildNode(n)
                let c = SIMD3<Float>(Float(body.color.0), Float(body.color.1), Float(body.color.2))
                    * (body.kind == .moon ? 0.35 : 0.45)
                return OrbitLine(node: n, color: c)
            }()
            let camParent = cameraKm - parentKm
            let camToBody = max(length(camParent - bodyRel), 1)
            // Dense ring when the camera is near the path, light ring from afar.
            var nearKm = camToBody
            if !line.ptsKm.isEmpty {
                var i = 0
                while i < line.ptsKm.count {
                    nearKm = min(nearKm, length(camParent - line.ptsKm[i]))
                    i += 4
                }
            }
            let detailed = nearKm < 0.3 * max(length(bodyRel), 1)
            var rebuilt = false
            if line.ptsKm.isEmpty || abs(jd - line.builtJd) >= orbitMaxAgeDays(body) || detailed != line.detailed
                || length(bodyRel - line.ptsKm[0]) > 0.004 * camToBody,
               let el = OrbitPath.ellipse(id, jd: jd) {
                line.ptsKm = el.points(count: OrbitPath.sampleCount(id, eccentricity: el.e, detailed: detailed))
                line.builtJd = jd
                line.detailed = detailed
                rebuilt = true
            }
            guard !line.ptsKm.isEmpty else { continue }
            if rebuilt || line.local.isEmpty
                || length(camParent - line.originKm) > 2 * max(line.originCamKm, 1_000) {
                var origin = line.ptsKm[0], best = length(camParent - origin)
                for p in line.ptsKm {
                    let d = length(camParent - p)
                    if d < best { best = d; origin = p }
                }
                line.originKm = origin
                line.originCamKm = best
                line.local = line.ptsKm.map { ($0 - origin).sceneUnits }
                line.node.geometry = Geo.lineStrip(line.local, colors: Array(repeating: line.color, count: line.local.count),
                                                   closed: true)
            }
            // Node origin converted in Double; vertices near the camera are small Floats.
            line.node.simdPosition = (parentKm + line.originKm - focusKm).sceneUnits
            line.node.isHidden = false
            orbits[id] = line
            tap[id] = TapLine(origin: line.node.simdPosition, points: line.local, closed: true)
        }
    }

    /// Near plane (see `DepthRange`): bounded by the look distance and by the nearest body's
    /// surface, so the planet just left is never clipped while the look target is far away.
    private func depthNear(lookDistance z: Double, camPos: SIMD3<Float>) -> Double {
        var nearest = Double.infinity
        for body in Catalog.all {
            let d = Double(simd_length(containers[body.id.rawValue].simdPosition - camPos))
            // 2.6 radii also covers Saturn's rings.
            nearest = min(nearest, d - body.radiusKm / Self.unitKm * 2.6)
        }
        return DepthRange.near(lookDistance: z, nearestSurface: nearest)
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
    private func updateTrails(jd: Double, sunRel: SIMD3<Float>, options: DisplayOptions, show: Bool,
                              tap: inout [BodyID: TapLine]) {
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
                cache.local = pts
                trailCache[id] = cache
            }
            // Vertices are relative to the Sun at anchorJD; the Sun has moved since.
            node.simdPosition = sunRel + (vKmPerDay * (cache.anchorJD - jd)).sceneUnits
            tap[id] = TapLine(origin: node.simdPosition, points: cache.local, closed: false)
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

        let dist = state.distanceKm
        // Camera pose first: tour / launch / sleep / picker flights supply an explicit ecliptic
        // pose. The floating origin is then the CAMERA itself (Double km -> small Float), not the
        // focused body: during a flight away from a planet the focus is already the far
        // destination, and an origin millions of units away quantised the camera and the planet
        // in 60-500 km steps, which made the departure planet shake.
        let locked: CameraPose? = {
            if let pose = state.approachPose(now: now) {
                if state.approachFinished(now: now) { state.finishApproach(pose, at: st) }
                return pose
            }
            if let player = state.tourPlayer { return player(now, st) }
            // Continue the arrival pose, locked to the moving body — do not snap to the orbit camera.
            if let pose = state.followPose() { return pose }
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
        let focusKm: V3 = locked?.position ?? st[state.focus]
        let camPos: SIMD3<Float>
        let zNear: Double

        // Bodies: place first; visibility / fade runs after zNear is known.
        for body in Catalog.all {
            let i = body.id.rawValue
            let rel = (st.positions[i] - focusKm).sceneUnits
            containers[i].simdPosition = rel
            orientNodes[i].simdOrientation = Ephemeris.orientation(body.id, state: st).sceneQuaternion
        }
        let sunRel = containers[BodyID.sun.rawValue].simdPosition
        sunLight.simdPosition = sunRel

        if let pose = locked {
            camPos = (pose.position - focusKm).sceneUnits
            let lookPos = (pose.lookAt - focusKm).sceneUnits
            let upS = (Frames.eclToScene * pose.up)
            let up = SIMD3<Float>(Float(upS.x), Float(upS.y), Float(upS.z))
            cameraNode.simdPosition = camPos
            cameraNode.simdLook(at: lookPos, up: up, localFront: SIMD3<Float>(0, 0, -1))
            let z = Double(simd_length(lookPos - camPos))
            zNear = depthNear(lookDistance: z, camPos: camPos)
        } else {
            let yaw = state.yaw, pitch = state.pitch
            let dUnits = dist / Self.unitKm
            let dir = SIMD3<Double>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
            camPos = SIMD3<Float>(Float(dir.x * dUnits), Float(dir.y * dUnits), Float(dir.z * dUnits))
            cameraNode.simdPosition = camPos
            cameraNode.simdLook(at: .zero, up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
            let focusBody = Catalog.body(state.focus)
            let surface = max(dUnits - focusBody.radiusKm / Self.unitKm, focusBody.radiusKm / Self.unitKm * 0.05)
            zNear = depthNear(lookDistance: surface, camPos: camPos)
        }
        cameraNode.camera?.zNear = zNear
        cameraNode.camera?.zFar = zNear * 1e10
        skyRoot.simdPosition = camPos
        skyRoot.simdScale = SIMD3<Float>(repeating: Float(zNear * 1e8))

        // Fade bodies in over ~1.5 s when they become unclipped, instead of popping
        // on a visibility or near-plane threshold during a tour flight.
        for body in Catalog.all {
            let i = body.id.rawValue
            let on = visible(body, options)
            let dist = Double(simd_length(containers[i].simdPosition - camPos))
            let inFront = dist > zNear * 1.1
            if on && inFront {
                if appearAt[body.id] == nil { appearAt[body.id] = now }
                let a = min(1, (now - appearAt[body.id]!) / Self.appearFadeSeconds)
                containers[i].isHidden = false
                containers[i].opacity = CGFloat(a)
            } else {
                appearAt[body.id] = nil
                containers[i].isHidden = !on
                containers[i].opacity = on ? 0 : 1
            }
        }

        updateUFOs(camPos: camPos)

        // Sun glow: at least a few percent of the screen so the Sun is findable from far away.
        let sunDist = Double(simd_length(sunRel - camPos))
        let glowSize = max(BodyID.sun.radiusUnits * 9, sunDist * 0.07)
        sunGlow.simdScale = SIMD3<Float>(repeating: Float(glowSize))

        // Orbits / trails / belt
        if mode != lastMode { lastMode = mode; trailCache.removeAll() }
        let camEcl = focusKm + V3(Double(camPos.x), -Double(camPos.z), Double(camPos.y)) * Self.unitKm
        let showOrbits = options.orbits && mode == .heliocentric
        var tap: [BodyID: TapLine] = [:]
        updateOrbits(st: st, focusKm: focusKm, cameraKm: camEcl, options: options, show: showOrbits, tap: &tap)
        updateTrails(jd: jd, sunRel: sunRel, options: options, show: options.trails && mode == .galactic, tap: &tap)
        state.tapLines = tap
        // Belt as in version 1.0.0: hidden from far away (> 40 au), where it would read as a ring.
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

        // During a tour the chrome is hidden and a tap only ends the tour, so skip the
        // per-frame label/marker layout (a noticeable cost with 40 bodies).
        if !state.tourPerformance {
            let items = LabelLayout.compute(renderer: self, state: st, cameraPos: camPos, options: options, focus: state.focus)
            state.labels = items
            state.markers = items.map { ScreenMarker(id: $0.id, point: $0.point, radius: $0.radius) }
        }

        if now - lastSnapshot > 0.25 {
            lastSnapshot = now
            let cb = onSnapshot
            Task { @MainActor in cb?(st) }
        }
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

    /// On-screen pieces of a drawn orbit / trail, clipped at the near plane (main thread,
    /// at tap time). The node origin and the small local vertices are transformed separately
    /// so near-camera points keep their precision.
    func screenPieces(_ line: TapLine, viewSize: CGSize) -> [[SIMD2<Double>]] {
        let inv = cameraNode.simdWorldTransform.inverse
        let o4 = inv * SIMD4<Float>(line.origin.x, line.origin.y, line.origin.z, 1)
        let o = SIMD3<Double>(Double(o4.x), Double(o4.y), Double(o4.z))
        let c0 = inv.columns.0, c1 = inv.columns.1, c2 = inv.columns.2
        let cam: [SIMD3<Double>] = line.points.map { p in
            let r = SIMD3<Float>(c0.x, c0.y, c0.z) * p.x + SIMD3<Float>(c1.x, c1.y, c1.z) * p.y
                + SIMD3<Float>(c2.x, c2.y, c2.z) * p.z
            return o + SIMD3<Double>(Double(r.x), Double(r.y), Double(r.z))
        }
        let f = Double(viewSize.height) / 2 / tan(Double(cameraFovRadians) / 2)
        let near = max(Double(cameraNode.camera?.zNear ?? 0.01), 1e-6)
        return OrbitHit.project(cameraSpace: cam, closed: line.closed, near: near, focal: f,
                                center: SIMD2(Double(viewSize.width) / 2, Double(viewSize.height) / 2))
    }

    func containerPosition(_ id: BodyID) -> SIMD3<Float> { containers[id.rawValue].simdPosition }
    var cameraFovRadians: Float { Float((cameraNode.camera?.fieldOfView ?? 50) * .pi / 180) }
}

extension BodyID {
    var radiusUnits: Double { Catalog.body(self).radiusKm / SolarRenderer.unitKm }
}
