import Foundation

/// Camera near plane, in scene units (1 unit = 1000 km).
public enum DepthRange {
    /// Near plane: never larger than 4% of the look distance (depth precision), but not so
    /// large that a long hop clips the inner solar system; floor of 50 km on close-ups.
    /// It must also stay well inside the nearest body's surface (`nearestSurface`, a
    /// conservative distance that includes Saturn's rings): during a flight the look distance is
    /// the far destination, and a near plane based on that alone cuts the planet just left open
    /// (it turns see-through) or removes it.
    public static func near(lookDistance z: Double, nearestSurface: Double) -> Double {
        let byLook = max(1e-5, min(z * 0.04, max(z * 0.0003, 0.05)))
        let bySurface = max(nearestSurface * 0.5, 0.05)
        return max(1e-5, min(byLook, bySurface))
    }
}
