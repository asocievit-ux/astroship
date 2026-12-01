import Foundation
import SceneKit
import simd
import UIKit
import AstroCore

/// Cute classic saucers that slowly float and bob around the planet currently in view.
/// Settings > UFO mode, default off. Appear and depart with a fade — never a sudden pop.
final class UFOField {
    let root = SCNNode()

    private var crafts: [Craft] = []
    private var built = false
    private var lastTime: CFTimeInterval = 0
    private var fade: Double = 0
    private var host: BodyID?
    private var retiring: BodyID?
    private var retireFade: Double = 0

    private struct Craft {
        var node: SCNNode
        var phase: Double
        var radiusMul: Double
        var inc: Double      // orbital inclination (rad)
        var nodeAngle: Double
        var period: Double   // seconds for one slow lap
        var bobAmp: Double   // in units of host radius
        var bobFreq: Double
        var bank: Float
        var lightPhase: Double
    }

    func update(enabled: Bool, now: CFTimeInterval, focusKm: V3, cameraKm: V3,
                st: EphemerisState, focus: BodyID) {
        let dt = lastTime > 0 ? min(max(now - lastTime, 0), 0.08) : 1.0 / 60
        lastTime = now
        if !enabled {
            fade = max(0, fade - dt / 1.2)
            root.opacity = CGFloat(fade)
            root.isHidden = fade <= 0.01
            if fade <= 0.01 { host = nil }
            return
        }
        if !built {
            build()
            built = true
        }
        root.isHidden = false

        // When the viewed body changes, fade the current flight out then in at the new host
        // so saucers never jump across the solar system.
        if host == nil {
            host = focus
            fade = 0
        } else if host != focus, retiring == nil {
            retiring = host
            retireFade = fade
            host = focus
            fade = 0
            // Reseed phases so the new visit feels fresh, without a snap mid-frame.
            for i in crafts.indices {
                crafts[i].phase += 0.7 + Double(i) * 0.37
            }
        }

        if retiring != nil {
            retireFade = max(0, retireFade - dt / 1.0)
            if retireFade <= 0.01 { retiring = nil }
        }
        fade = min(1, fade + dt / 1.4)
        root.opacity = CGFloat(fade)

        guard let host else { return }
        let body = Catalog.body(host)
        let hostPos = st[host]
        let R = max(body.radiusKm, 1)
        let camDist = max(length(cameraKm - hostPos), R * 1.05)
        // Cute and visible next to the viewed globe, never bigger than a fifth of it.
        let sizeKm = min(max(R * 0.07, camDist * 0.012), R * 0.18)
        let scale = Float(sizeKm / SolarRenderer.unitKm)

        // A stable "up" for the local orbital plane: ecliptic north, unless near the poles of a
        // body we take its north to keep saucers skimming the equator-ish midlatitudes.
        let north = V3(0, 0, 1)

        for i in crafts.indices {
            var c = crafts[i]
            let ang = now * 2 * .pi / c.period + c.phase
            let ca = cos(ang), sa = sin(ang)
            let ci = cos(c.inc), si = sin(c.inc)
            let cn = cos(c.nodeAngle), sn = sin(c.nodeAngle)
            // Inclined circle in the parent frame, then a gentle vertical bob.
            let x = c.radiusMul * R * (cn * ca - sn * sa * ci)
            let y = c.radiusMul * R * (sn * ca + cn * sa * ci)
            let z = c.radiusMul * R * (sa * si)
            let bob = sin(now * c.bobFreq * 2 * .pi + c.phase) * c.bobAmp * R
            let pos = hostPos + V3(x, y, z) + north * bob
            let rel = (pos - focusKm).sceneUnits
            c.node.simdPosition = rel
            c.node.simdScale = SIMD3<Float>(repeating: scale)

            // Face along the tangent and bank slightly into the turn.
            let tx = c.radiusMul * R * (-cn * sa - sn * ca * ci)
            let ty = c.radiusMul * R * (-sn * sa + cn * ca * ci)
            let tz = c.radiusMul * R * (ca * si)
            var fwd = V3(tx, ty, tz)
            if length(fwd) < 1e-8 { fwd = V3(1, 0, 0) }
            fwd = normalize(fwd)
            let outward = normalize(V3(x, y, z))
            var up = outward + north * 0.15
            if length(up) < 1e-8 { up = north }
            up = normalize(up)
            let f = sceneDir(fwd)
            var u = sceneDir(up)
            // Small continuous bank, no pops.
            let bank = Float(sin(ang + c.phase) * 0.22)
            c.bank = bank
            let right = simd_normalize(simd_cross(f, u))
            u = simd_normalize(u * cos(bank) + right * sin(bank))
            c.node.simdLook(at: c.node.simdPosition + f, up: u, localFront: SIMD3<Float>(0, 0, -1))

            // Rim lights pulse and chase slowly around the disc.
            let pulse = 0.55 + 0.45 * sin(now * 2.2 + c.lightPhase)
            for child in c.node.childNodes where child.name?.hasPrefix("rim-") == true {
                let idx = Int(child.name!.dropFirst(4)) ?? 0
                let chase = 0.45 + 0.55 * (0.5 + 0.5 * sin(now * 1.4 + c.lightPhase + Double(idx) * 0.62))
                child.geometry?.firstMaterial?.emission.intensity = CGFloat(pulse * chase)
            }
            crafts[i] = c
        }
        _ = dt
    }

    private func build() {
        // Five saucers on staggered, slow observing orbits.
        let specs: [(period: Double, radiusMul: Double, inc: Double, node: Double, bobAmp: Double, bobFreq: Double, phase: Double)] = [
            (52, 1.55, 0.18, 0.4, 0.08, 0.11, 0.2),
            (68, 1.85, -0.22, 1.7, 0.10, 0.09, 1.4),
            (84, 2.15, 0.28, 2.9, 0.07, 0.08, 2.6),
            (61, 1.70, -0.14, 4.1, 0.09, 0.10, 3.8),
            (95, 2.35, 0.12, 5.3, 0.06, 0.07, 5.1)
        ]
        for (i, s) in specs.enumerated() {
            let node = UFOVisuals.saucer()
            node.name = "saucer-\(i)"
            root.addChildNode(node)
            crafts.append(Craft(node: node, phase: s.phase, radiusMul: s.radiusMul,
                                inc: s.inc, nodeAngle: s.node, period: s.period,
                                bobAmp: s.bobAmp, bobFreq: s.bobFreq, bank: 0,
                                lightPhase: Double(i) * 0.9))
        }
    }

    private func sceneDir(_ v: V3) -> SIMD3<Float> {
        let s = v.sceneUnits
        let L = simd_length(s)
        return L > 1e-8 ? s / L : SIMD3<Float>(0, 1, 0)
    }
}
