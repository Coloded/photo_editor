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
    var editorImageID: UUID?
    let sourceURL: URL
    let image: NSImage
    let cgImage: CGImage
    var frameMM: CGRect
    var edits = PhotoEdits()
    var manualOrientation = false
    var sourceSize: CGSize { CGSize(width: cgImage.width, height: cgImage.height) }
}

@MainActor
final class MosaicModel: ObservableObject {
    @Published var items: [MosaicItem] = []
    @Published var selectedItemID: UUID?
    @Published var paperPresetID = "a4" { didSet { updatePhotoPresetForSheet() } }
    @Published var isLandscape = false { didSet { updatePhotoPresetForSheet() } }
    @Published var layoutMode: MosaicLayoutMode = .grid
    @Published var uniformSize = false {
        didSet {
            if uniformSize {
                layoutMode = .grid
                groupScale = 100
                updatePhotoPresetForSheet()
            }
            arrangeGrid()
        }
    }
    @Published private(set) var photoPresetID = "doc_40x50"
    @Published var photoSideAMM: Double = 40 { didSet { if uniformSize { arrangeGrid() } } }
    @Published var photoSideBMM: Double = 50 { didSet { if uniformSize { arrangeGrid() } } }
    @Published var photosLandscape = false { didSet { if uniformSize { arrangeGrid() } } }
    @Published var cropUniformPhotos = false
    @Published private(set) var groupScale: Double = 100
    @Published var snapEnabled = true
    @Published var dpi = 300
    @Published var marginMM: CGFloat = 10 { didSet { if uniformSize { arrangeGrid() } } }
    @Published var gapMM: CGFloat = 4 { didSet { if uniformSize { arrangeGrid() } } }
    @Published var exportFormat: MosaicExportFormat = .pdf
    @Published var jpegQuality = 0.92
    @Published var statusMessage = localized(
        "Перетащите несколько фотографий на лист",
        "Drop multiple photos onto the sheet"
    )
    @Published var isDropTargeted = false

    var fillsPhotoFrames: Bool { uniformSize && cropUniformPhotos }

    private var groupBounds: CGRect {
        items.reduce(CGRect.null) { $0.union($1.frameMM) }
    }

    var maximumGroupScale: Double {
        guard !items.isEmpty else { return 100 }
        let paper = paperSizeMM
        if uniformSize, let base = uniformBaseSize {
            let width = paper.width - 2 * marginMM
            let height = paper.height - 2 * marginMM
            let largest = (1...items.count).map { columns in
                let rows = (items.count + columns - 1) / columns
                return min((width - CGFloat(columns - 1) * gapMM) / (CGFloat(columns) * base.width),
                           (height - CGFloat(rows - 1) * gapMM) / (CGFloat(rows) * base.height))
            }.max() ?? 1
            return max(100, (largest * 100).rounded(.down), groupScale)
        }
        if layoutMode == .free, !groupBounds.isEmpty {
            return max(groupScale, (groupScale * min(paper.width / groupBounds.width,
                                                     paper.height / groupBounds.height)).rounded(.down))
        }
        return max(100, groupScale)
    }

    func setGroupScale(_ percent: Double) {
        let next = min(max(5, percent), maximumGroupScale)
        if layoutMode == .free, !uniformSize, !groupBounds.isEmpty {
            let bounds = groupBounds
            let factor = next / groupScale
            let size = CGSize(width: bounds.width * factor, height: bounds.height * factor)
            let paper = paperSizeMM
            let x = min(max(0, bounds.midX - size.width / 2), max(0, paper.width - size.width))
            let y = min(max(0, bounds.midY - size.height / 2), max(0, paper.height - size.height))
            for index in items.indices {
                let previous = items[index].frameMM
                items[index].frameMM = CGRect(x: x + (previous.minX - bounds.minX) * factor,
                                              y: y + (previous.minY - bounds.minY) * factor,
                                              width: previous.width * factor, height: previous.height * factor)
            }
        }
        groupScale = next
        if layoutMode == .grid || uniformSize { arrangeGrid() }
    }

    func resetSettings() {
        uniformSize = false
        photoPresetID = "doc_40x50"
        paperPresetID = "a4"
        isLandscape = false
        layoutMode = .grid
        photoSideAMM = 40
        photoSideBMM = 50
        photosLandscape = false
        cropUniformPhotos = false
        groupScale = 100
        snapEnabled = true
        marginMM = 10
        gapMM = 4
        dpi = 300
        exportFormat = .pdf
        jpegQuality = 0.92
        arrangeGrid()
    }

    var photoPresets: [PrintPreset] {
        let sheets = PaperPreset.all.map {
            PrintPreset(id: $0.id, name: $0.name, widthMM: $0.widthMM, heightMM: $0.heightMM, category: "ISO")
        }
        let photos = PrintPreset.all.filter { $0.id.hasPrefix("doc_") || $0.id.hasPrefix("photo_") }
        let paper = selectedPaper
        return (sheets + photos).filter { $0.widthMM <= paper.widthMM && $0.heightMM <= paper.heightMM }
    }

    private func updatePhotoPresetForSheet() {
        guard uniformSize else { return }
        if photoPresetID == "custom" {
            arrangeGrid()
        } else {
            let fits = photoPresets.contains { $0.id == photoPresetID }
            applyPhotoPreset(fits ? photoPresetID : selectedPaper.id)
        }
    }

    func applyPhotoPreset(_ id: String) {
        if id == "custom" {
            photoPresetID = id
            groupScale = 100
            arrangeGrid()
            return
        }
        guard let preset = photoPresets.first(where: { $0.id == id }) else { return }
        photoPresetID = id
        groupScale = 100
        photoSideAMM = preset.widthMM
        photoSideBMM = preset.heightMM
        let paper = paperSizeMM
        // ISO tiles need the full sheet, e.g. two 210 × 148 mm frames on A4.
        if preset.category == "ISO" {
            marginMM = 0
            gapMM = 0
        } else {
            let room = min(selectedPaper.widthMM - preset.widthMM, selectedPaper.heightMM - preset.heightMM)
            marginMM = min(marginMM, floor(room / 2))
        }
        let vertical = gridForSize(CGSize(width: preset.widthMM, height: preset.heightMM))
        let horizontal = gridForSize(CGSize(width: preset.heightMM, height: preset.widthMM))
        let portraitCount = vertical.columns * vertical.rows
        let landscapeCount = horizontal.columns * horizontal.rows
        photosLandscape = portraitCount == landscapeCount ? paper.width > paper.height : landscapeCount > portraitCount
    }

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
    var canSave: Bool {
        canPrint && (exportFormat == .pdf || validRasterSize != nil)
    }
    var canPrint: Bool {
        !items.isEmpty && (!uniformSize || items.count <= uniformCapacity) && pendingImports == 0 && !isExporting
    }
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

    func updatePhoto(_ id: UUID, edits: PhotoEdits) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].edits = edits
        items[index].manualOrientation = true
        if layoutMode == .grid { arrangeGrid() }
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

    func includeEditorPhoto(_ editor: EditorModel) throws {
        guard !isExporting else { throw ExportError.renderFailed }
        if items.isEmpty {
            paperPresetID = editor.paperPresetID
            isLandscape = editor.previewPaper.width > editor.previewPaper.height
            layoutMode = .grid
            let id = editor.selectedPresetID.replacingOccurrences(of: "paper_", with: "")
            uniformSize = id != "auto"
            if uniformSize {
                applyPhotoPreset(id)
                if id == "custom" {
                    photoSideAMM = editor.unit.inches(from: editor.width) * 25.4
                    photoSideBMM = editor.unit.inches(from: editor.height) * 25.4
                    photosLandscape = editor.width > editor.height
                }
                cropUniformPhotos = editor.resizeMode == .fill
            } else {
                groupScale = 100
            }
        }
        guard !items.contains(where: { $0.editorImageID == editor.imageID }),
              let image = try editor.imageForMosaic() else { return }
        try appendImage(image)
        let index = items.count - 1
        items[index].editorImageID = editor.imageID
        items[index].edits = editor.photoEdits
        items[index].manualOrientation = editor.photoEdits.turns != 0
        if layoutMode == .grid { arrangeGrid() }
    }

    private func availableFrame(_ frame: CGRect) -> CGRect? {
        let bounds = CGRect(origin: .zero, size: paperSizeMM)
        let xs = Set([frame.minX, 0] + items.map { $0.frameMM.maxX + gapMM }).sorted()
        let ys = Set([frame.minY, 0] + items.map { $0.frameMM.maxY + gapMM }).sorted()
        for y in ys where y + frame.height <= bounds.height {
            for x in xs where x + frame.width <= bounds.width {
                let candidate = CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
                if !items.contains(where: { !$0.frameMM.intersection(candidate).isEmpty }) { return candidate }
            }
        }
        return nil
    }

    func choosePhotoFormat(_ id: String) {
        uniformSize = id != "auto"
        if uniformSize {
            applyPhotoPreset(id)
            if id != "custom" { fitAddedPhotos() }
        }
    }

    private func fitAddedPhotos() {
        guard uniformSize, items.count > uniformCapacity else { return }
        // Step down through ISO formats before falling back to a proportional grid.
        if let index = PaperPreset.all.firstIndex(where: { $0.id == photoPresetID }) {
            for smaller in PaperPreset.all.prefix(index).reversed() {
                applyPhotoPreset(smaller.id)
                if items.count <= uniformCapacity { return }
            }
        }
        groupScale = 100
        uniformSize = false
    }

    func appendImage(_ loaded: ImportedImage) throws {
        let pixels = items.reduce(0) { $0 + $1.cgImage.width * $1.cgImage.height }
        guard items.count < ImageLimits.mosaicItems,
              pixels + loaded.image.width * loaded.image.height <= ImageLimits.mosaicPixels else { throw ImageImportError.tooLarge }
        let ratio = CGFloat(loaded.image.width) / CGFloat(loaded.image.height)
        let frame = MosaicGeometry.constrained(CGRect(x: marginMM, y: marginMM, width: 40, height: 40 / ratio), to: paperSizeMM)
        var target = frame
        if layoutMode == .free, !items.isEmpty {
            if let space = availableFrame(frame) {
                target = space
            } else {
                layoutMode = .grid
                groupScale = 100
            }
        }
        items.append(MosaicItem(sourceURL: loaded.url,
                                image: NSImage(cgImage: loaded.preview, size: NSSize(width: loaded.preview.width, height: loaded.preview.height)),
                                cgImage: loaded.image, frameMM: target))
        if layoutMode == .grid {
            fitAddedPhotos()
            arrangeGrid()
        }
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
        guard !uniformSize, let selectedItemID,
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
        let columns = min(count, max(1, Int(ceil(sqrt(Double(count) * Double(paper.width / paper.height))))))
        let rows = max(1, Int(ceil(Double(count) / Double(columns))))
        let margin = min(max(0, marginMM), min(paper.width, paper.height) * 0.45)
        let maxGapX = columns > 1 ? max(0, (paper.width - 2 * margin - CGFloat(columns)) / CGFloat(columns - 1)) : gapMM
        let maxGapY = rows > 1 ? max(0, (paper.height - 2 * margin - CGFloat(rows)) / CGFloat(rows - 1)) : gapMM
        return (columns, rows, margin, max(0, min(gapMM, maxGapX, maxGapY)))
    }

    var gridNotice: String? {
        if uniformSize {
            guard uniformGrid != nil else {
                return localized("Укажите размер каждой стороны от 1 до 1200 мм.",
                                 "Enter a size from 1 to 1200 mm for each side.")
            }
            let capacity = uniformCapacity
            return items.count > capacity || capacity == 0
                ? localized("Помещается \(capacity) из \(items.count) фото. Уменьшите размер, поля или интервал либо выберите лист больше.",
                            "Fits \(capacity) of \(items.count) photos. Reduce the size, margins or gap, or choose a larger sheet.")
                : nil
        }
        let actual = gridMetrics.gap
        guard !items.isEmpty, layoutMode == .grid, actual + 0.01 < gapMM else { return nil }
        return localized("Интервал уменьшен до \(Double(actual).formatted(.number.precision(.fractionLength(0...1)))) мм, чтобы фото поместились",
                         "Gap reduced to \(Double(actual).formatted(.number.precision(.fractionLength(0...1)))) mm to fit all photos")
    }

    func arrangeGrid() {
        guard !items.isEmpty else { return }
        if uniformSize {
            let grid = uniformGrid
            let capacity = uniformCapacity
            for index in items.indices {
                if let grid, index < capacity {
                    items[index].frameMM = CGRect(
                        x: marginMM + CGFloat(index % grid.columns) * (grid.size.width + gapMM),
                        y: marginMM + CGFloat(index / grid.columns) * (grid.size.height + gapMM),
                        width: grid.size.width, height: grid.size.height
                    )
                } else {
                    items[index].frameMM = .zero
                }
            }
            return
        }
        let paper = paperSizeMM
        if groupScale > 100 { groupScale = 100 }
        let (columns, rows, margin, gap) = gridMetrics
        let cellWidth = (paper.width - margin * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let cellHeight = (paper.height - margin * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        for index in items.indices {
            let image = items[index].edits.croppedSize(items[index].sourceSize)
            let ratio = image.width / image.height
            let width = min(cellWidth, cellHeight * ratio) * min(1, groupScale / 100)
            let height = width / ratio
            items[index].frameMM = CGRect(
                x: margin + CGFloat(index % columns) * (cellWidth + gap) + (cellWidth - width) / 2,
                y: margin + CGFloat(index / columns) * (cellHeight + gap) + (cellHeight - height) / 2,
                width: width, height: height)
        }
    }

    private var uniformBaseSize: CGSize? {
        guard (1...1200).contains(photoSideAMM), (1...1200).contains(photoSideBMM) else { return nil }
        let shortSide = min(photoSideAMM, photoSideBMM)
        let longSide = max(photoSideAMM, photoSideBMM)
        return CGSize(width: photosLandscape ? longSide : shortSide,
                      height: photosLandscape ? shortSide : longSide)
    }

    private var uniformGrid: (size: CGSize, columns: Int, rows: Int)? {
        guard let base = uniformBaseSize else { return nil }
        let size = CGSize(width: base.width * groupScale / 100, height: base.height * groupScale / 100)
        return gridForSize(size)
    }

    private func gridForSize(_ size: CGSize) -> (size: CGSize, columns: Int, rows: Int) {
        let paper = paperSizeMM
        let width = max(0, paper.width - 2 * marginMM)
        let height = max(0, paper.height - 2 * marginMM)
        let columns = Int(((width + gapMM + 1e-8) / (size.width + gapMM)).rounded(.down))
        let rows = Int(((height + gapMM + 1e-8) / (size.height + gapMM)).rounded(.down))
        return (size, columns, rows)
    }

    var uniformCapacity: Int {
        uniformGrid.map { $0.columns * $0.rows } ?? 0
    }

    func rotatesPhoto(_ item: MosaicItem) -> Bool {
        let image = item.edits.croppedSize(item.sourceSize)
        // A manual rotation takes precedence, so both rotate buttons remain usable in the fixed-size layout.
        return uniformSize && !item.manualOrientation && image.width != image.height && (image.width > image.height) != photosLandscape
    }

    func displayedEdits(_ item: MosaicItem) -> PhotoEdits {
        var edits = item.edits
        if rotatesPhoto(item) { edits.rotate(clockwise: true) }
        return edits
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
        let snapshot = exportSnapshot
        try await Task.detached(priority: .userInitiated) { try snapshot.write(to: url) }.value
    }

    func printSheet() {
        guard canPrint else { return }
        let snapshot = exportSnapshot
        isExporting = true
        statusMessage = localized("Подготовка к печати…", "Preparing to print…")
        Task {
            defer { isExporting = false }
            do {
                let pdf = try await Task.detached(priority: .userInitiated) { try snapshot.pdfData() }.value
                try PrintSupport.showDialog(data: pdf, title: localized("Мозаика", "Mosaic"))
                refreshLanguage()
            } catch {
                statusMessage = error.localizedDescription
                NSSound.beep()
            }
        }
    }

    private var exportSnapshot: MosaicExportSnapshot {
        MosaicExportSnapshot(items: items.map {
            .init(image: $0.cgImage, frame: $0.frameMM, fillsFrame: fillsPhotoFrames, edits: displayedEdits($0))
        },
                                            paper: paperSizeMM, pixels: validRasterSize,
                                            format: exportFormat, dpi: dpi, quality: jpegQuality)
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
    struct Item {
        let image: CGImage
        let frame: CGRect
        var fillsFrame = false
        var edits = PhotoEdits()
    }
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
            let source = CGSize(width: item.image.width, height: item.image.height)
            item.edits.placement(source: source, frame: frame, mode: item.fillsFrame ? .fill : .fit)
                .draw(in: context) { context.draw(item.image, in: $0) }
        }
    }

    func pdfData() throws -> Data {
        let size = CGSize(width: paper.width / 25.4 * 72, height: paper.height / 25.4 * 72)
        return try PrintSupport.page(size: size) { draw(in: $0, size: size) }
    }

    func write(to url: URL) throws {
        try AtomicFileWriter.write(to: url) { temporary in
            if format == .pdf {
                try pdfData().write(to: temporary)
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
