import Foundation
import simd

/// A camera in heliocentric ecliptic J2000, kilometres. `up` is also in ecliptic coordinates
/// (default: ecliptic north). The renderer maps this into the scene.
public struct CameraPose: Equatable, Sendable {
    public var position: V3
    public var lookAt: V3
    public var up: V3

    public init(position: V3, lookAt: V3, up: V3 = V3(0, 0, 1)) {
        self.position = position
        self.lookAt = lookAt
        let f = lookAt - position
        let fl = length(f)
        var u = up
        if fl > 1e-9 {
            let fn = f / fl
            u = u - fn * dot(u, fn)
        }
        self.up = length(u) > 1e-9 ? normalize(u) : V3(0, 0, 1)
    }

    public var forward: V3 { normalize(lookAt - position) }
}
