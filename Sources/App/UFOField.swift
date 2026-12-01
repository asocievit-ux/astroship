import Foundation
import SceneKit
import simd
import UIKit
import AstroCore

/// Occasional visitors shown only when Settings > UFO mode is on. Default is off.
/// Light-weight SceneKit nodes (a handful of saucers, orbs, and at most two dark
/// near-Sun “siphon” objects) updated each frame from the same floating origin
/// as the rest of the scene.
final class UFOField {
    let root = SCNNode()

    /// Deterministic, visible layout for the `ufo` screenshot.
    var demo = false
    private var didSeedDemo = false

    private var crafts: [Craft] = []
    private var siphons: [Siphon] = []
    private var lastTime: CFTimeInterval = 0
    private var built = false
    private var nextSiphon: CFTimeInterval = 0

    private struct Craft {
        var node: SCNNode
        var kind: Kind
        var phase: Phase
        var pos = V3()          // ecliptic km
        var vel = V3()
        var until: CFTimeInterval = 0
        var blinkOn = true
        var blinkEvery: CFTimeInterval = 0.15
        var zigAmp = 0.0
        var zigAxis = V3(0, 0, 1)
        var members: [SCNNode] = []   // formation orbs (offsets in km, stored in node.simdPosition local)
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

    func update(enabled: Bool, now: CFTimeInterval, focusKm: V3, cameraKm: V3, sunKm: V3,
                focusRadius: Double, demo: Bool) {
        if !enabled {
            if built { root.isHidden = true }
            lastTime = now
            return
        }
        if !built { build(); built = true }
        root.isHidden = false
        self.demo = demo
        let dt = min(max(now - lastTime, 0), 0.08)
        lastTime = now
        let sunR = Catalog.body(.sun).radiusKm
        if demo, !didSeedDemo {
            seedDemo(now: now, cameraKm: cameraKm, focusKm: focusKm, sunKm: sunKm, sunR: sunR)
            didSeedDemo = true
        }
        for i in crafts.indices {
            stepCraft(i, dt: dt, now: now, focusKm: focusKm, cameraKm: cameraKm,
                      sunKm: sunKm, focusRadius: focusRadius)
        }
        stepSiphons(dt: dt, now: now, focusKm: focusKm, cameraKm: cameraKm, sunKm: sunKm, sunR: sunR)
    }

    // MARK: Build (once)

    private func build() {
        for i in 0..<5 {
            var c = Craft(node: makeSaucer(), kind: .saucer, phase: .away)
            c.node.isHidden = true
            c.until = 2 + Double(i) * 3
            root.addChildNode(c.node)
            crafts.append(c)
        }
        var formation = Craft(node: SCNNode(), kind: .orbs, phase: .away)
        formation.node.isHidden = true
        formation.until = 8
        for _ in 0..<4 {
            let o = makeOrb()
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
    }

    private func makeSaucer() -> SCNNode {
        let n = SCNNode()
        let disc = SCNSphere(radius: 1)
        disc.segmentCount = 16
        let discN = SCNNode(geometry: disc)
        discN.simdScale = SIMD3<Float>(1.0, 0.16, 1.0)
        discN.geometry?.firstMaterial = metal(UIColor(white: 0.62, alpha: 1), emit: UIColor(red: 0.45, green: 0.7, blue: 0.85, alpha: 1), emitInt: 0.18)
        n.addChildNode(discN)
        let dome = SCNSphere(radius: 0.38)
        dome.segmentCount = 12
        let domeN = SCNNode(geometry: dome)
        domeN.simdPosition = SIMD3<Float>(0, 0.18, 0)
        domeN.geometry?.firstMaterial = metal(UIColor(red: 0.25, green: 0.3, blue: 0.35, alpha: 0.92), emit: UIColor(white: 0.8, alpha: 1), emitInt: 0.08)
        n.addChildNode(domeN)
        let glow = SCNSphere(radius: 1.15)
        glow.segmentCount = 10
        let glowN = SCNNode(geometry: glow)
        glowN.simdScale = SIMD3<Float>(1.0, 0.22, 1.0)
        let gm = SCNMaterial()
        gm.lightingModel = .constant
        gm.diffuse.contents = UIColor.clear
        gm.emission.contents = UIColor(red: 0.5, green: 0.8, blue: 1.0, alpha: 1)
        gm.transparency = 0.82
        gm.blendMode = .add
        gm.writesToDepthBuffer = false
        glow.firstMaterial = gm
        glowN.renderingOrder = 20
        n.addChildNode(glowN)
        n.renderingOrder = 18
        return n
    }

    private func makeOrb() -> SCNNode {
        let s = SCNSphere(radius: 1)
        s.segmentCount = 10
        let n = SCNNode(geometry: s)
        n.geometry?.firstMaterial = metal(UIColor(red: 1, green: 0.92, blue: 0.7, alpha: 1), emit: UIColor(red: 1, green: 0.95, blue: 0.75, alpha: 1), emitInt: 0.85)
        let g = SCNSphere(radius: 1.45)
        g.segmentCount = 8
        let gn = SCNNode(geometry: g)
        let gm = SCNMaterial()
        gm.lightingModel = .constant
        gm.emission.contents = UIColor(red: 1, green: 0.85, blue: 0.45, alpha: 1)
        gm.transparency = 0.78
        gm.blendMode = .add
        gm.writesToDepthBuffer = false
        g.firstMaterial = gm
        gn.renderingOrder = 21
        n.addChildNode(gn)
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

    private func makeBeam() -> SCNNode {
        // Unit cylinder along +Y, later scaled and oriented from the Sun surface to the object.
        let c = SCNCylinder(radius: 1, height: 1)
        c.radialSegmentCount = 6
        c.heightSegmentCount = 1
        let n = SCNNode(geometry: c)
        n.pivot = SCNMatrix4MakeTranslation(0, -0.5, 0)  // base at origin
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.emission.contents = UIColor(red: 1.0, green: 0.72, blue: 0.35, alpha: 1)
        m.diffuse.contents = UIColor.clear
        m.transparency = 0.78
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        c.firstMaterial = m
        n.renderingOrder = 19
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

    // MARK: Motion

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
            if now >= c.until - 0.01 { /* phase change handles it */ }
            let period = max(c.blinkEvery, 0.06)
            c.blinkOn = Int(now / period) % 2 == 0
        }
        if occludes(c.pos, cameraKm: cameraKm, focusKm: focusKm, focusRadius: focusRadius) {
            vanish(&c, now: now, soon: false)
        }
        // Left the neighbourhood of the camera: disappear and wait.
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
        let speed = camDist * (0.55 + 0.7 * rnd())   // crosses much of the view in ~1 s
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
            if roll < 0.22 { // hover
                c.phase = .hover; c.vel = .zero; c.until = now + 0.35 + rnd() * 1.4
            } else if roll < 0.48 { // instant right angle
                rightAngle(&c, camDist: camDist)
                c.phase = .cruise; c.until = now + 0.4 + rnd() * 1.2
            } else if roll < 0.68 { // dash / vanish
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
        // A short line / V of glowing orbs.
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

    // MARK: Siphons (near the Sun)

    private func stepSiphons(dt: CFTimeInterval, now: CFTimeInterval, focusKm: V3,
                             cameraKm: V3, sunKm: V3, sunR: Double) {
        let anyActive = siphons.contains(where: { $0.active })
        if !anyActive, now >= nextSiphon || demo {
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
            if now >= s.until {
                s.active = false
                s.body.isHidden = true
                s.beam.isHidden = true
                nextSiphon = now + (demo ? 3 : 8 + rnd() * 18)
                siphons[i] = s
                continue
            }
            // Slow drift around the Sun, staying in the camera-facing hemisphere.
            var r = s.pos - sunKm
            if length(r) < sunR * 1.4 { r = normalize(r) * sunR * 2.4 }
            let axis = cross(r, cameraKm - sunKm)
            let drift = (demo ? 0.04 : 0.07) * dt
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
            if tLeft < fadeOut { alpha = min(alpha, max(0, tLeft / fadeOut)) }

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
        s.fade = now          // birth
        s.until = now + (demo ? 8 : 4.5 + rnd() * 6)
        siphons[i] = s
        nextSiphon = s.until + (demo ? 3 : 8 + rnd() * 18)
    }

    private func seedDemo(now: CFTimeInterval, cameraKm: V3, focusKm: V3, sunKm: V3, sunR: Double) {
        // Ensure at least one saucer, the orb formation, and one siphon are on screen.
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

    /// A point in the camera's view, off the look-at axis so it won't cover the focused body.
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
