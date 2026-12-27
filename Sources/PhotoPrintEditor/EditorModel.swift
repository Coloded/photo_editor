import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Metal
import UniformTypeIdentifiers

struct PrintPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let widthMM: Double
    let heightMM: Double
    let category: String

    func displayName(_ language: AppLanguage) -> String {
        guard language == .en else { return name }
        return switch id {
        case "auto": "Automatic"
        case "custom": "Custom"
        case "doc_30x40": "Document 30 × 40 mm"
        case "doc_35x45": "Document 35 × 45 mm"
        case "doc_40x50": "Document 40 × 50 mm"
        case "photo_9x13": "Photo 9 × 13 cm"
        case "photo_10x15": "Photo 10 × 15 cm"
        case "photo_13x18": "Photo 13 × 18 cm"
        case "photo_15x21": "Photo 15 × 21 cm"
        case "photo_20x30": "Photo 20 × 30 cm"
        case "paper_a6": "A6 sheet — 105 × 148 mm"
        case "paper_a5": "A5 sheet — 148 × 210 mm"
        case "paper_a4": "A4 sheet — 210 × 297 mm"
        case "paper_a3": "A3 sheet — 297 × 420 mm"
        case "paper_a2": "A2 sheet — 420 × 594 mm"
        default: name.replacingOccurrences(of: "мм", with: "mm")
        }
    }

    static let all: [PrintPreset] = [
        .init(id: "auto", name: "Автоматически", widthMM: 40, heightMM: 50, category: "Размер"),
        .init(id: "custom", name: "Произвольный", widthMM: 0, heightMM: 0, category: "Размер"),
        .init(id: "doc_30x40", name: "Документ 30 × 40 мм", widthMM: 30, heightMM: 40, category: "Документы"),
        .init(id: "doc_35x45", name: "Документ 35 × 45 мм", widthMM: 35, heightMM: 45, category: "Документы"),
        .init(id: "doc_40x50", name: "Документ 40 × 50 мм", widthMM: 40, heightMM: 50, category: "Документы"),
        .init(id: "photo_9x13", name: "Фото 9 × 13 см", widthMM: 90, heightMM: 130, category: "Фотографии"),
        .init(id: "photo_10x15", name: "Фото 10 × 15 см", widthMM: 100, heightMM: 150, category: "Фотографии"),
        .init(id: "photo_13x18", name: "Фото 13 × 18 см", widthMM: 130, heightMM: 180, category: "Фотографии"),
        .init(id: "photo_15x21", name: "Фото 15 × 21 см", widthMM: 150, heightMM: 210, category: "Фотографии"),
        .init(id: "photo_20x30", name: "Фото 20 × 30 см", widthMM: 200, heightMM: 300, category: "Фотографии"),
        .init(id: "paper_a6", name: "Лист A6 — 105 × 148 мм", widthMM: 105, heightMM: 148, category: "Листы ISO"),
        .init(id: "paper_a5", name: "Лист A5 — 148 × 210 мм", widthMM: 148, heightMM: 210, category: "Листы ISO"),
        .init(id: "paper_a4", name: "Лист A4 — 210 × 297 мм", widthMM: 210, heightMM: 297, category: "Листы ISO"),
        .init(id: "paper_a3", name: "Лист A3 — 297 × 420 мм", widthMM: 297, heightMM: 420, category: "Листы ISO"),
        .init(id: "paper_a2", name: "Лист A2 — 420 × 594 мм", widthMM: 420, heightMM: 594, category: "Листы ISO"),
        .init(id: "paper_a1", name: "A1 — 594 × 841 мм", widthMM: 594, heightMM: 841, category: "Листы ISO"),
        .init(id: "paper_a0", name: "A0 — 841 × 1189 мм", widthMM: 841, heightMM: 1189, category: "Листы ISO")
    ]
}

enum PrintUnit: String, CaseIterable, Identifiable {
    case millimeters = "мм"
    case centimeters = "см"

    var id: String { rawValue }

    func displayName(_ language: AppLanguage) -> String {
        switch self {
        case .millimeters: language == .ru ? "мм" : "mm"
        case .centimeters: language == .ru ? "см" : "cm"
        }
    }

    func inches(from value: Double) -> Double {
        switch self {
        case .millimeters: value / 25.4
        case .centimeters: value / 2.54
        }
    }

    func converted(_ value: Double, from oldUnit: PrintUnit) -> Double {
        guard oldUnit != self else { return value }
        return switch (oldUnit, self) {
        case (.millimeters, .centimeters): value / 10
        case (.centimeters, .millimeters): value * 10
        default: value
        }
    }
}

enum ResizeMode: String, CaseIterable, Identifiable {
    case fill = "Заполнить с обрезкой"
    case fit = "Вписать с полями"

    var id: String { rawValue }

    func displayName(_ language: AppLanguage) -> String {
        switch self {
        case .fill: language == .ru ? "Заполнить с обрезкой" : "Fill and crop"
        case .fit: language == .ru ? "Вписать с полями" : "Fit with margins"
        }
    }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case jpeg = "JPG"
    case png = "PNG"
    case heic = "HEIC"
    case tiff = "TIFF"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        case .tiff: "tiff"
        }
    }

    var contentType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        case .tiff: .tiff
        }
    }
}

struct BlurMark: Sendable {
    let normalizedPoint: CGPoint
    let level: Int
}

@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var sourceURL: URL?
    @Published private(set) var originalImage: NSImage?
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var sourcePixelSize: CGSize = .zero
    @Published var width: Double = 40
    @Published var height: Double = 50
    @Published var paperPresetID = "a4" {
        didSet {
            zoomToOutput = false
            if selectedPresetID == "auto" { applyAutomaticSize() }
            else if selectedPresetID != "custom", !photoPresets.contains(where: { $0.id == selectedPresetID }) {
                applyPreset("paper_" + paperPresetID)
            }
        }
    }
    var selectedPaper: PaperPreset { PaperPreset.all.first { $0.id == paperPresetID } ?? PaperPreset.all[2] }
    var photoPresets: [PrintPreset] {
        PrintPreset.all.filter { $0.widthMM <= selectedPaper.widthMM && $0.heightMM <= selectedPaper.heightMM }
    }
    @Published var customCanvas = false
    @Published var canvasWidth: Double = 100
    @Published var canvasHeight: Double = 150
    @Published var photoEdits = PhotoEdits()
    @Published var unit: PrintUnit = .millimeters
    @Published var selectedPresetID = "auto"
    @Published var dpi: Int = 300
    @Published var resizeMode: ResizeMode = .fit
    @Published var exportFormat: ExportFormat = .jpeg
    @Published var jpegQuality: Double = 0.94
    @Published var brushLevel: Int = 4
    @Published var activeTool: EditorTool = .blur
    @Published var lineWidth: Int = 4
    @Published var drawingColor: NSColor = .systemRed
    @Published private(set) var annotations: [PhotoAnnotation] = []
    @Published var statusMessage = localized(
        "Перетащите фото сюда или нажмите «Обзор»",
        "Drop a photo here or click Browse"
    )
    @Published var isDropTargeted = false

    private let ciContext: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(
                mtlDevice: device,
                options: [.cacheIntermediates: true, .name: "ФотоРазмер Metal"]
            )
        }
        return CIContext(options: [.cacheIntermediates: true])
    }()
    private(set) var imageID = UUID()
    private var imported: ImportedImage?
    private var originalCIImage: CIImage?
    private var workingCIImage: CIImage?
    private var previewOriginalCIImage: CIImage?
    private var previewWorkingCIImage: CIImage?
    private var blurMarks: [BlurMark] = []

    @Published private(set) var isImporting = false
    @Published private(set) var isExporting = false
    @Published private(set) var isRebuildingPreview = false
    private var previewRevision = UUID()
    private var importID = UUID()

    @Published var sheetPosition: SheetPosition = .center
    @Published var zoomToOutput = false

    var outputPoints: CGSize {
        CGSize(width: unit.inches(from: customCanvas ? canvasWidth : width) * 72,
                          height: unit.inches(from: customCanvas ? canvasHeight : height) * 72)
    }

    var previewPaper: CGSize {
        let size = outputPoints
        let paper = CGSize(width: selectedPaper.widthMM / 25.4 * 72, height: selectedPaper.heightMM / 25.4 * 72)
        return size.width > size.height ? CGSize(width: paper.height, height: paper.width) : paper
    }

    var validatedOutputSize: CGSize? {
        guard validatedPhotoSize != nil else { return nil }
        return customCanvas
            ? PrintDimensions.pixels(widthInches: unit.inches(from: canvasWidth), heightInches: unit.inches(from: canvasHeight), dpi: dpi)
            : validatedPhotoSize
    }
    var validatedPhotoSize: CGSize? {
        PrintDimensions.pixels(widthInches: unit.inches(from: width), heightInches: unit.inches(from: height), dpi: dpi)
    }
    var photoFrameRatio: CGSize {
        guard let page = validatedOutputSize, let photo = validatedPhotoSize else { return CGSize(width: 1, height: 1) }
        let scale = resizeMode == .fit ? min(1, page.width / photo.width, page.height / photo.height) : 1
        return CGSize(width: photo.width * scale / page.width, height: photo.height * scale / page.height)
    }
    var outputPixelSize: CGSize { validatedOutputSize ?? .zero }
    var canSave: Bool { previewImage != nil && validatedOutputSize != nil && !isImporting && !isExporting && !isRebuildingPreview }

    var sourceDescription: String {
        guard sourcePixelSize != .zero else { return "Фото не выбрано" }
        return "\(Int(sourcePixelSize.width)) × \(Int(sourcePixelSize.height)) px"
    }

    var outputDescription: String {
        guard let size = validatedOutputSize else { return localized("Недопустимый размер печати", "Invalid print size") }
        let mmWidth = unit.inches(from: customCanvas ? canvasWidth : width) * 25.4
        let mmHeight = unit.inches(from: customCanvas ? canvasHeight : height) * 25.4
        let dimensions = "\(mmWidth.formatted(.number.precision(.fractionLength(0...2)))) × \(mmHeight.formatted(.number.precision(.fractionLength(0...2))))"
        return "\(dimensions) " + localized("мм", "mm") + " · \(Int(size.width)) × \(Int(size.height)) px · \(dpi) DPI"
    }

    var estimatedFileSizeText: String {
        guard validatedOutputSize != nil else { return "—" }
        let pixels = Double(outputPixelSize.width * outputPixelSize.height)
        let bytesPerPixel: Double
        switch exportFormat {
        case .jpeg: bytesPerPixel = 0.10 + jpegQuality * 0.82
        case .heic: bytesPerPixel = 0.06 + jpegQuality * 0.46
        case .png: bytesPerPixel = 2.2
        case .tiff: bytesPerPixel = 3.05
        }
        let estimatedBytes = max(1_024, pixels * bytesPerPixel)
        return ByteCountFormatter.string(fromByteCount: Int64(estimatedBytes), countStyle: .file)
    }

    func applyPreset(_ id: String) {
        selectedPresetID = id
        if id == "auto" {
            applyAutomaticSize()
            return
        }
        guard let preset = PrintPreset.all.first(where: { $0.id == id }), id != "custom" else { return }
        setUnit(.millimeters)
        width = preset.widthMM
        height = preset.heightMM
    }

    private func applyAutomaticSize() {
        let short = min(sourcePixelSize.width, sourcePixelSize.height)
        let long = max(sourcePixelSize.width, sourcePixelSize.height)
        let isA4 = short > 0 && abs(long / short / (297.0 / 210.0) - 1) <= 0.01
        let landscape = sourcePixelSize.width > sourcePixelSize.height
        setUnit(.millimeters)
        let shortMM = min(210, selectedPaper.widthMM)
        let longMM = min(297, selectedPaper.heightMM)
        width = isA4 ? (landscape ? longMM : shortMM) : 40
        height = isA4 ? (landscape ? shortMM : longMM) : 50
    }

    func markSizeAsCustom() {
        selectedPresetID = "custom"
    }

    func swapDimensions() {
        (width, height) = (height, width)
    }

    func refreshLanguage() {
        if let sourceURL {
            statusMessage = localized("Загружено", "Loaded") + ": \(sourceURL.lastPathComponent)"
        } else {
            statusMessage = localized(
                "Перетащите фото сюда или нажмите «Обзор»",
                "Drop a photo here or click Browse"
            )
        }
    }

    func setUnit(_ newUnit: PrintUnit) {
        let oldUnit = unit
        width = newUnit.converted(width, from: oldUnit)
        height = newUnit.converted(height, from: oldUnit)
        canvasWidth = newUnit.converted(canvasWidth, from: oldUnit)
        canvasHeight = newUnit.converted(canvasHeight, from: oldUnit)
        unit = newUnit
    }

    func loadImage(from url: URL) {
        guard !isExporting else { return }
        let id = beginImport()
        Task {
            do { finishImport(try await ImageDecoder.shared.file(url, previewSize: 2048), id: id) }
            catch { failImport(error, id: id) }
        }
    }

    func loadImage(data: Data, suggestedName: String) {
        guard !isExporting else { return }
        decode(data, name: suggestedName, id: beginImport())
    }

    func loadPastedImage(data: Data, suggestedName: String) {
        loadImage(data: data, suggestedName: suggestedName)
    }

    func loadImage(from provider: NSItemProvider, isPaste: Bool) {
        guard !isExporting else { return }
        let id = beginImport()
        DropImageLoader.load(from: provider) { result in
            Task { @MainActor in
                guard self.importID == id else { return }
                switch result {
                case .success(let payload): self.decode(payload.data, name: payload.suggestedName, id: id)
                case .failure(let error): self.failImport(error, id: id)
                }
            }
        }
    }

    private func beginImport() -> UUID {
        importID = UUID()
        isImporting = true
        statusMessage = localized("Загрузка фотографии…", "Loading photo…")
        return importID
    }

    private func decode(_ data: Data, name: String, id: UUID) {
        Task {
            guard importID == id else { return }
            do {
                let loaded = try await ImageDecoder.shared.decode(data, url: URL(fileURLWithPath: name), previewSize: 2048)
                finishImport(loaded, id: id)
            } catch { failImport(error, id: id) }
        }
    }

    private func failImport(_ error: Error, id: UUID) {
        guard importID == id else { return }
        isImporting = false
        statusMessage = error.localizedDescription
        AppLog.failure("import photo", error)
        NSSound.beep()
    }

    private func finishImport(_ loaded: ImportedImage, id: UUID) {
        guard importID == id else { return }
        installImage(loaded)
        isImporting = false
    }

    func installImage(_ loaded: ImportedImage) {
        previewRevision = UUID()
        isRebuildingPreview = false
        imported = loaded
        imageID = UUID()
        sourceURL = loaded.url
        sourcePixelSize = CGSize(width: loaded.image.width, height: loaded.image.height)
        if selectedPresetID == "auto" { applyAutomaticSize() }
        originalCIImage = CIImage(cgImage: loaded.image)
        workingCIImage = originalCIImage
        previewOriginalCIImage = CIImage(cgImage: loaded.preview)
        previewWorkingCIImage = previewOriginalCIImage
        blurMarks.removeAll()
        annotations.removeAll()
        photoEdits = PhotoEdits()
        let image = NSImage(cgImage: loaded.preview, size: NSSize(width: loaded.preview.width, height: loaded.preview.height))
        originalImage = image
        previewImage = image
        statusMessage = localized("Загружено", "Loaded") + ": \(loaded.url.lastPathComponent)"
    }

    func imageForMosaic() throws -> ImportedImage? {
        guard let imported, let workingCIImage else { return nil }
        if blurMarks.isEmpty && annotations.isEmpty { return imported }
        let processed = try Self.replayBlur(blurMarks, on: workingCIImage)
        let photo = try Self.render(image: processed, targetSize: sourcePixelSize, resizeMode: .fit, annotations: annotations)
        return ImportedImage(image: photo, preview: photo, url: imported.url)
    }

    func applyBlur(at normalizedPoint: CGPoint) {
        guard !isExporting, !isRebuildingPreview, let interactivePreview = previewWorkingCIImage else { return }
        let mark = BlurMark(
            normalizedPoint: CGPoint(
                x: min(max(normalizedPoint.x, 0), 1),
                y: min(max(normalizedPoint.y, 0), 1)
            ),
            level: brushLevel
        )
        blurMarks.append(mark)
        // Store lightweight marks; replay full-resolution filters only during export.
        let updatedPreview = Self.applyingBlur(mark, to: interactivePreview)
        updateInteractivePreview(from: updatedPreview)
    }

    func undoBlur() {
        guard !blurMarks.isEmpty else { return }
        blurMarks.removeLast()
        renderBlurMarks()
    }

    func resetBlur() {
        blurMarks.removeAll()
        renderBlurMarks()
    }

    func addAnnotation(tool: EditorTool, start: CGPoint, end: CGPoint) {
        guard !isExporting, tool != .blur else { return }
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance > 0.004 else { return }
        annotations.append(PhotoAnnotation(
            tool: tool,
            start: start,
            end: end,
            color: AnnotationColor(drawingColor),
            relativeLineWidth: CGFloat(lineWidth) / 500
        ))
    }

    func undoAnnotation() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
    }

    func resetAnnotations() {
        annotations.removeAll()
    }

    func save() {
        guard canSave else { return }
        let panel = NSSavePanel()
        panel.title = localized("Сохранить фотографию", "Save photo")
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [exportFormat.contentType]
        let stem = sourceURL?.deletingPathExtension().lastPathComponent ?? "photo"
        let outputWidth = customCanvas ? canvasWidth : width
        let outputHeight = customCanvas ? canvasHeight : height
        panel.nameFieldStringValue = "\(stem)_\(outputWidth.formatted(.number.precision(.fractionLength(0...2))))x\(outputHeight.formatted(.number.precision(.fractionLength(0...2))))\(unit.rawValue).\(exportFormat.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await export(to: url)
                statusMessage = localized("Сохранено", "Saved") + ": \(url.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                statusMessage = error.localizedDescription
                AppLog.failure("export photo", error)
                NSSound.beep()
            }
        }
    }

    func export(to url: URL) async throws {
        _ = try await renderOutput(to: url)
    }

    func printPhoto() {
        Task {
            do {
                guard canSave else { return }
                let info = try PrintSupport.printInfo(for: previewPaper)
                let printable = info.imageablePageBounds
                let area = printable.isEmpty ? previewPaper : printable.size
                if let pdf = try await printData(printableSize: area) {
                    try PrintSupport.showDialog(data: pdf, title: sourceURL?.lastPathComponent ?? "Photo_Editor", printSettings: info)
                }
                refreshLanguage()
            } catch {
                statusMessage = error.localizedDescription
                NSSound.beep()
            }
        }
    }

    func printData(printableSize: CGSize? = nil) async throws -> Data? {
        try await renderOutput(to: nil, printableSize: printableSize ?? previewPaper)
    }

    private func renderOutput(to url: URL?, printableSize: CGSize? = nil) async throws -> Data? {
        guard canSave, let image = workingCIImage, let size = validatedOutputSize else { throw ExportError.invalidSize }
        isExporting = true
        defer { isExporting = false }
        statusMessage = url == nil ? localized("Подготовка к печати…", "Preparing to print…")
            : localized("Сохранение…", "Saving…")
        let page = printableSize ?? outputPoints
        let factor = min(1, page.width / outputPoints.width, page.height / outputPoints.height)
        let printRect = sheetPosition.place(CGSize(width: outputPoints.width * factor, height: outputPoints.height * factor),
                                            in: CGRect(origin: .zero, size: page))
        let snapshot = ImageSnapshot(image: image)
        let mode = resizeMode, shapes = annotations, format = exportFormat, resolution = dpi, quality = jpegQuality
        let marks = blurMarks
        let edits = photoEdits, frame = photoFrame(in: CGRect(origin: .zero, size: size))
        return try await Task.detached(priority: .userInitiated) { () throws -> Data? in
            let processed = try Self.replayBlur(marks, on: snapshot.image)
            let output = try Self.render(image: processed, targetSize: size, resizeMode: mode, annotations: shapes,
                                         photoFrame: frame, edits: edits)
            guard let url else {
                return try PrintSupport.page(size: page) { context in
                    context.draw(output, in: printRect)
                }
            }
            try AtomicFileWriter.write(to: url) { temporary in
                try RasterWriter.write(output, to: temporary, type: format.contentType, dpi: resolution,
                                       quality: format == .jpeg || format == .heic ? quality : nil)
            }
            return nil
        }.value
    }

    private func renderBlurMarks() {
        guard let previewOriginal = previewOriginalCIImage else { return }
        previewRevision = UUID()
        let revision = previewRevision
        let snapshot = ImageSnapshot(image: previewOriginal)
        let marks = blurMarks
        isRebuildingPreview = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let image = try Self.replayBlur(marks, on: snapshot.image)
                    let context = CIContext(options: [.cacheIntermediates: false])
                    guard let cg = context.createCGImage(image, from: image.extent) else { throw ExportError.renderFailed }
                    return ImportedImage(image: cg, preview: cg, url: URL(fileURLWithPath: "preview"))
                }.value
                guard previewRevision == revision else { return }
                previewWorkingCIImage = CIImage(cgImage: result.preview)
                previewImage = NSImage(cgImage: result.preview, size: NSSize(width: result.preview.width, height: result.preview.height))
                isRebuildingPreview = false
            } catch {
                guard previewRevision == revision else { return }
                isRebuildingPreview = false
                statusMessage = error.localizedDescription
                AppLog.failure("rebuild blur", error)
            }
        }
    }

    nonisolated static func replayBlur(_ marks: [BlurMark], on original: CIImage) throws -> CIImage {
        var image = original
        let context = CIContext(options: [.cacheIntermediates: false])
        for (index, mark) in marks.enumerated() {
            image = applyingBlur(mark, to: image)
            if (index + 1).isMultiple(of: 32) {
                guard let rendered = context.createCGImage(image, from: image.extent) else { throw ExportError.renderFailed }
                image = CIImage(cgImage: rendered)
            }
        }
        return image
    }

    private func updateInteractivePreview(from image: CIImage) {
        guard let cgImage = ciContext.createCGImage(image, from: image.extent) else { return }
        // Flatten the rendered preview after every dab. This prevents hundreds
        // of Core Image nodes accumulating while the brush is dragged.
        previewWorkingCIImage = CIImage(cgImage: cgImage)
        previewImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
    }

    nonisolated private static func applyingBlur(_ mark: BlurMark, to image: CIImage) -> CIImage {
        let extent = image.extent
        let center = CGPoint(
            x: extent.minX + mark.normalizedPoint.x * extent.width,
            y: extent.minY + (1 - mark.normalizedPoint.y) * extent.height
        )
        let minSide = min(extent.width, extent.height)
        let radius = minSide * (0.012 + Double(mark.level) * 0.009)
        // Keep blur intensity visually consistent between the reduced preview
        // and the full-resolution export instead of using a fixed pixel sigma.
        let blurRadius = max(1, minSide * (0.00075 + Double(mark.level) * 0.000875))

        let blurred = image
            .clampedToExtent()
            .applyingGaussianBlur(sigma: blurRadius)
            .cropped(to: extent)

        let gradient = CIFilter.radialGradient()
        gradient.center = center
        gradient.radius0 = Float(radius * 0.45)
        gradient.radius1 = Float(radius)
        gradient.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        gradient.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)

        let blend = CIFilter.blendWithMask()
        blend.inputImage = blurred
        blend.backgroundImage = image
        blend.maskImage = gradient.outputImage?.cropped(to: extent)
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    func photoFrame(in page: CGRect) -> CGRect {
        let ratio = photoFrameRatio
        let width = page.width * ratio.width, height = page.height * ratio.height
        return sheetPosition.place(CGSize(width: width, height: height), in: page)
    }

    nonisolated static func render(image: CIImage, targetSize: CGSize, resizeMode: ResizeMode,
                                  annotations: [PhotoAnnotation], photoFrame: CGRect? = nil,
                                  edits: PhotoEdits = PhotoEdits()) throws -> CGImage {
        let ciContext = CIContext(options: [.cacheIntermediates: false])
        let targetWidth = Int(targetSize.width)
        let targetHeight = Int(targetSize.height)
        let source = image.extent
        let page = CGRect(origin: .zero, size: targetSize)
        let placement = edits.placement(source: source.size, frame: photoFrame ?? page, mode: resizeMode)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw ExportError.renderFailed
        }

        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        context.interpolationQuality = .high

        guard let sourceCGImage = ciContext.createCGImage(image, from: source) else {
            throw ExportError.renderFailed
        }
        placement.draw(in: context) { rect in
            context.draw(sourceCGImage, in: rect)
            for annotation in annotations {
                AnnotationRenderer.draw(annotation, in: rect, context: context)
            }
        }

        guard let result = context.makeImage() else { throw ExportError.renderFailed }
        return result
    }

}

private struct ImageSnapshot: @unchecked Sendable { let image: CIImage }

enum ExportError: LocalizedError {
    case invalidSize
    case renderFailed
    case unsupportedFormat
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .invalidSize: localized("Недопустимый размер: проверьте ширину, высоту и DPI", "Invalid size: check width, height and DPI")
        case .renderFailed: localized("Не удалось подготовить изображение", "Could not render the image")
        case .unsupportedFormat: localized("Формат не поддерживается системой", "The format is not supported")
        case .writeFailed: localized("Не удалось записать файл", "Could not write the file")
        }
    }
}
