import Foundation

/// MSG-108 (server docs/requirements/messages.md, owner 2026-12-15): the pictures of one message
/// are ONE row, each in its own shape (width / height kept: no square crop, no grid, no "+N"),
/// all the same height, the row scrolling sideways when they don't fit. The imeta `dim` sizes each
/// picture before it loads. Pure, so web / Android / iOS can share the numbers.
public enum PictureRow {
    /// The height of every picture in a row of two or more (boards: 150 in a conversation, the
    /// default; 140 in a channel).
    public static let height: Double = 150
    /// The gap between two pictures.
    public static let gap: Double = 6
    /// A picture with no (or a broken) `dim`: drawn 4:3 until it is known.
    public static let unknownRatio: Double = 4.0 / 3.0
    /// Bounds on width / height, so a panorama or a long screenshot stays a usable tile
    /// (only pictures outside them are trimmed, at the edges).
    public static let minRatio: Double = 0.4
    public static let maxRatio: Double = 3.0

    /// Width / height from a picture's size; nil sizes give `unknownRatio`; the result is bounded.
    public static func ratio(w: Int?, h: Int?) -> Double {
        guard let w, let h, w > 0, h > 0 else { return unknownRatio }
        return min(maxRatio, max(minRatio, Double(w) / Double(h)))
    }

    /// The width of each picture at `height`.
    public static func widths(_ sizes: [(w: Int?, h: Int?)], height: Double = height) -> [Double] {
        sizes.map { (ratio(w: $0.w, h: $0.h) * height).rounded() }
    }

    /// The row's whole width (pictures and gaps): wider than the screen means it scrolls.
    public static func total(_ widths: [Double], gap: Double = gap) -> Double {
        widths.reduce(0, +) + gap * Double(max(0, widths.count - 1))
    }

    /// A `dim` string ("1280x720") as sizes.
    public static func dim(_ s: String?) -> (w: Int?, h: Int?) {
        guard let p = s?.split(separator: "x"), p.count == 2, let w = Int(p[0]), let h = Int(p[1]), w > 0, h > 0 else { return (nil, nil) }
        return (w, h)
    }
}
