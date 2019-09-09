public struct Rect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func contains(_ point: Point) -> Bool {
        point.x >= x && point.y >= y && point.x < x + width && point.y < y + height
    }

    public func map(_ normalized: Point) -> Point? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width >= 2, height >= 2,
              (0...1).contains(normalized.x), (0...1).contains(normalized.y) else { return nil }
        let point = Point(x: x + normalized.x * width, y: y + normalized.y * height)
        return contains(point) ? point : nil
    }
}

public struct Display: Codable, Equatable, Sendable {
    public let bounds: Rect
    public let scale: Double

    public init(bounds: Rect, scale: Double) {
        self.bounds = bounds
        self.scale = scale
    }

    public func pixelOffset(for point: Point) -> Point? {
        guard bounds.contains(point), scale.isFinite, scale > 0 else { return nil }
        return Point(x: (point.x - bounds.x) * scale, y: (point.y - bounds.y) * scale)
    }
}
