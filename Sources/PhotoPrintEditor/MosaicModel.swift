import AppKit
import Combine
import CoreImage
import ImageIO
import Metal
import UniformTypeIdentifiers

struct PaperPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let widthMM: CGFloat
    let heightMM: CGFloat

    func displayName(_ language: AppLanguage) -> String {
        guard language == .en else { return name }
        return name.replacingOccurrences(of: "мм", with: "mm")
    }

    static let all: [PaperPreset] = [
        .init(id: "a6", name: "A6 — 105 × 148 мм", widthMM: 105, heightMM: 148),
        .init(id: "a5", name: "A5 — 148 × 210 мм", widthMM: 148, heightMM: 210),
        .init(id: "a4", name: "A4 — 210 × 297 мм", widthMM: 210, heightMM: 297),
        .init(id: "a3", name: "A3 — 297 × 420 мм", widthMM: 297, heightMM: 420),
        .init(id: "a2", name: "A2 — 420 × 594 мм", widthMM: 420, heightMM: 594),
        .init(id: "a1", name: "A1 — 594 × 841 мм", widthMM: 594, heightMM: 841),
        .init(id: "a0", name: "A0 — 841 × 1189 мм", widthMM: 841, heightMM: 1189)
    ]
}

enum MosaicLayoutMode: String, CaseIterable, Identifiable {
    case grid = "Ровная сетка"
    case free = "Свободно"

    var id: String { rawValue }

    func displayName(_ language: AppLanguage) -> String {
        switch self {
        case .grid: language == .ru ? "Ровная сетка" : "Even grid"
        case .free: language == .ru ? "Свободно" : "Free"
        }
    }
}

enum MosaicExportFormat: String, CaseIterable, Identifiable {
    case pdf = "PDF"
    case jpeg = "JPG"
    case png = "PNG"

    var id: String { rawValue }

    var fileExtension: String { rawValue.lowercased() }

    var contentType: UTType {
        switch self {
        case .pdf: .pdf
        case .jpeg: .jpeg
        case .png: .png
        }
    }
}

struct MosaicItem: Identifiable {
    let id = UUID()
    let sourceURL: URL
    let image: NSImage
    let cgImage: CGImage
    var frameMM: CGRect
}

@MainActor
final class MosaicModel: ObservableObject {
    @Published var items: [MosaicItem] = []
    @Published var selectedItemID: UUID?
    @Published var paperPresetID = "a4"
    @Published var isLandscape = false
    @Published var layoutMode: MosaicLayoutMode = .grid
    @Published var snapEnabled = true
    @Published var dpi = 300
    @Published var marginMM: CGFloat = 10
    @Published var gapMM: CGFloat = 4
    @Published var exportFormat: MosaicExportFormat = .pdf
    @Published var jpegQuality = 0.92
    @Published var statusMessage = localized(
        "Перетащите несколько фотографий на лист",
        "Drop multiple photos onto the sheet"
    )
    @Published var isDropTargeted = false

    var selectedPaper: PaperPreset {
        PaperPreset.all.first(where: { $0.id == paperPresetID }) ?? PaperPreset.all[2]
    }

    var paperSizeMM: CGSize {
        let paper = selectedPaper
        return isLandscape
            ? CGSize(width: paper.heightMM, height: paper.widthMM)
            : CGSize(width: paper.widthMM, height: paper.heightMM)
    }

    @Published private(set) var isExporting = false
    @Published private(set) var pendingImports = 0
    private var importGeneration = UUID()
    private var importTask: Task<Void, Never>?

    var validRasterSize: CGSize? {
        PrintDimensions.pixels(widthInches: paperSizeMM.width / 25.4, heightInches: paperSizeMM.height / 25.4,
                               dpi: dpi, maximumSide: 40_000, maximumPixels: 220_000_000)
    }
    var outputPixelSize: CGSize { validRasterSize ?? .zero }
    var canSave: Bool { !items.isEmpty && pendingImports == 0 && !isExporting && (exportFormat == .pdf || validRasterSize != nil) }
    var outputDescription: String {
        if exportFormat == .pdf {
            return "PDF · \(Int(paperSizeMM.width)) × \(Int(paperSizeMM.height)) " + localized("мм · оригиналы", "mm · original images")
        }
        guard let size = validRasterSize else { return localized("Уменьшите DPI для этого листа", "Reduce DPI for this sheet") }
        return "\(Int(size.width)) × \(Int(size.height)) px · \(dpi) DPI"
    }

    var selectedItemName: String? {
        guard let selectedItemID,
              let item = items.first(where: { $0.id == selectedItemID }) else { return nil }
        return item.sourceURL.lastPathComponent
    }

    var estimatedFileSizeText: String {
        let pixels = exportFormat == .pdf
            ? items.reduce(0.0) { $0 + Double($1.cgImage.width) * Double($1.cgImage.height) }
            : Double(outputPixelSize.width * outputPixelSize.height)
        let bytesPerPixel: Double
        switch exportFormat {
        case .pdf: bytesPerPixel = 0.7
        case .jpeg: bytesPerPixel = 0.10 + jpegQuality * 0.82
        case .png: bytesPerPixel = 2.1
        }
        return ByteCountFormatter.string(
            fromByteCount: Int64(max(1_024, pixels * bytesPerPixel)),
            countStyle: .file
        )
    }

    func refreshLanguage() {
        statusMessage = items.isEmpty
            ? localized("Перетащите несколько фотографий на лист", "Drop multiple photos onto the sheet")
            : localized("Фотографий на листе", "Photos on sheet") + ": \(items.count)"
    }

    func loadImages(from urls: [URL]) {
        enqueueImport(urls.map { .file($0) })
    }

    func loadImages(from providers: [NSItemProvider]) {
        enqueueImport(providers.map { .provider(ItemProviderBox($0)) })
    }

    private func enqueueImport(_ inputs: [MosaicImportInput]) {
        guard !isExporting, !inputs.isEmpty else { return }
        let generation = importGeneration
        let previous = importTask
        pendingImports += 1
        statusMessage = localized("Загрузка фотографий…", "Loading photos…")
        importTask = Task {
            await previous?.value
            guard generation == importGeneration, !Task.isCancelled else { return }
            var added = 0, failed = 0
            for input in inputs {
                guard generation == importGeneration, !Task.isCancelled else { return }
                if items.count >= ImageLimits.mosaicItems { failed += 1; continue }
                do {
                    let loaded: ImportedImage
                    switch input {
                    case .file(let url): loaded = try await ImageDecoder.shared.file(url, previewSize: 512)
                    case .provider(let box):
                        let payload = try await DropImageLoader.loadAsync(from: box)
                        guard generation == importGeneration, !Task.isCancelled else { return }
                        loaded = try await ImageDecoder.shared.decode(payload.data, url: URL(fileURLWithPath: payload.suggestedName), previewSize: 512)
                    }
                    guard generation == importGeneration, !Task.isCancelled else { return }
                    try appendImage(loaded)
                    added += 1
                } catch {
                    failed += 1
                    AppLog.failure("import mosaic", error)
                }
            }
            guard generation == importGeneration else { return }
            pendingImports -= 1
            statusMessage = localized("Добавлено: \(added), пропущено: \(failed)", "Added: \(added), skipped: \(failed)")
            if failed > 0 { NSSound.beep() }
        }
    }

    func appendImage(_ loaded: ImportedImage) throws {
        let pixels = items.reduce(0) { $0 + $1.cgImage.width * $1.cgImage.height }
        guard items.count < ImageLimits.mosaicItems,
              pixels + loaded.image.width * loaded.image.height <= ImageLimits.mosaicPixels else { throw ImageImportError.tooLarge }
        let ratio = CGFloat(loaded.image.width) / CGFloat(loaded.image.height)
        let frame = MosaicGeometry.constrained(CGRect(x: marginMM, y: marginMM, width: 40, height: 40 / ratio), to: paperSizeMM)
        items.append(MosaicItem(sourceURL: loaded.url,
                                image: NSImage(cgImage: loaded.preview, size: NSSize(width: loaded.preview.width, height: loaded.preview.height)),
                                cgImage: loaded.image, frameMM: frame))
        if layoutMode == .grid { arrangeGrid() }
    }

    func removeSelected() {
        guard let selectedItemID else { return }
        items.removeAll { $0.id == selectedItemID }
        self.selectedItemID = nil
        if layoutMode == .grid { arrangeGrid() }
    }

    func beginManualEditing() {
        layoutMode = .free
    }

    func scaleSelected(by requestedFactor: CGFloat) {
        guard let selectedItemID,
              let index = items.firstIndex(where: { $0.id == selectedItemID }) else { return }
        beginManualEditing()

        let paper = paperSizeMM
        let frame = items[index].frameMM
        let minimumFactor = max(10 / max(frame.width, 1), 10 / max(frame.height, 1))
        let maximumFactor = min(
            paper.width / max(frame.width, 1),
            paper.height / max(frame.height, 1)
        )
        let factor = min(max(requestedFactor, minimumFactor), maximumFactor)
        let newSize = CGSize(width: frame.width * factor, height: frame.height * factor)
        let desiredOrigin = CGPoint(
            x: frame.midX - newSize.width / 2,
            y: frame.midY - newSize.height / 2
        )
        items[index].frameMM = CGRect(
            x: min(max(0, desiredOrigin.x), max(0, paper.width - newSize.width)),
            y: min(max(0, desiredOrigin.y), max(0, paper.height - newSize.height)),
            width: newSize.width,
            height: newSize.height
        )
        pushOverlappingPhotos(awayFrom: selectedItemID)
    }

    func snappedFrame(_ proposed: CGRect, excluding itemID: UUID) -> CGRect {
        guard snapEnabled else { return proposed }
        let threshold: CGFloat = 5
        let paper = paperSizeMM
        var result = proposed

        var xCandidates: [CGFloat] = [0, paper.width - proposed.width]
        var yCandidates: [CGFloat] = [0, paper.height - proposed.height]

        for other in items where other.id != itemID {
            let overlapsVertically = proposed.maxY > other.frameMM.minY && proposed.minY < other.frameMM.maxY
            let overlapsHorizontally = proposed.maxX > other.frameMM.minX && proposed.minX < other.frameMM.maxX
            if overlapsVertically {
                xCandidates.append(contentsOf: [
                    other.frameMM.minX,
                    other.frameMM.maxX,
                    other.frameMM.minX - proposed.width,
                    other.frameMM.maxX - proposed.width
                ])
            }
            if overlapsHorizontally {
                yCandidates.append(contentsOf: [
                    other.frameMM.minY,
                    other.frameMM.maxY,
                    other.frameMM.minY - proposed.height,
                    other.frameMM.maxY - proposed.height
                ])
            }
        }

        if let nearestX = xCandidates.min(by: {
            abs($0 - proposed.minX) < abs($1 - proposed.minX)
        }), abs(nearestX - proposed.minX) <= threshold {
            result.origin.x = nearestX
        }
        if let nearestY = yCandidates.min(by: {
            abs($0 - proposed.minY) < abs($1 - proposed.minY)
        }), abs(nearestY - proposed.minY) <= threshold {
            result.origin.y = nearestY
        }

        result.origin.x = min(max(0, result.origin.x), max(0, paper.width - result.width))
        result.origin.y = min(max(0, result.origin.y), max(0, paper.height - result.height))
        return result
    }

    func pushOverlappingPhotos(awayFrom selectedID: UUID) {
        guard snapEnabled,
              let selectedFrame = items.first(where: { $0.id == selectedID })?.frameMM else { return }

        var queue: [UUID] = [selectedID]
        var iterations = 0
        let iterationLimit = min(200, max(20, items.count * 3))

        while !queue.isEmpty && iterations < iterationLimit {
            iterations += 1
            let anchorID = queue.removeFirst()
            guard let anchorFrame = items.first(where: { $0.id == anchorID })?.frameMM else { continue }

            for index in items.indices {
                let otherID = items[index].id
                guard otherID != anchorID, otherID != selectedID else { continue }
                let otherFrame = items[index].frameMM
                guard overlapArea(anchorFrame, otherFrame) > 0.05 else { continue }

                if let newFrame = bestPushedFrame(
                    for: otherFrame,
                    itemID: otherID,
                    awayFrom: anchorFrame,
                    anchorID: anchorID,
                    protectedFrame: selectedFrame
                ), distance(from: otherFrame.origin, to: newFrame.origin) > 0.01 {
                    items[index].frameMM = newFrame
                    queue.append(otherID)
                }
            }
        }
    }

    private func bestPushedFrame(
        for frame: CGRect,
        itemID: UUID,
        awayFrom anchor: CGRect,
        anchorID: UUID,
        protectedFrame: CGRect
    ) -> CGRect? {
        let paper = paperSizeMM
        let candidates = [
            CGRect(x: anchor.maxX, y: frame.minY, width: frame.width, height: frame.height),
            CGRect(x: anchor.minX - frame.width, y: frame.minY, width: frame.width, height: frame.height),
            CGRect(x: frame.minX, y: anchor.maxY, width: frame.width, height: frame.height),
            CGRect(x: frame.minX, y: anchor.minY - frame.height, width: frame.width, height: frame.height)
        ].filter { candidate in
            candidate.minX >= 0 && candidate.minY >= 0 &&
            candidate.maxX <= paper.width && candidate.maxY <= paper.height &&
            (anchorID == selectedItemID || overlapArea(candidate, protectedFrame) <= 0.05)
        }

        return candidates.min { lhs, rhs in
            placementScore(lhs, original: frame, itemID: itemID, anchorID: anchorID) <
            placementScore(rhs, original: frame, itemID: itemID, anchorID: anchorID)
        }
    }

    private func placementScore(
        _ candidate: CGRect,
        original: CGRect,
        itemID: UUID,
        anchorID: UUID
    ) -> CGFloat {
        let collisions = items.reduce(CGFloat.zero) { total, item in
            guard item.id != itemID, item.id != anchorID else { return total }
            return total + overlapArea(candidate, item.frameMM)
        }
        return collisions * 10_000 + distance(from: candidate.origin, to: original.origin)
    }

    private func overlapArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return max(0, intersection.width) * max(0, intersection.height)
    }

    private func distance(from lhs: CGPoint, to rhs: CGPoint) -> CGFloat {
        hypot(lhs.x - rhs.x, lhs.y - rhs.y)
    }

    func removeAll() {
        importGeneration = UUID()
        importTask?.cancel()
        importTask = nil
        pendingImports = 0
        items.removeAll()
        selectedItemID = nil
        statusMessage = localized("Лист очищен", "Sheet cleared")
    }

    private var gridMetrics: (columns: Int, rows: Int, margin: CGFloat, gap: CGFloat) {
        let count = max(1, items.count)
        let paper = paperSizeMM
        let columns = max(1, Int(ceil(sqrt(Double(count) * Double(paper.width / paper.height)))))
        let rows = max(1, Int(ceil(Double(count) / Double(columns))))
        let margin = min(max(0, marginMM), min(paper.width, paper.height) * 0.45)
        let maxGapX = columns > 1 ? max(0, (paper.width - 2 * margin - CGFloat(columns)) / CGFloat(columns - 1)) : gapMM
        let maxGapY = rows > 1 ? max(0, (paper.height - 2 * margin - CGFloat(rows)) / CGFloat(rows - 1)) : gapMM
        return (columns, rows, margin, max(0, min(gapMM, maxGapX, maxGapY)))
    }

    var gridNotice: String? {
        let actual = gridMetrics.gap
        guard !items.isEmpty, layoutMode == .grid, actual + 0.01 < gapMM else { return nil }
        return localized("Интервал уменьшен до \(Double(actual).formatted(.number.precision(.fractionLength(0...1)))) мм, чтобы фото поместились",
                         "Gap reduced to \(Double(actual).formatted(.number.precision(.fractionLength(0...1)))) mm to fit all photos")
    }

    func arrangeGrid() {
        guard !items.isEmpty else { return }
        let paper = paperSizeMM
        let (columns, rows, margin, gap) = gridMetrics
        let cellWidth = (paper.width - margin * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let cellHeight = (paper.height - margin * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        for index in items.indices {
            let ratio = CGFloat(items[index].cgImage.width) / CGFloat(items[index].cgImage.height)
            let width = min(cellWidth, cellHeight * ratio)
            let height = width / ratio
            items[index].frameMM = CGRect(
                x: margin + CGFloat(index % columns) * (cellWidth + gap) + (cellWidth - width) / 2,
                y: margin + CGFloat(index / columns) * (cellHeight + gap) + (cellHeight - height) / 2,
                width: width, height: height)
        }
    }

    func autoArrange() {
        guard !items.isEmpty else {
            statusMessage = localized("Сначала добавьте фотографии", "Add photos first")
            return
        }
        arrangeGrid()
        if layoutMode == .grid {
            statusMessage = localized(
                "Фотографии автоматически размещены по ровной сетке",
                "Photos were automatically arranged in an even grid"
            )
        } else {
            statusMessage = localized(
                "Фотографии автоматически размещены и доступны для ручной правки",
                "Photos were automatically arranged and remain editable"
            )
        }
    }

    func paperSettingsChanged() {
        if layoutMode == .grid { arrangeGrid() }
        else {
            for index in items.indices { items[index].frameMM = MosaicGeometry.constrained(items[index].frameMM, to: paperSizeMM) }
        }
    }

    func save() {
        guard canSave else { return }
        let panel = NSSavePanel()
        panel.title = localized("Сохранить лист мозаики", "Save mosaic sheet")
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [exportFormat.contentType]
        panel.nameFieldStringValue = "mosaic_\(paperPresetID.uppercased()).\(exportFormat.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await export(to: url)
                statusMessage = localized("Сохранено", "Saved") + ": \(url.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                statusMessage = error.localizedDescription
                AppLog.failure("export mosaic", error)
                NSSound.beep()
            }
        }
    }

    func export(to url: URL) async throws {
        guard canSave else { throw ExportError.invalidSize }
        isExporting = true
        defer { isExporting = false }
        statusMessage = localized("Сохранение…", "Saving…")
        let snapshot = MosaicExportSnapshot(items: items.map { .init(image: $0.cgImage, frame: $0.frameMM) },
                                            paper: paperSizeMM, pixels: validRasterSize,
                                            format: exportFormat, dpi: dpi, quality: jpegQuality)
        try await Task.detached(priority: .userInitiated) { try snapshot.write(to: url) }.value
    }
}

private enum MosaicImportInput: Sendable {
    case file(URL)
    case provider(ItemProviderBox)
}

enum MosaicGeometry {
    static func constrained(_ frame: CGRect, to paper: CGSize) -> CGRect {
        guard frame.width.isFinite, frame.height.isFinite, frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width > 0, frame.height > 0 else { return CGRect(x: 0, y: 0, width: 10, height: 10) }
        let factor = min(1, paper.width / frame.width, paper.height / frame.height)
        let width = frame.width * factor, height = frame.height * factor
        return CGRect(x: min(max(0, frame.minX), paper.width - width),
                      y: min(max(0, frame.minY), paper.height - height), width: width, height: height)
    }
}

struct MosaicExportSnapshot: @unchecked Sendable {
    struct Item { let image: CGImage; let frame: CGRect }
    let items: [Item]
    let paper: CGSize
    let pixels: CGSize?
    let format: MosaicExportFormat
    let dpi: Int
    let quality: Double

    func draw(in context: CGContext, size: CGSize) {
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        let sx = size.width / paper.width, sy = size.height / paper.height
        for item in items {
            let frame = CGRect(x: item.frame.minX * sx, y: size.height - item.frame.maxY * sy,
                               width: item.frame.width * sx, height: item.frame.height * sy)
            guard frame.width > 0, frame.height > 0 else { continue }
            let scale = min(frame.width / CGFloat(item.image.width), frame.height / CGFloat(item.image.height))
            let width = CGFloat(item.image.width) * scale, height = CGFloat(item.image.height) * scale
            context.saveGState()
            context.clip(to: frame)
            context.draw(item.image, in: CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height))
            context.restoreGState()
        }
    }

    func write(to url: URL) throws {
        try AtomicFileWriter.write(to: url) { temporary in
            if format == .pdf {
                let data = NSMutableData()
                guard let consumer = CGDataConsumer(data: data) else { throw ExportError.writeFailed }
                var page = CGRect(x: 0, y: 0, width: paper.width / 25.4 * 72, height: paper.height / 25.4 * 72)
                guard let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw ExportError.writeFailed }
                context.beginPDFPage(nil)
                draw(in: context, size: page.size)
                context.endPDFPage()
                context.closePDF()
                try (data as Data).write(to: temporary)
            } else {
                guard let pixels, let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                              bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ExportError.invalidSize }
                draw(in: context, size: pixels)
                guard let image = context.makeImage() else { throw ExportError.renderFailed }
                try RasterWriter.write(image, to: temporary, type: format.contentType, dpi: dpi,
                                       quality: format == .jpeg ? quality : nil)
            }
        }
    }
}
