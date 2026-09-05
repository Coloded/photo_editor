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
