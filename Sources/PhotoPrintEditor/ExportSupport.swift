import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

enum PrintDimensions {
    static func pixels(widthInches: Double, heightInches: Double, dpi: Int,
                       maximumSide: Double = 30_000, maximumPixels: Double = 200_000_000) -> CGSize? {
        guard widthInches.isFinite, heightInches.isFinite,
              widthInches > 0, heightInches > 0, (72...600).contains(dpi) else { return nil }
        let width = max(1, (widthInches * Double(dpi)).rounded())
        let height = max(1, (heightInches * Double(dpi)).rounded())
        guard width.isFinite, height.isFinite, width <= maximumSide, height <= maximumSide,
              width * height <= maximumPixels else { return nil }
        return CGSize(width: width, height: height)
    }
}

enum AtomicFileWriter {
    static func write(to destination: URL, body: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".photo-editor-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let temporary = directory.appendingPathComponent("output").appendingPathExtension(destination.pathExtension)
        try body(temporary)
        let attributes = try manager.attributesOfItem(atPath: temporary.path)
        guard (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw ExportError.writeFailed }
        let permissions = (try? manager.attributesOfItem(atPath: destination.path)[.posixPermissions]) ?? 0o600
        try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
        // Both paths are on the same volume. rename replaces the destination only
        // after the encoder has successfully closed the complete temporary file.
        guard rename(temporary.path, destination.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}

enum RasterWriter {
    static func write(_ image: CGImage, to url: URL, type: UTType, dpi: Int, quality: Double?) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw ExportError.unsupportedFormat }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.writeFailed }
    }
}

// Shared geometry for the editing canvas and the exported image.
enum PrintGeometry {
    static func imageRect(source: CGSize, page: CGRect, mode: ResizeMode) -> CGRect {
        let sx = page.width / source.width, sy = page.height / source.height
        let scale = mode == .fill ? max(sx, sy) : min(sx, sy)
        let width = source.width * scale, height = source.height * scale
        return CGRect(x: page.midX - width / 2, y: page.midY - height / 2, width: width, height: height)
    }
}
