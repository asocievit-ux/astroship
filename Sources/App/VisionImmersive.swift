#if os(visionOS)
import simd
import SwiftUI
import RealityKit
import UIKit
import AstroCore

/// Apple Vision Pro: a full immersive solar system. The room disappears; a Milky Way skybox and
/// the bright-star catalogue surround you, and the Sun and planets float at their real (compressed)
/// positions. You stand just outside Earth's orbit, looking toward the Sun. Time follows the app
/// clock; entering the space switches to 1× LIVE. Ambient music keeps playing in the window scene.
struct SolarImmersiveView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismissImmersiveSpace) private var dismissSpace
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var nodes: [BodyID: Entity] = [:]
    static let ids: [BodyID] = [.sun, .mercury, .venus, .earth, .moon, .mars, .jupiter, .saturn, .uranus, .neptune]
    /// Metres from the Sun at 1 AU after the square-root compression.
    static let distScale: Float = 2.2
    static let skyRadius: Float = 80

    var body: some View {
        RealityView { content, attachments in
            let sky = Entity()
            sky.name = "sky"
            sky.orientation = Mat3.identity.sceneQuaternion
            if let mesh = Self.skyMesh() {
                var mat = UnlitMaterial(color: .white)
                if let t = Self.texture("sky_milkyway.jpg") {
                    mat.color = .init(tint: UIColor(white: 0.95, alpha: 1), texture: .init(t))
                }
                let ball = ModelEntity(mesh: mesh, materials: [mat])
                ball.name = "milkyway"
                sky.addChild(ball)
            }
            if let stars = Self.starFieldEntity() { sky.addChild(stars) }
            content.add(sky)

            let root = Entity()
            root.name = "solar"
            // Sun a couple of metres ahead, a little below eye height; Earth will sit just
            // to the right of the line of sight after yaw (see orient).
            root.position = [0, 1.25, -2.55]
            content.add(root)

            var made: [BodyID: Entity] = [:]
            for id in Self.ids {
                let e = Self.sphere(for: id)
                root.addChild(e)
                made[id] = e
                if id != .sun && id != .moon { root.addChild(Self.orbitRing(id)) }
                if let tag = attachments.entity(for: id.key) {
                    tag.position = [0, Self.radius(id) + 0.045, 0]
                    tag.components.set(BillboardComponent())
                    e.addChild(tag)
                }
            }
            if let saturn = made[.saturn] { saturn.addChild(Self.saturnRing()) }
            if let sun = made[.sun] { sun.addChild(Self.sunGlow()) }

            let light = PointLight()
            light.light.color = UIColor(red: 1, green: 0.95, blue: 0.85, alpha: 1)
            light.light.intensity = 250_000
            light.light.attenuationRadius = 16
            light.name = "sunlight"
            made[.sun]?.addChild(light)

            // A little fill so the night sides stay readable without flattening the terminator.
            let fill = DirectionalLight()
            fill.light.color = UIColor(red: 0.55, green: 0.62, blue: 0.8, alpha: 1)
            fill.light.intensity = 200
            fill.look(at: [0, 0, 0], from: [4, 3, 6], relativeTo: root)
            root.addChild(fill)

            Self.place(made, jd: model.viewer.clock.jd)
            Self.orient(root, jd: model.viewer.clock.jd)
            nodes = made
        } update: { _, attachments in
            // Labels can arrive after the first make; parent any that are still loose.
            for id in Self.ids {
                guard let tag = attachments.entity(for: id.key), tag.parent == nil,
                      let host = nodes[id] else { continue }
                tag.position = [0, Self.radius(id) + 0.045, 0]
                tag.components.set(BillboardComponent())
                host.addChild(tag)
            }
        } attachments: {
            ForEach(Self.ids, id: \.id) { id in
                Attachment(id: id.key) {
                    Text(id.localizedName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .glassBackgroundEffect()
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .bottomOrnament) {
                Button {
                    Task {
                        model.restoreMainWindowAfterImmersion { openWindow(id: "main") }
                        await dismissSpace()
                        model.immersiveOpen = false
                    }
                } label: {
                    Label(L("vision.back"), systemImage: "chevron.backward")
                }
            }
        }
        .onAppear {
            model.goLive()
            // The window would otherwise stay floating in front of the solar system.
            model.closeMainWindowForImmersion()
            dismissWindow(id: "main")
        }
        .onDisappear {
            model.immersiveOpen = false
            model.restoreMainWindowAfterImmersion { openWindow(id: "main") }
        }
        .task {
            while !Task.isCancelled {
                Self.place(nodes, jd: model.viewer.clock.jd)
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    /// Compressed scene metres from the Sun (ecliptic → y-up).
    static func scenePos(_ km: V3) -> SIMD3<Float> {
        let s = Frames.eclToScene * km
        let au = length(s) / Frames.au
        guard au > 1e-9 else { return .zero }
        let r = Double(distScale) * sqrt(au)
        let d = s / length(s) * r
        return SIMD3<Float>(Float(d.x), Float(d.y), Float(d.z))
    }

    /// Yaw the orrery so Earth starts just to the right of the Sun, in front of the viewer.
    static func orient(_ root: Entity, jd: Double) {
        let e = scenePos(Ephemeris.state(jd: jd)[.earth])
        let yaw = atan2(e.x, e.z)
        let desired: Float = 0.38
        root.orientation = simd_quatf(angle: desired - yaw, axis: [0, 1, 0])
    }

    static func place(_ nodes: [BodyID: Entity], jd: Double) {
        guard !nodes.isEmpty else { return }
        let st = Ephemeris.state(jd: jd)
        for (id, e) in nodes where id != .moon && id != .sun { e.position = scenePos(st[id]) }
        if let m = nodes[.moon], let earth = nodes[.earth] {
            let rel = Frames.eclToScene * (st[.moon] - st[.earth])
            let dir = rel / max(length(rel), 1)
            m.position = earth.position + SIMD3<Float>(Float(dir.x), Float(dir.y), Float(dir.z)) * 0.11
        }
        let w = Float(jd.truncatingRemainder(dividingBy: 1)) * 2 * .pi
        for (id, e) in nodes where id != .sun {
            e.orientation = simd_quatf(angle: w * (id == .moon ? 0 : 1), axis: [0, 1, 0])
        }
    }

    static func radius(_ id: BodyID) -> Float {
        switch id {
        case .sun: return 0.14
        case .jupiter: return 0.09
        case .saturn: return 0.075
        case .uranus, .neptune: return 0.05
        case .earth, .venus: return 0.05
        case .mars: return 0.034
        case .mercury: return 0.024
        case .moon: return 0.016
        default: return 0.02
        }
    }

    static func texture(_ name: String) -> TextureResource? {
        let parts = name.split(separator: ".")
        let base = String(parts[0])
        let exts = parts.count == 2 ? [String(parts[1])] : ["jpg", "png"]
        for ext in exts {
            if let url = Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "Textures"),
               let t = try? TextureResource.load(contentsOf: url) { return t }
        }
        return nil
    }

    static func sphere(for id: BodyID) -> Entity {
        let body = Catalog.body(id)
        let mesh = MeshResource.generateSphere(radius: radius(id))
        let tex = body.texture.flatMap { texture($0) }
        let e: ModelEntity
        if id == .sun {
            var m = UnlitMaterial(color: UIColor(red: 1, green: 0.78, blue: 0.4, alpha: 1))
            if let t = tex { m.color = .init(tint: UIColor(red: 1, green: 0.93, blue: 0.8, alpha: 1), texture: .init(t)) }
            e = ModelEntity(mesh: mesh, materials: [m])
        } else {
            var m = PhysicallyBasedMaterial()
            if let t = tex { m.baseColor = .init(tint: .white, texture: .init(t)) }
            else { m.baseColor = .init(tint: UIColor(red: body.color.0, green: body.color.1, blue: body.color.2, alpha: 1)) }
            m.roughness = 0.9
            e = ModelEntity(mesh: mesh, materials: [m])
        }
        e.components.set(InputTargetComponent())
        e.generateCollisionShapes(recursive: false)
        e.name = id.key
        return e
    }

    static func orbitRing(_ id: BodyID) -> Entity {
        let parent = Entity()
        guard case .planet = Catalog.body(id).orbit else { return parent }
        let pts = OrbitPath.polyline(id, jd: AstroTime.j2000, count: 96)
        let bead = MeshResource.generateSphere(radius: 0.004)
        let mat = UnlitMaterial(color: UIColor(white: 0.7, alpha: 0.85))
        for q in pts {
            let b = ModelEntity(mesh: bead, materials: [mat])
            b.position = scenePos(q)
            parent.addChild(b)
        }
        return parent
    }

    static func saturnRing() -> Entity {
        let mesh = MeshResource.generatePlane(width: 0.36, depth: 0.36)
        var m = UnlitMaterial(color: .white)
        if let t = texture("saturn_ring_disc.png") { m.color = .init(tint: .white, texture: .init(t)) }
        if let a = texture("saturn_ring_alpha.png") {
            m.blending = .transparent(opacity: .init(scale: 0.95, texture: .init(a)))
        } else {
            m.blending = .transparent(opacity: .init(floatLiteral: 0.6))
        }
        let e = ModelEntity(mesh: mesh, materials: [m])
        e.orientation = simd_quatf(angle: 0.47, axis: [1, 0, 0])
        return e
    }

    static func sunGlow() -> Entity {
        let mesh = MeshResource.generatePlane(width: 0.7, depth: 0.7)
        var m = UnlitMaterial(color: .white)
        if let t = texture("sun_glow.png") {
            m.color = .init(tint: UIColor(red: 1, green: 0.9, blue: 0.6, alpha: 1), texture: .init(t))
        }
        m.blending = .transparent(opacity: .init(floatLiteral: 0.85))
        let e = ModelEntity(mesh: mesh, materials: [m])
        e.components.set(BillboardComponent())
        e.name = "sunglow"
        return e
    }

    /// Inward equirectangular sphere in ecliptic axes (z = north), same mapping as the iOS sky.
    static func skyMesh() -> MeshResource? {
        let segments = 64, rings = 32
        let r = skyRadius
        var pos: [SIMD3<Float>] = [], nor: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = []
        pos.reserveCapacity((segments + 1) * (rings + 1))
        for i in 0...rings {
            let lat = Float.pi / 2 - Float(i) / Float(rings) * .pi
            for j in 0...segments {
                let lon = -Float.pi + Float(j) / Float(segments) * 2 * .pi
                let p = SIMD3<Float>(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)) * r
                pos.append(p)
                nor.append(-simd_normalize(p))
                uv.append(SIMD2<Float>(Float(j) / Float(segments), Float(i) / Float(rings)))
            }
        }
        var idx: [UInt32] = []
        let w = UInt32(segments + 1)
        for i in 0..<UInt32(rings) {
            for j in 0..<UInt32(segments) {
                let a = i * w + j, b = a + 1, c = a + w, d = c + 1
                idx += [a, d, c, a, b, d]
            }
        }
        var d = MeshDescriptor(name: "sky")
        d.positions = MeshBuffers.Positions(pos)
        d.normals = MeshBuffers.Normals(nor)
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uv)
        d.primitives = .triangles(idx)
        return try? MeshResource.generate(from: [d])
    }

    static func appendStars(from raw: UnsafeRawBufferPointer, count: Int, stride: Int,
                            positions: inout [SIMD3<Float>], uvs: inout [SIMD2<Float>],
                            indices: inout [UInt32]) {
        for s in 0..<count {
            let o = s * stride
            let x: Float = raw.loadUnaligned(fromByteOffset: o, as: Float.self)
            let y: Float = raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self)
            let z: Float = raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self)
            let mag: Float = raw.loadUnaligned(fromByteOffset: o + 12, as: Float.self)
            let dir = simd_normalize(SIMD3<Float>(x, y, z))
            let expo = Float(-0.11) * (mag - 6)
            let size = Float(0.0011) * powf(10, expo) * skyRadius
            var up = SIMD3<Float>(0, 0, 1)
            if abs(simd_dot(up, dir)) > 0.95 { up = SIMD3<Float>(1, 0, 0) }
            let e1 = simd_normalize(simd_cross(up, dir)) * size
            let e2 = simd_normalize(simd_cross(dir, e1)) * size
            let c = dir * (skyRadius * 0.985)
            let base = UInt32(positions.count)
            positions.append(c - e1 - e2)
            positions.append(c + e1 - e2)
            positions.append(c + e1 + e2)
            positions.append(c - e1 + e2)
            uvs.append(SIMD2<Float>(0, 0))
            uvs.append(SIMD2<Float>(1, 0))
            uvs.append(SIMD2<Float>(1, 1))
            uvs.append(SIMD2<Float>(0, 1))
            indices.append(base)
            indices.append(base &+ 1)
            indices.append(base &+ 2)
            indices.append(base)
            indices.append(base &+ 2)
            indices.append(base &+ 3)
        }
    }

    static func starFieldEntity() -> Entity? {
        guard let url = Bundle.main.url(forResource: "stars", withExtension: "bin", subdirectory: "Data"),
              let data = try? Data(contentsOf: url) else { return nil }
        let stride = 20
        let n = data.count / stride
        var pos: [SIMD3<Float>] = []
        var uv: [SIMD2<Float>] = []
        var idx: [UInt32] = []
        pos.reserveCapacity(n * 4)
        uv.reserveCapacity(n * 4)
        idx.reserveCapacity(n * 6)
        data.withUnsafeBytes { raw in
            appendStars(from: raw, count: n, stride: stride, positions: &pos, uvs: &uv, indices: &idx)
        }
        var d = MeshDescriptor(name: "stars")
        d.positions = MeshBuffers.Positions(pos)
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uv)
        d.primitives = .triangles(idx)
        guard let mesh = try? MeshResource.generate(from: [d]) else { return nil }
        var mat = UnlitMaterial(color: .white)
        if let t = texture("star_sprite.png") {
            mat.color = .init(tint: .white, texture: .init(t))
        }
        mat.blending = .transparent(opacity: .init(floatLiteral: 1))
        let e = ModelEntity(mesh: mesh, materials: [mat])
        e.name = "stars"
        return e
    }
}

/// Screenshot runs ("-shot immersive") open the space right away.
struct ImmersiveShotOpener: ViewModifier {
    @Environment(\.openImmersiveSpace) private var openSpace
    @Environment(\.dismissWindow) private var dismissWindow
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content.task {
            guard model.immersiveShot, !model.immersiveOpen else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if case .opened = await openSpace(id: "orrery") {
                model.immersiveOpen = true
                model.closeMainWindowForImmersion()
                dismissWindow(id: "main")
            }
        }
    }
}

/// Window button: enter the full immersive space (or leave it, if the window is still visible).
struct ImmersiveToggle: View {
    @Environment(\.openImmersiveSpace) private var openSpace
    @Environment(\.dismissImmersiveSpace) private var dismissSpace
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var model: AppModel
    var body: some View {
        Button {
            Task {
                if model.immersiveOpen {
                    model.restoreMainWindowAfterImmersion { openWindow(id: "main") }
                    await dismissSpace()
                    model.immersiveOpen = false
                } else if case .opened = await openSpace(id: "orrery") {
                    model.immersiveOpen = true
                    model.closeMainWindowForImmersion()
                    dismissWindow(id: "main")
                }
            }
        } label: {
            Text(model.immersiveOpen ? L("vision.back") : L("vision.enter"))
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 8)
                .frame(height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.immersiveOpen ? L("vision.back") : L("vision.enter"))
    }
}
#endif
