import CoreGraphics

struct PhotoEdits: Sendable, Equatable {
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    var crop = Self.full // Normalized coordinates, measured from the top left after rotation.
    var turns = 0

    func orientedSize(_ source: CGSize) -> CGSize {
        turns.isMultiple(of: 2) ? source : CGSize(width: source.height, height: source.width)
    }

    func croppedSize(_ source: CGSize) -> CGSize {
        let size = orientedSize(source)
        return CGSize(width: size.width * crop.width, height: size.height * crop.height)
    }

    mutating func rotate(clockwise: Bool) {
        crop = clockwise
            ? CGRect(x: 1 - crop.maxY, y: crop.minX, width: crop.height, height: crop.width)
            : CGRect(x: crop.minY, y: 1 - crop.maxX, width: crop.height, height: crop.width)
        turns = (turns + (clockwise ? 1 : 3)) % 4
    }

    func placement(source: CGSize, frame: CGRect, mode: ResizeMode) -> PhotoPlacement {
        let oriented = orientedSize(source)
        let cropped = PrintGeometry.imageRect(source: croppedSize(source), page: frame, mode: mode)
        let width = cropped.width / crop.width
        let height = cropped.height / crop.height
        let center = CGPoint(x: cropped.minX + (0.5 - crop.minX) * width,
                             y: cropped.minY + (crop.maxY - 0.5) * height)
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: -CGFloat(turns) * .pi / 2)
        let scale = width / oriented.width
        let original = CGRect(x: -source.width * scale / 2, y: -source.height * scale / 2,
                              width: source.width * scale, height: source.height * scale)
        return PhotoPlacement(clip: cropped.intersection(frame), original: original, transform: transform)
    }
}

struct PhotoPlacement {
    let clip: CGRect
    let original: CGRect
    let transform: CGAffineTransform

    func normalizedPoint(_ point: CGPoint) -> CGPoint? {
        guard clip.contains(point) else { return nil }
        let local = point.applying(transform.inverted())
        return CGPoint(x: (local.x - original.minX) / original.width,
                       y: (original.maxY - local.y) / original.height)
    }

    func draw(in context: CGContext, _ content: (CGRect) -> Void) {
        guard !clip.isEmpty else { return }
        context.saveGState()
        context.clip(to: clip)
        context.concatenate(transform)
        content(original)
        context.restoreGState()
    }
}
