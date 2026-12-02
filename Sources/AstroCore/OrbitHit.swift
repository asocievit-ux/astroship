import Foundation
import simd

/// Screen-space picking of a drawn orbit polyline (points in the same 2-D space as the tap,
/// typically UIKit points). Used when solar-orbit lines are visible.
public enum OrbitHit {
    /// Generous finger slop, in the same units as the polyline (points).
    public static let slop: Double = 28

    public static func pointToSegment(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let ab = b - a
        let l2 = length_squared(ab)
        if l2 < 1e-12 { return length(p - a) }
        let t = min(1, max(0, dot(p - a, ab) / l2))
        return length(p - (a + ab * t))
    }

    /// Shortest distance from `tap` to the polyline. When `closed`, the last vertex joins the first.
    public static func distance(tap: SIMD2<Double>, polyline: [SIMD2<Double>], closed: Bool = false) -> Double {
        guard polyline.count >= 2 else { return .infinity }
        var best = Double.infinity
        let n = polyline.count
        let last = closed ? n : n - 1
        for i in 0..<last {
            best = min(best, pointToSegment(tap, polyline[i], polyline[(i + 1) % n]))
        }
        return best
    }

    /// Nearest orbit whose polyline comes within `slop` of the tap. `nil` when none is close enough.
    public static func nearest(tap: SIMD2<Double>,
                               polylines: [BodyID: [SIMD2<Double>]],
                               slop: Double = slop,
                               closed: Bool = false) -> BodyID? {
        var pieces: [BodyID: [[SIMD2<Double>]]] = [:]
        pieces.reserveCapacity(polylines.count)
        for (id, pts) in polylines { pieces[id] = [pts] }
        return nearest(tap: tap, pieces: pieces, slop: slop, closed: closed)
    }

    /// Same as `nearest(polylines:)`, but each body may have several disjoint pieces
    /// (for example after vertices behind the camera are dropped).
    public static func nearest(tap: SIMD2<Double>,
                               pieces: [BodyID: [[SIMD2<Double>]]],
                               slop: Double = slop,
                               closed: Bool = false) -> BodyID? {
        var bestId: BodyID?
        var bestD = slop
        for (id, segs) in pieces {
            for pts in segs {
                let d = distance(tap: tap, polyline: pts, closed: closed)
                if d <= bestD {
                    bestD = d
                    bestId = id
                }
            }
        }
        return bestId
    }

    /// Project a camera-space polyline (x right, y up, looking down −z) to screen points,
    /// clipping every segment at the near plane z = −near instead of dropping vertices.
    /// A line that runs past the camera (a close-up of the focused body's own orbit) keeps
    /// its visible part, so it can still be tapped. Returns the visible pieces.
    public static func project(cameraSpace pts: [SIMD3<Double>], closed: Bool, near: Double,
                               focal: Double, center: SIMD2<Double>) -> [[SIMD2<Double>]] {
        let n = pts.count
        guard n >= 2 else { return [] }
        func screen(_ p: SIMD3<Double>) -> SIMD2<Double> {
            SIMD2(center.x + p.x * focal / -p.z, center.y - p.y * focal / -p.z)
        }
        var pieces: [[SIMD2<Double>]] = []
        var cur: [SIMD2<Double>] = []
        let segs = closed ? n : n - 1
        for i in 0..<segs {
            var a = pts[i], b = pts[(i + 1) % n]
            let aIn = a.z < -near, bIn = b.z < -near
            if !aIn && !bIn {
                if cur.count >= 2 { pieces.append(cur) }
                cur = []
                continue
            }
            if !aIn {
                let t = (-near - a.z) / (b.z - a.z)
                a = a + (b - a) * t
            }
            var cut = false
            if !bIn {
                let t = (-near - a.z) / (b.z - a.z)
                b = a + (b - a) * t
                cut = true
            }
            let sa = screen(a), sb = screen(b)
            if cur.isEmpty || !aIn { if cur.count >= 2 { pieces.append(cur) }; cur = [sa] }
            cur.append(sb)
            if cut {
                pieces.append(cur)
                cur = []
            }
        }
        if cur.count >= 2 { pieces.append(cur) }
        return pieces
    }
}
