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
    /// Real-scale main belt (AstroCore); positions are Sun-relative km.
    private let belt = AsteroidBelt()
    private var beltPositions: [V3] = []
    private var beltBuiltJD = -Double.greatestFiniteMagnitude
    private var beltBuiltWall: CFTimeInterval = 0
    private static let beltMaterial: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = UIColor.white
        m.blendMode = .add
        m.writesToDepthBuffer = false
        return m
    }()
    /// On-screen point radii (pixels) the visible asteroids are binned into.
    private static let beltRadii: [Float] = [1.0, 1.3, 1.7, 2.2, 2.6, 3.1, 3.7, 4.4, 5.2, 6.2, 7.5, 9.5, 12, 16, 21, 28, 37, 50, 66, 90]
    private var cometTails: [BodyID: SCNNode] = [:]
    private var sunGlow = SCNNode()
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
        // Particles only: no ring line, no exaggerated sizes (see AsteroidBelt).
        beltNode.simdOrientation = Mat3.identity.sceneQuaternion
        beltNode.renderingOrder = 5
    }

    /// Draw the asteroids that are bright enough to see from the camera this frame, each as
    /// bright as it would really look (faint star-like point) or as its true disc when the camera
    /// is right next to it. From far away nothing passes, so the belt is simply not drawn.
    /// Vertices are relative to the floating origin (focus) and computed in Double.
    private func updateBelt(jd: Double, sunKm: V3, focusKm: V3, cameraKm: V3, viewportHeightPx: Double) {
        // Re-solve the 24k orbits when time has moved, at most ~10 times a second.
        let wall = CACurrentMediaTime()
        if beltPositions.isEmpty || (abs(jd - beltBuiltJD) > 0.02 && wall - beltBuiltWall > 0.1) {
            beltBuiltJD = jd
            beltBuiltWall = wall
            beltPositions = belt.positions(jd: jd)
        }
        let camSun = cameraKm - sunKm
        let vis = belt.visible(positions: beltPositions, camera: camSun)
        guard !vis.isEmpty else {
            beltNode.geometry = nil
            return
        }
        let fov = Double(cameraFovRadians)
        let focal = max(viewportHeightPx, 1) / 2 / tan(fov / 2)   // pixels per radian
        let pixelScale = max(1, viewportHeightPx / max(Double(state.viewSize.height), 1))
        var verts: [SCNVector3] = []
        var colors: [SIMD4<Float>] = []
        var bins = [[UInt32]](repeating: [], count: Self.beltRadii.count)
        verts.reserveCapacity(vis.count); colors.reserveCapacity(vis.count)
        for (k, m) in vis {
            let pKm = beltPositions[k] + sunKm
            let rel = (pKm - focusKm).sceneUnits
            let dist = max(length(beltPositions[k] - camSun), 1)
            // Star-like point for unresolved asteroids; true angular radius once resolved.
            let starR = AsteroidBelt.pointRadius(magnitude: m) * pixelScale
            let discR = belt.asteroids[k].diameterKm * 0.5 / dist * focal
            let rPx = Float(max(starR, discR))
            let bin = Self.beltRadii.lastIndex { $0 <= rPx } ?? 0
            let b = Float(discR > starR ? 1 : AsteroidBelt.brightness(magnitude: m))
            let tint: SIMD3<Float> = belt.asteroids[k].albedo > 0.12 ? SIMD3(0.86, 0.80, 0.72) : SIMD3(0.72, 0.72, 0.74)
            bins[bin].append(UInt32(verts.count))
            verts.append(SCNVector3(rel.x, rel.y, rel.z))
            colors.append(SIMD4<Float>(tint * b, 1))
        }
        let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let colorSource = SCNGeometrySource(data: colorData, semantic: .color, vectorCount: colors.count,
                                            usesFloatComponents: true, componentsPerVector: 4,
                                            bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
                                            dataStride: MemoryLayout<SIMD4<Float>>.stride)
        var elements: [SCNGeometryElement] = []
        for (i, idx) in bins.enumerated() where !idx.isEmpty {
            let el = SCNGeometryElement(indices: idx, primitiveType: .point)
            el.pointSize = 1e-6
            el.minimumPointScreenSpaceRadius = CGFloat(Self.beltRadii[i])
            el.maximumPointScreenSpaceRadius = CGFloat(Self.beltRadii[i])
            elements.append(el)
        }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: verts), colorSource], elements: elements)
        g.materials = elements.map { _ in Self.beltMaterial }
        beltNode.geometry = g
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

    /// Near plane: never larger than 4% of the look distance (depth precision), but also
    /// never so large that a long tour hop clips the inner solar system (bodies used to
    /// pop in as zNear shrank). Floor keeps a 50 km near plane on close-ups.
    private func depthNear(lookDistance z: Double) -> Double {
        max(1e-5, min(z * 0.04, max(z * 0.0003, 0.05)))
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

        // Focus (floating origin), including a fly-to transition.
        let focusKm = st[state.focus]
        let dist = state.distanceKm

        // Bodies: place first; visibility / fade runs after zNear is known.
        for body in Catalog.all {
            let i = body.id.rawValue
            let rel = (st.positions[i] - focusKm).sceneUnits
            containers[i].simdPosition = rel
            orientNodes[i].simdOrientation = Ephemeris.orientation(body.id, state: st).sceneQuaternion
        }
        let sunRel = containers[BodyID.sun.rawValue].simdPosition
        sunLight.simdPosition = sunRel

        // Camera: tour / launch / sleep / picker approach may supply an explicit ecliptic pose;
        // otherwise orbit the focus.
        let camPos: SIMD3<Float>
        let zNear: Double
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
        if let pose = locked {
            camPos = (pose.position - focusKm).sceneUnits
            let lookPos = (pose.lookAt - focusKm).sceneUnits
            let upS = (Frames.eclToScene * pose.up)
            let up = SIMD3<Float>(Float(upS.x), Float(upS.y), Float(upS.z))
            cameraNode.simdPosition = camPos
            cameraNode.simdLook(at: lookPos, up: up, localFront: SIMD3<Float>(0, 0, -1))
            let z = Double(simd_length(lookPos - camPos))
            zNear = depthNear(lookDistance: z)
        } else {
            let yaw = state.yaw, pitch = state.pitch
            let dUnits = dist / Self.unitKm
            let dir = SIMD3<Double>(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
            camPos = SIMD3<Float>(Float(dir.x * dUnits), Float(dir.y * dUnits), Float(dir.z * dUnits))
            cameraNode.simdPosition = camPos
            cameraNode.simdLook(at: .zero, up: SIMD3<Float>(0, 1, 0), localFront: SIMD3<Float>(0, 0, -1))
            let focusBody = Catalog.body(state.focus)
            let surface = max(dUnits - focusBody.radiusKm / Self.unitKm, focusBody.radiusKm / Self.unitKm * 0.05)
            zNear = depthNear(lookDistance: surface)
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
        // Belt: real-scale asteroids, drawn only as bright as they really look from here
        // (invisible from far away, faint points close in). Orbits on or off.
        let showBelt = options.belt
        beltNode.isHidden = !showBelt
        if showBelt {
            beltNode.simdPosition = .zero
            let vpH = Double(renderer.currentViewport.height)
            updateBelt(jd: jd, sunKm: st[.sun], focusKm: focusKm, cameraKm: camEcl,
                       viewportHeightPx: vpH > 0 ? vpH : Double(state.viewSize.height) * 3)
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
