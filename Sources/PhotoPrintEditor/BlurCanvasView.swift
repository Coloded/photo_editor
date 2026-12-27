import AppKit
import SwiftUI

struct BlurCanvasView: NSViewRepresentable {
    @ObservedObject var model: EditorModel

    func makeNSView(context: Context) -> BlurImageView {
        let view = BlurImageView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: BlurImageView, context: Context) {
        nsView.model = model
        nsView.image = model.previewImage
        nsView.brushLevel = model.brushLevel
        nsView.activeTool = model.activeTool
        nsView.lineWidth = model.lineWidth
        nsView.drawingColor = model.drawingColor
        nsView.annotations = model.annotations
        nsView.needsDisplay = true
    }
}

final class BlurImageView: NSView {
    weak var model: EditorModel?
    var image: NSImage?
    var brushLevel = 4
    var activeTool: EditorTool = .blur
    var lineWidth = 4
    var drawingColor: NSColor = .systemRed
    var annotations: [PhotoAnnotation] = []
    private var cursorPoint: CGPoint?
    private var lastPaintPoint: CGPoint?
    private var draftStart: CGPoint?
    private var draftEnd: CGPoint?
    private var trackingAreaReference: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaReference { removeTrackingArea(trackingAreaReference) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaReference = area
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()

        guard let image else { return }
        let layout = previewLayout(for: image)
        let page = layout.page
        let placement = imagePlacement(for: image)
        NSColor.white.setFill()
        layout.paper.fill()
        if page != layout.paper {
            NSColor.systemGray.withAlphaComponent(0.55).setStroke()
            NSBezierPath(rect: page.insetBy(dx: -0.5, dy: -0.5)).stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: page).addClip()
        if let context = NSGraphicsContext.current?.cgContext,
           let preview = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            context.interpolationQuality = .high
            placement.draw(in: context) { rect in
                context.draw(preview, in: rect)
                for annotation in annotations {
                    AnnotationRenderer.draw(annotation, in: rect, context: context)
                }
                if let draftStart, let draftEnd, activeTool != .blur {
                    let draft = PhotoAnnotation(
                        tool: activeTool,
                        start: draftStart,
                        end: draftEnd,
                        color: AnnotationColor(drawingColor),
                        relativeLineWidth: CGFloat(lineWidth) / 500
                    )
                    AnnotationRenderer.draw(draft, in: rect, context: context)
                }
            }
        }

        if let cursorPoint, placement.clip.contains(cursorPoint) {
            if activeTool == .blur {
                let diameter = brushDiameter(in: placement.original)
                let indicator = NSBezierPath(ovalIn: CGRect(
                    x: cursorPoint.x - diameter / 2,
                    y: cursorPoint.y - diameter / 2,
                    width: diameter,
                    height: diameter
                ))
                NSColor.white.withAlphaComponent(0.85).setStroke()
                indicator.lineWidth = 2
                indicator.stroke()
                NSColor.systemBlue.withAlphaComponent(0.9).setStroke()
                indicator.lineWidth = 1
                indicator.stroke()
            } else {
                let crosshair = NSBezierPath()
                crosshair.move(to: CGPoint(x: cursorPoint.x - 7, y: cursorPoint.y))
                crosshair.line(to: CGPoint(x: cursorPoint.x + 7, y: cursorPoint.y))
                crosshair.move(to: CGPoint(x: cursorPoint.x, y: cursorPoint.y - 7))
                crosshair.line(to: CGPoint(x: cursorPoint.x, y: cursorPoint.y + 7))
                drawingColor.setStroke()
                crosshair.lineWidth = 1.5
                crosshair.stroke()
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        cursorPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        cursorPoint = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        lastPaintPoint = nil
        let point = convert(event.locationInWindow, from: nil)
        if activeTool == .blur {
            paint(at: point)
        } else if let normalized = normalizedPoint(for: point) {
            draftStart = normalized
            draftEnd = normalized
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if activeTool == .blur {
            paint(at: point)
        } else if let normalized = normalizedPoint(for: point) {
            draftEnd = normalized
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        lastPaintPoint = nil
        if activeTool != .blur, let draftStart, let draftEnd {
            model?.addAnnotation(tool: activeTool, start: draftStart, end: draftEnd)
        }
        draftStart = nil
        draftEnd = nil
        needsDisplay = true
    }

    private func paint(at point: CGPoint) {
        guard let image, let model else { return }
        let placement = imagePlacement(for: image)
        guard let normalized = normalizedPoint(for: point) else { return }

        if let lastPaintPoint {
            let distance = hypot(point.x - lastPaintPoint.x, point.y - lastPaintPoint.y)
            if distance < brushDiameter(in: placement.original) * 0.18 { return }
        }
        lastPaintPoint = point

        model.applyBlur(at: normalized)
    }

    private func normalizedPoint(for point: CGPoint) -> CGPoint? {
        guard let image, previewLayout(for: image).page.contains(point) else { return nil }
        return imagePlacement(for: image).normalizedPoint(point)
    }

    func previewLayout(for image: NSImage) -> (paper: CGRect, page: CGRect) {
        let valid = model?.validatedOutputSize != nil
        let size = valid ? (model?.outputPoints ?? image.size) : image.size
        let paper = valid && model?.zoomToOutput == false ? (model?.previewPaper ?? size) : size
        let scale = min(max(0, bounds.width - 32) / paper.width, max(0, bounds.height - 32) / paper.height)
        func centered(_ dimensions: CGSize) -> CGRect {
            let width = dimensions.width * scale, height = dimensions.height * scale
            return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        }
        let fit = min(1, paper.width / size.width, paper.height / size.height)
        let sheet = centered(paper)
        let position = model?.sheetPosition ?? .center
        return (sheet, position.place(centered(CGSize(width: size.width * fit, height: size.height * fit)).size, in: sheet))
    }

    private func imagePlacement(for image: NSImage) -> PhotoPlacement {
        let page = previewLayout(for: image).page
        let frame = model?.photoFrame(in: page) ?? page
        let source = model?.sourcePixelSize ?? image.size
        return (model?.photoEdits ?? PhotoEdits()).placement(source: source, frame: frame, mode: model?.resizeMode ?? .fill)
    }

    private func brushDiameter(in imageRect: CGRect) -> CGFloat {
        min(imageRect.width, imageRect.height) * (0.024 + CGFloat(brushLevel) * 0.018)
    }
}
