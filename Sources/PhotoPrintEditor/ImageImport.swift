import AppKit
import CoreImage
import ImageIO
import OSLog

enum ImageImportError: LocalizedError {
    case invalidFile, tooLarge
    var errorDescription: String? {
        switch self {
        case .invalidFile: localized("Не удалось прочитать изображение", "Could not read the image")
        case .tooLarge: localized("Изображение слишком большое (до 100 Мп и 256 МБ)", "Image is too large (up to 100 MP and 256 MB)")
        }
    }
}

enum ImageLimits {
    static let maximumBytes = 256 * 1_024 * 1_024
    static let maximumPixels = 100_000_000
    static let mosaicPixels = 250_000_000
    static let mosaicItems = 200

    static func readFile(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw ImageImportError.invalidFile }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw ImageImportError.invalidFile }
        guard let size = values.fileSize, size <= maximumBytes else { throw ImageImportError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw ImageImportError.tooLarge }
        return data
    }
}

struct ImportedImage: @unchecked Sendable {
    let image: CGImage
    let preview: CGImage
    let url: URL
}

// Decode one image at a time away from the UI, including EXIF normalization.
actor ImageDecoder {
    static let shared = ImageDecoder()
    private let context = CIContext(options: [.cacheIntermediates: false])

    func file(_ url: URL, previewSize: CGFloat) throws -> ImportedImage {
        try decode(ImageLimits.readFile(url), url: url, previewSize: previewSize)
    }

    func decode(_ data: Data, url: URL, previewSize: CGFloat) throws -> ImportedImage {
        guard data.count <= ImageLimits.maximumBytes else { throw ImageImportError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { throw ImageImportError.invalidFile }
        let pixels = width.doubleValue * height.doubleValue
        guard width.doubleValue > 0, height.doubleValue > 0, pixels.isFinite, pixels > 0, pixels <= Double(ImageLimits.maximumPixels) else { throw ImageImportError.tooLarge }
        guard let input = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ImageImportError.invalidFile }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        var image = CIImage(cgImage: input).oriented(forExifOrientation: orientation)
        image = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
        let scale = min(1, previewSize / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: .init(scaleX: scale, y: scale))
        guard let full = context.createCGImage(image, from: image.extent),
              let preview = context.createCGImage(small, from: small.extent) else { throw ImageImportError.invalidFile }
        return ImportedImage(image: full, preview: preview, url: url)
    }
}

enum AppLog {
    static let operations = Logger(subsystem: "local.photoprint.editor", category: "operations")
    static func failure(_ operation: String, _ error: Error) {
        operations.error("\(operation, privacy: .public): \(String(describing: error), privacy: .private)")
    }
}
