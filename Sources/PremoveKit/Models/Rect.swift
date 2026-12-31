/// A rectangle, hand-written rather than `CGRect`, for two reasons: golden
/// JSON fixtures stay stable regardless of how CoreGraphics chooses to encode
/// `CGRect`, and `PremoveKit` stays free of CoreGraphics so the planner can be
/// tested without a window server.
public struct Rect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// Area of the overlap with `other`, zero when they do not intersect.
    public func intersectionArea(_ other: Rect) -> Double {
        let w = Swift.max(0, Swift.min(maxX, other.maxX) - Swift.max(x, other.x))
        let h = Swift.max(0, Swift.min(maxY, other.maxY) - Swift.max(y, other.y))
        return w * h
    }
}
