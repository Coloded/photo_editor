import AppKit
import PDFKit

enum SheetPosition: Int, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    // AppKit and PDF coordinates start at the bottom left.
    func place(_ size: CGSize, in area: CGRect) -> CGRect {
        let x = CGFloat(rawValue % 3) / 2
        let y = CGFloat(2 - rawValue / 3) / 2
        return CGRect(x: area.minX + (area.width - size.width) * x,
                      y: area.minY + (area.height - size.height) * y,
                      width: size.width, height: size.height)
    }
}

enum PrintSupport {
    static func page(size: CGSize, draw: (CGContext) -> Void) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw ExportError.renderFailed
        }
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    static func portraitPaperSize(for size: CGSize) -> CGSize {
        let short = min(size.width, size.height), long = max(size.width, size.height)
        let a4 = CGSize(width: 210 / 25.4 * 72, height: 297 / 25.4 * 72)
        return short <= a4.width + 0.01 && long <= a4.height + 0.01
            ? a4 : CGSize(width: short, height: long)
    }

    @MainActor
    static func printInfo(for size: CGSize) throws -> NSPrintInfo {
        let landscape = size.width > size.height
        guard let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { throw ExportError.renderFailed }
        info.paperSize = portraitPaperSize(for: size)
        info.orientation = landscape ? .landscape : .portrait
        info.scalingFactor = 1
        let printable = info.imageablePageBounds
        if !printable.isEmpty {
            info.leftMargin = max(0, printable.minX)
            info.bottomMargin = max(0, printable.minY)
            info.rightMargin = max(0, info.paperSize.width - printable.maxX)
            info.topMargin = max(0, info.paperSize.height - printable.maxY)
        }
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        return info
    }

    @MainActor
    static func showDialog(data: Data, title: String, printSettings: NSPrintInfo? = nil) throws {
        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else {
            throw ExportError.renderFailed
        }
        let size = page.bounds(for: .mediaBox).size
        let info = try printSettings ?? printInfo(for: size)
        guard let operation = document.printOperation(for: info, scalingMode: .pageScaleDownToFit,
                                                       autoRotate: false) else {
            throw ExportError.renderFailed
        }
        operation.jobTitle = title
        operation.showsPrintPanel = true
        operation.run()
    }
}
