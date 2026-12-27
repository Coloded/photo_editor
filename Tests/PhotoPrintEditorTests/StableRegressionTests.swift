import Testing
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
@testable import PhotoPrintEditor

@Suite(.serialized)
@MainActor
struct StableRegressionTests {
    private func sample(_ name: String = "test.png", color: CGColor = CGColor(red: 1, green: 0, blue: 0, alpha: 1)) -> ImportedImage {
        let context = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        let image = context.makeImage()!
        return ImportedImage(image: image, preview: image, url: URL(fileURLWithPath: name))
    }

    private func pngData() -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, sample().image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func provider(_ name: String, delay: Double) -> NSItemProvider {
        let data = pngData()
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { completion(data, nil) }
            return nil
        }
        return provider
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Operation did not complete within five seconds")
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test
    func testInvalidSizesCannotCrashDescriptionsOrExport() {
        let model = EditorModel()
        for value in [0, -1, Double.infinity, Double.nan, 1e20, 1e100] {
            model.width = value
            #expect(model.validatedOutputSize == nil)
            #expect(!(model.canSave))
            #expect(!(model.outputDescription.isEmpty))
            #expect((model.estimatedFileSizeText) == ("—"))
        }
        model.width = 40
        #expect((model.outputPixelSize) == (CGSize(width: 472, height: 591)))
        model.setUnit(.centimeters)
        #expect((model.width) == (4))
        #expect((model.outputPixelSize) == (CGSize(width: 472, height: 591)))
    }

    @Test
    func testFreeLayoutSurvivesAddingAndRemovingPhotos() throws {
        let model = MosaicModel()
        try model.appendImage(sample("first.png"))
        model.layoutMode = .free
        model.items[0].frameMM = CGRect(x: 25, y: 50, width: 60, height: 30)
        let before = model.items[0].frameMM
        try model.appendImage(sample("second.png"))
        #expect((model.items[0].frameMM) == (before))
        #expect(model.items[0].frameMM.intersection(model.items[1].frameMM).isEmpty)
        model.selectedItemID = model.items[1].id
        model.removeSelected()
        #expect((model.items[0].frameMM) == (before))
    }

    @Test
    func testGridFitsAllPaperSizesAtExtremeSpacing() throws {
        let model = MosaicModel()
        for _ in 0..<100 { try model.appendImage(sample()) }
        model.marginMM = 30
        model.gapMM = 20
        for paper in PaperPreset.all {
            for landscape in [false, true] {
                model.paperPresetID = paper.id
                model.isLandscape = landscape
                model.arrangeGrid()
                for item in model.items {
                    #expect((item.frameMM.width) > (0))
                    #expect((item.frameMM.height) > (0))
                    #expect((item.frameMM.minX) >= (0))
                    #expect((item.frameMM.minY) >= (0))
                    #expect((item.frameMM.maxX) <= (model.paperSizeMM.width + 0.0001))
                    #expect((item.frameMM.maxY) <= (model.paperSizeMM.height + 0.0001))
                }
            }
        }
        model.paperPresetID = "a6"
        #expect(model.gridNotice != nil)
    }

    @Test
    func testSinglePhotoBecomesMosaicOnRepeatedDrops() async throws {
        let editor = EditorModel()
        editor.paperPresetID = "a4"
        editor.installImage(sample("first.png"))
        editor.applyPreset("paper_a4")
        editor.photoEdits.turns = 1
        let mosaic = MosaicModel()
        try mosaic.includeEditorPhoto(editor)
        #expect(mosaic.items.count == 1 && mosaic.items[0].edits.turns == 1)
        #expect(mosaic.items[0].frameMM.size == CGSize(width: 210, height: 297))
        mosaic.loadImages(from: [provider("second.png", delay: 0.01)])
        try await waitUntil { mosaic.pendingImports == 0 }
        #expect(mosaic.items.count == 2 && mosaic.photoPresetID == "a5")
        try mosaic.includeEditorPhoto(editor)
        mosaic.loadImages(from: [provider("third.png", delay: 0.01), provider("fourth.png", delay: 0.01)])
        try await waitUntil { mosaic.pendingImports == 0 }
        #expect(mosaic.items.count == 4 && mosaic.photoPresetID == "a6")
        #expect(mosaic.items.first?.sourceURL.lastPathComponent == "first.png")
        #expect(mosaic.canPrint)
        for (index, item) in mosaic.items.enumerated() {
            #expect(item.frameMM.size == CGSize(width: 105, height: 148))
            #expect(mosaic.items.prefix(index).allSatisfy { $0.frameMM.intersection(item.frameMM).isEmpty })
        }
        try mosaic.appendImage(sample("fifth.png"))
        #expect(mosaic.canPrint && mosaic.items.allSatisfy { !$0.frameMM.isEmpty })
    }

    @Test
    func testSinglePhotoSheetIsIndependentOfPhotoSize() async throws {
        let editor = EditorModel()
        editor.installImage(sample())
        editor.applyPreset("paper_a6")
        editor.paperPresetID = "a5"
        #expect(editor.width == 105 && editor.height == 148)
        #expect(!editor.photoPresets.contains { $0.id == "paper_a4" })
        let rendered = try await editor.printData()
        let data = try #require(rendered)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let pdf = try #require(CGPDFDocument(provider))
        let page = try #require(pdf.page(at: 1)).getBoxRect(.mediaBox)
        #expect(abs(page.width - 148 / 25.4 * 72) < 0.01)
        #expect(abs(page.height - 210 / 25.4 * 72) < 0.01)
    }

    @Test
    func testMosaicPhotoPresetsOnA4() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = MosaicModel()
        model.uniformSize = true
        let photo = sample()
        for _ in 0..<4 { try model.appendImage(photo) }
        model.setGroupScale(50)
        model.applyPhotoPreset("a6")
        #expect(model.paperPresetID == "a4" && model.groupScale == 100)
        #expect(model.uniformCapacity == 4 && model.canSave)
        #expect(model.items.map(\.frameMM) == (0..<4).map {
            CGRect(x: ($0 % 2) * 105, y: ($0 / 2) * 148, width: 105, height: 148)
        })
        try await model.export(to: directory.appendingPathComponent("four.pdf"))
        model.applyPhotoPreset("a5")
        #expect(model.uniformCapacity == 2 && !model.canSave)
        model.items.removeLast(2)
        model.arrangeGrid()
        #expect(model.canSave && model.photosLandscape)
        #expect(model.items[1].frameMM == CGRect(x: 0, y: 148, width: 210, height: 148))
        try await model.export(to: directory.appendingPathComponent("two.pdf"))
        model.isLandscape = true
        #expect(model.uniformCapacity == 2 && !model.photosLandscape)
        #expect(model.items[1].frameMM == CGRect(x: 148, y: 0, width: 148, height: 210))
        model.applyPhotoPreset("a4")
        #expect(model.uniformCapacity == 1 && model.items[0].frameMM.size == model.paperSizeMM)
        model.paperPresetID = "a6"
        #expect(model.photoPresetID == "a6")
        #expect(!model.photoPresets.contains { $0.id == "a5" || $0.id == "photo_10x15" })
        model.applyPhotoPreset("custom")
        model.photoSideAMM = 60
        model.photoSideBMM = 90
        #expect(model.items[0].frameMM.size == CGSize(width: 90, height: 60))
        model.resetSettings()
        #expect(model.photoPresetID == "doc_40x50" && model.marginMM == 10 && model.gapMM == 4)
    }

    @Test
    func testUniformMosaicKeepsExactSizeAndBlocksPartialExport() async throws {
        let model = MosaicModel()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        model.uniformSize = true
        let portrait = sample().image.cropping(to: CGRect(x: 0, y: 0, width: 20, height: 40))!
        try model.appendImage(ImportedImage(image: portrait, preview: portrait, url: URL(fileURLWithPath: "portrait.png")))
        for _ in 1..<16 { try model.appendImage(sample()) }
        #expect(model.items.allSatisfy { $0.frameMM.size == CGSize(width: 40, height: 50) })
        let upright = model.rotatesPhoto(model.items[0])
        let sideways = model.rotatesPhoto(model.items[1])
        #expect(!upright && sideways)
        try await model.export(to: directory.appendingPathComponent("portrait.pdf"))

        model.photosLandscape = true
        #expect(model.items.allSatisfy { $0.frameMM.size == CGSize(width: 50, height: 40) })
        let rotated = model.rotatesPhoto(model.items[0])
        let unrotated = model.rotatesPhoto(model.items[1])
        #expect(rotated && !unrotated)
        model.paperPresetID = "a6"
        #expect(!model.canSave)
        #expect(model.gridNotice != nil)
        #expect(model.items.count == 16)
        #expect(model.items.contains { $0.frameMM.isEmpty })
        model.paperPresetID = "a4"
        #expect(model.canSave)
        model.uniformSize = false
        #expect(model.items[0].frameMM.height == 2 * model.items[0].frameMM.width)
    }

    @Test
    func testUniformMosaicFitCropAndReset() async throws {
        let model = MosaicModel()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        model.uniformSize = true
        model.photosLandscape = true
        model.photoSideAMM = 90
        model.photoSideBMM = 60
        model.dpi = 254
        model.exportFormat = .png
        try model.appendImage(sample())
        let id = model.items[0].id
        #expect(model.items[0].frameMM.size == CGSize(width: 90, height: 60))
        let fit = directory.appendingPathComponent("fit.png")
        try await model.export(to: fit)
        let fitted = try #require(NSBitmapImageRep(data: Data(contentsOf: fit)))
        func redHeight(_ bitmap: NSBitmapImageRep) -> Int {
            (0..<bitmap.pixelsHigh).count { y in
                guard let color = bitmap.colorAt(x: 500, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.redComponent - color.greenComponent > 0.4
            }
        }
        let fittedHeight = redHeight(fitted)
        #expect(fittedHeight == 450)

        model.cropUniformPhotos = true
        let fill = directory.appendingPathComponent("fill.png")
        try await model.export(to: fill)
        let filled = try #require(NSBitmapImageRep(data: Data(contentsOf: fill)))
        let filledHeight = redHeight(filled)
        #expect(filledHeight == 600)

        model.resetSettings()
        #expect(model.items.map(\.id) == [id])
        #expect(!model.uniformSize && !model.cropUniformPhotos && !model.photosLandscape)
        #expect(model.photoSideAMM == 40 && model.photoSideBMM == 50)
        #expect(model.exportFormat == .pdf && model.dpi == 300)
    }

    @Test
    func testSinglePhotoCropRotationAndSeparateCanvasExport() async throws {
        let context = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
        let image = try #require(context.makeImage())
        let model = EditorModel()
        model.installImage(ImportedImage(image: image, preview: image, url: URL(fileURLWithPath: "bands.png")))
        model.photoEdits.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1)
        model.photoEdits.rotate(clockwise: true)
        #expect(model.photoEdits.crop == CGRect(x: 0, y: 0, width: 1, height: 0.25))
        model.width = 40
        model.height = 20
        model.customCanvas = true
        model.canvasWidth = 60
        model.canvasHeight = 60
        model.dpi = 254
        model.exportFormat = .png
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("canvas.png")
        try await model.export(to: url)
        let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
        #expect(bitmap.pixelsWide == 600 && bitmap.pixelsHigh == 600)
        let center = try #require(bitmap.colorAt(x: 300, y: 300)?.usingColorSpace(.sRGB))
        let outside = try #require(bitmap.colorAt(x: 90, y: 300)?.usingColorSpace(.sRGB))
        #expect(center.redComponent > 0.9 && center.blueComponent < 0.1)
        #expect(outside.greenComponent > 0.9)
        model.photoEdits.rotate(clockwise: false)
        #expect(model.photoEdits.crop == CGRect(x: 0, y: 0, width: 0.25, height: 1))
    }

    @Test
    func testMosaicGroupScaleAppliesToAllPhotos() throws {
        let model = MosaicModel()
        try model.appendImage(sample())
        try model.appendImage(sample())
        let baseline = model.items.map(\.frameMM)
        model.setGroupScale(50)
        #expect(zip(model.items, baseline).allSatisfy { $0.frameMM.width == $1.width / 2 })
        model.uniformSize = true
        model.setGroupScale(200)
        #expect(model.items.allSatisfy { $0.frameMM.size == CGSize(width: 80, height: 100) })
        #expect(model.canSave)
        model.uniformSize = false
        model.layoutMode = .free
        let free = model.items.map(\.frameMM)
        model.setGroupScale(50)
        #expect(zip(model.items, free).allSatisfy { $0.frameMM.size.width == $1.width / 2 })

        let single = MosaicModel()
        single.isLandscape = true
        try single.appendImage(sample())
        #expect(single.items[0].frameMM.width == single.paperSizeMM.width - 2 * single.marginMM)
    }

    @Test
    func testShrinkingFreePaperKeepsPhotosReachableAndProportional() throws {
        let model = MosaicModel()
        try model.appendImage(sample())
        model.layoutMode = .free
        model.items[0].frameMM = CGRect(x: 700, y: 1000, width: 400, height: 200)
        model.paperPresetID = "a6"
        model.paperSettingsChanged()
        let frame = model.items[0].frameMM
        #expect(abs((frame.width / frame.height) - (2)) <= 0.0001)
        #expect((frame.minX) >= (0))
        #expect((frame.minY) >= (0))
        #expect((frame.maxX) <= (105))
        #expect((frame.maxY) <= (148))
    }

    @Test
    func testAtomicFailurePreservesExistingFileAndCleansTemporaryFiles() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("result.png")
        let original = Data("original".utf8)
        try original.write(to: file)
        #expect(throws: (any Error).self) { try AtomicFileWriter.write(to: file) { temporary in
            try Data("partial".utf8).write(to: temporary)
            throw ExportError.writeFailed
        } }
        #expect((try Data(contentsOf: file)) == (original))
        #expect((try FileManager.default.contentsOfDirectory(atPath: directory.path)) == (["result.png"]))
        try AtomicFileWriter.write(to: file) { try Data("complete".utf8).write(to: $0) }
        #expect((try Data(contentsOf: file)) == (Data("complete".utf8)))
    }

    @Test
    func testFullSizePDFDoesNotRequireHugeRasterBuffer() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = MosaicModel()
        try model.appendImage(sample())
        model.paperPresetID = "a0"
        model.dpi = 600
        model.paperSettingsChanged()
        #expect(model.validRasterSize == nil)
        model.exportFormat = .png
        #expect(!(model.canSave))
        model.exportFormat = .pdf
        #expect(model.canSave)
        let file = directory.appendingPathComponent("a0.pdf")
        try await model.export(to: file)
        let pdf = try #require(CGPDFDocument(file as CFURL))
        let page = try #require(pdf.page(at: 1))
        #expect(abs((page.getBoxRect(.mediaBox).width) - (841 / 25.4 * 72)) <= 0.01)
        #expect(abs((page.getBoxRect(.mediaBox).height) - (1189 / 25.4 * 72)) <= 0.01)
        #expect((try Data(contentsOf: file).count) < (1_000_000))
    }

    @Test
    func testPhotoExportPixelsAndDPI() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = EditorModel()
        model.installImage(sample())
        model.exportFormat = .png
        let file = directory.appendingPathComponent("photo.png")
        try await model.export(to: file)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((properties[kCGImagePropertyPixelWidth] as? Int) == (472))
        #expect((properties[kCGImagePropertyPixelHeight] as? Int) == (591))
        #expect(abs(((properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0) - (300)) <= 0.1)
        #expect(!(model.isExporting))
    }

    @Test
    func testPortraitSheetFitsByDefaultAndA4PresetUsesPrintDimensions() throws {
        let model = EditorModel()
        try #require(model.validatedOutputSize != nil)
        let page = CGRect(origin: .zero, size: model.outputPixelSize)
        let source = CGSize(width: 736, height: 1040)
        let fitted = PrintGeometry.imageRect(source: source, page: page, mode: model.resizeMode)
        #expect(model.resizeMode == .fit)
        #expect(page.insetBy(dx: -0.01, dy: -0.01).contains(fitted))
        model.applyPreset("paper_a4")
        #expect(model.outputPixelSize == CGSize(width: 2480, height: 3508))
    }

    @Test
    func testPreviewShowsPhysicalSizeOnPrintPaper() throws {
        let model = EditorModel()
        model.installImage(sample())
        let view = BlurImageView(frame: CGRect(x: 0, y: 0, width: 800, height: 700))
        view.model = model
        let image = try #require(model.previewImage)
        model.applyPreset("paper_a4")
        let a4 = view.previewLayout(for: image)
        #expect(a4.paper == a4.page)
        model.applyPreset("paper_a5")
        let a5 = view.previewLayout(for: image)
        #expect(a5.paper == a4.paper)
        #expect(abs(a5.page.width / a4.page.width - 148.0 / 210) < 0.0001)
        #expect(abs(a5.page.height / a4.page.height - 210.0 / 297) < 0.0001)
        #expect(a5.page.midX == a4.page.midX && a5.page.midY == a4.page.midY)
        model.applyPreset("doc_40x50")
        #expect(view.previewLayout(for: image).page.width < a5.page.width)
        model.zoomToOutput = true
        #expect(view.previewLayout(for: image).page.height == a4.page.height)
    }

    @Test
    func testSheetPositionsInPreviewAndPrint() async throws {
        let model = EditorModel()
        model.installImage(sample())
        model.applyPreset("doc_40x50")
        let view = BlurImageView(frame: CGRect(x: 0, y: 0, width: 800, height: 700))
        view.model = model
        let image = try #require(model.previewImage)
        #expect(model.sheetPosition == .center)
        for position in SheetPosition.allCases {
            model.sheetPosition = position
            let layout = view.previewLayout(for: image)
            let col = CGFloat(position.rawValue % 3) / 2
            let row = CGFloat(position.rawValue / 3) / 2
            #expect(abs(layout.page.minX - layout.paper.minX - col * (layout.paper.width - layout.page.width)) < 0.001)
            #expect(abs(layout.paper.maxY - layout.page.maxY - row * (layout.paper.height - layout.page.height)) < 0.001)

            let area = CGSize(width: 550, height: 790)
            let result = try await model.printData(printableSize: area)
            let data = try #require(result)
            let provider = try #require(CGDataProvider(data: data as CFData))
            let pdf = try #require(CGPDFDocument(provider))
            let page = try #require(pdf.page(at: 1))
            #expect(page.getBoxRect(.mediaBox).size == area)
            let x = 20 / 25.4 * 72, y = 25 / 25.4 * 72
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -x - col * (area.width - 2*x), y: -y - (1-row) * (area.height - 2*y))
            context.drawPDFPage(page)
            let pixel = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            #expect(pixel[0] > 220)
            #expect(pixel[1] < 60 && pixel[2] < 60)
        }
    }

    @Test
    func testA4ImportPrintsAtA4AndRespectsExplicitPhotoSize() async throws {
        let context = try #require(CGContext(data: nil, width: 736, height: 1040,
                                             bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let input = ImportedImage(image: image, preview: image, url: URL(fileURLWithPath: "sheet.jpg"))
        let model = EditorModel()
        model.installImage(input)
        #expect(model.width == 210 && model.height == 297 && model.resizeMode == .fit)
        #expect(model.outputPixelSize == CGSize(width: 2480, height: 3508))
        let rendered = try await model.printData()
        let data = try #require(rendered)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let pdf = try #require(CGPDFDocument(provider))
        let page = try #require(pdf.page(at: 1)).getBoxRect(.mediaBox)
        #expect(abs(page.width - 210 / 25.4 * 72) < 0.01)
        #expect(abs(page.height - 297 / 25.4 * 72) < 0.01)

        model.applyPreset("doc_40x50")
        model.installImage(input)
        #expect(model.width == 40 && model.height == 50)
        model.customCanvas = true
        model.canvasWidth = 30
        model.canvasHeight = 30
        #expect(model.photoFrameRatio.height == 1)
        #expect(model.photoFrameRatio.width < 1)
    }

    @Test
    func testFillAndFitGeometryMatchesExpectedCropAndMargins() {
        let page = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect((PrintGeometry.imageRect(source: CGSize(width: 200, height: 100), page: page, mode: .fill)) == (CGRect(x: -50, y: 0, width: 200, height: 100)))
        #expect((PrintGeometry.imageRect(source: CGSize(width: 200, height: 100), page: page, mode: .fit)) == (CGRect(x: 0, y: 25, width: 100, height: 50)))
    }

    @Test
    func testLatestPhotoImportWinsEvenWhenFirstCompletesLast() async throws {
        let model = EditorModel()
        model.loadImage(from: provider("old.png", delay: 0.2), isPaste: true)
        model.loadImage(from: provider("new.png", delay: 0.01), isPaste: true)
        try await waitUntil { !model.isImporting }
        #expect((model.sourceURL?.lastPathComponent) == ("new.png"))
        try await Task.sleep(for: .milliseconds(500))
        #expect((model.sourceURL?.lastPathComponent) == ("new.png"))
    }

    @Test
    func testMosaicImportOrderAndClearInvalidation() async throws {
        let model = MosaicModel()
        model.loadImages(from: [provider("first.png", delay: 0.1), provider("second.png", delay: 0.01)])
        try await waitUntil { model.pendingImports == 0 }
        #expect((model.items.map { $0.sourceURL.lastPathComponent }) == (["first.png", "second.png"]))
        model.loadImages(from: [provider("cancelled.png", delay: 0.2)])
        model.removeAll()
        model.loadImages(from: [provider("retained.png", delay: 0.01)])
        try await waitUntil { model.pendingImports == 0 }
        try await Task.sleep(for: .milliseconds(400))
        #expect((model.items.map { $0.sourceURL.lastPathComponent }) == (["retained.png"]))
    }

    @Test
    func testFileLoaderRejectsNetworkURLsBeforeReading() {
        #expect(throws: (any Error).self) { try ImageLimits.readFile(URL(string: "https://127.0.0.1/private.png")!) }
    }

    @Test
    func testBlurExportAndResetRestoreOriginalPixels() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 40, y: 0, width: 40, height: 40))
        let image = context.makeImage()!
        let model = EditorModel()
        model.installImage(ImportedImage(image: image, preview: image, url: directory.appendingPathComponent("source.png")))
        model.exportFormat = .png
        let original = directory.appendingPathComponent("original.png")
        let blurred = directory.appendingPathComponent("blurred.png")
        let reset = directory.appendingPathComponent("reset.png")
        try await model.export(to: original)
        model.brushLevel = 10
        // Cross the replay batch boundary as well as changing visible pixels.
        for _ in 0..<33 { model.applyBlur(at: CGPoint(x: 0.5, y: 0.5)) }
        try await model.export(to: blurred)
        #expect(try Data(contentsOf: blurred) != Data(contentsOf: original))
        model.resetBlur()
        try await waitUntil { !model.isRebuildingPreview }
        try await model.export(to: reset)
        #expect(try Data(contentsOf: reset) == Data(contentsOf: original))
    }

    @Test
    func testSelectionDoesNotChangeExportStacking() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = MosaicModel()
        model.layoutMode = .free
        model.exportFormat = .png
        model.dpi = 72
        try model.appendImage(sample("red.png"))
        try model.appendImage(sample("blue.png", color: CGColor(red: 0, green: 0, blue: 1, alpha: 1)))
        model.items[1].frameMM = model.items[0].frameMM
        model.selectedItemID = model.items[0].id
        let first = directory.appendingPathComponent("first.png")
        try await model.export(to: first)
        model.selectedItemID = model.items[1].id
        let second = directory.appendingPathComponent("second.png")
        try await model.export(to: second)
        #expect(try Data(contentsOf: first) == Data(contentsOf: second))
    }
}
