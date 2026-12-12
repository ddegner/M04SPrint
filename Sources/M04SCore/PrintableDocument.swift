import CoreGraphics
import CoreImage
import Foundation
import ImageIO

public struct PrintableDocument: Sendable {
    public enum Kind: Sendable {
        case pdf
        case image
    }

    public let url: URL
    public let kind: Kind
    public let pageCount: Int

    public init(url: URL, kind: Kind) throws {
        self.url = url
        self.kind = kind
        switch kind {
        case .pdf:
            guard let pdf = CGPDFDocument(url as CFURL), pdf.isUnlocked, pdf.numberOfPages > 0 else {
                throw PrintFailure.invalidDocument
            }
            pageCount = pdf.numberOfPages
        case .image:
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(image) > 0 else {
                throw PrintFailure.invalidDocument
            }
            pageCount = 1
        }
    }

    public func render(page index: Int, settings: PrintSettings) throws -> RasterPage {
        try Task.checkCancellation()
        guard (1...pageCount).contains(index) else { throw PrintFailure.invalidDocument }
        switch kind {
        case .pdf:
            let artwork = try PDFArtwork(url: url, index: index)
            return try render(size: artwork.bounds.size, settings: settings) { context, target in
                context.translateBy(x: target.minX, y: target.minY)
                context.scaleBy(x: target.width / artwork.bounds.width, y: target.height / artwork.bounds.height)
                artwork.draw(in: context)
            }
        case .image:
            guard let image = orientedThumbnail() else { throw PrintFailure.invalidDocument }
            let size = CGSize(width: image.width, height: image.height)
            return try render(size: size, settings: settings) { context, target in
                context.draw(image, in: target)
            }
        }
    }

    /// A submitted Mac PDF already includes the host app's page layout. Auto length fits its visible content across the roll.
    public func renderRollPDF(page index: Int, settings: PrintSettings, paperLengthMM: Double? = nil,
                              isCanceled: () -> Bool = { false }) throws -> RasterPage {
        guard case .pdf = kind, (1...pageCount).contains(index) else { throw PrintFailure.invalidDocument }
        try Task.checkCancellation()
        if isCanceled() { throw CancellationError() }
        let artwork = try PDFArtwork(url: url, index: index)
        guard let layout = try artwork.rollLayout(settings: settings, paperLengthMM: paperLengthMM,
                                                  isCanceled: isCanceled) else { return try Self.blankPage(settings) }
        let context = try artwork.rollCanvas(layout: layout, rows: 0..<layout.height)
        guard let pixels = context.data else { throw PrintFailure.invalidRaster }
        return try withExtendedLifetime(context) {
            let gray = Data(bytesNoCopy: pixels, count: layout.width * layout.height, deallocator: .none)
            return try Rasterizer.pack(gray: gray, height: layout.height, settings: settings, isCanceled: isCanceled)
        }
    }

    /// Render the roll in strips so the mobile Share action only keeps the packed page and a few grayscale rows.
    public func renderBandedRoll(page index: Int, settings: PrintSettings,
                                 paperLengthMM: Double? = nil) throws -> RasterPage {
        guard (1...pageCount).contains(index) else { throw PrintFailure.invalidDocument }
        try Task.checkCancellation()
        switch kind {
        case .pdf:
            let artwork = try PDFArtwork(url: url, index: index)
            guard let layout = try artwork.rollLayout(settings: settings, paperLengthMM: paperLengthMM,
                                                      isCanceled: { false }) else { return try Self.blankPage(settings) }
            return try Rasterizer.packBands(height: layout.height, settings: settings) { rows in
                let canvas = try artwork.rollCanvas(layout: layout, rows: rows)
                return try Self.samples(in: canvas, width: layout.width, rows: rows.count)
            }
        case .image:
            guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
                    ?? orientedThumbnail().map(CIImage.init(cgImage:)) else {
                throw PrintFailure.invalidDocument
            }
            let layout = try RollLayout(bounds: image.extent, settings: settings, paperLengthMM: paperLengthMM)
            let fitted = image.transformed(by: layout.transform(bottom: 0))
            let visible = fitted.composited(over: CIImage(color: CIColor(red: 1, green: 1, blue: 1)))
            let imageContext = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
            return try Rasterizer.packBands(height: layout.height, settings: settings) { rows in
                let region = CGRect(x: 0, y: layout.height - rows.upperBound, width: layout.width, height: rows.count)
                guard let strip = imageContext.createCGImage(visible, from: region) else {
                    throw PrintFailure.invalidRaster
                }
                let canvas = try PDFArtwork.canvas(width: layout.width, height: rows.count)
                canvas.draw(strip, in: CGRect(origin: .zero, size: region.size))
                return try Self.samples(in: canvas, width: layout.width, rows: rows.count)
            }
        }
    }

    private func orientedThumbnail() -> CGImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: RollWidth.maximumRows
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func samples(in context: CGContext, width: Int, rows: Int) throws -> Data {
        guard let pixels = context.data else { throw PrintFailure.invalidRaster }
        return Data(bytes: pixels, count: width * rows)
    }

    private static func blankPage(_ settings: PrintSettings) throws -> RasterPage {
        try RasterPage(width: settings.roll.dots, height: 1, bits: Data(repeating: 0, count: settings.roll.rowBytes))
    }

    private func render(size: CGSize, settings: PrintSettings,
                        draw: (CGContext, CGRect) -> Void) throws -> RasterPage {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw PrintFailure.invalidDocument
        }
        let width = settings.roll.dots
        let scale = min(Double(width) / size.width, Double(RollWidth.maximumRows) / size.height)
        let scaledWidth = max(1, size.width * scale)
        let scaledHeight = max(1, size.height * scale)
        let rows = min(RollWidth.maximumRows, Int(ceil(scaledHeight)))
        let context = try PDFArtwork.canvas(width: width, height: rows)
        draw(context, CGRect(x: (Double(width) - scaledWidth) / 2, y: (Double(rows) - scaledHeight) / 2,
                             width: scaledWidth, height: scaledHeight))
        let gray = try Self.samples(in: context, width: width, rows: rows)
        return try Rasterizer.pack(gray: gray, height: rows, settings: settings)
    }
}

private struct RollLayout {
    let width: Int
    let height: Int
    private let bounds: CGRect
    private let scale: Double

    init(bounds: CGRect, settings: PrintSettings, paperLengthMM: Double?, preservePaperScale: Bool = false) throws {
        guard bounds.isFiniteForPrinting else { throw PrintFailure.invalidDocument }
        width = settings.roll.dots
        self.bounds = bounds
        let rowCount: Double
        if let paperLengthMM {
            guard paperLengthMM.isFinite, paperLengthMM > 0 else { throw PrintFailure.invalidRaster }
            rowCount = (paperLengthMM * Double(RollWidth.dpi) / 25.4).rounded(.down)
            let paperWidth = Double(settings.roll.rawValue) * 72 / 25.4
            let paperHeight = paperLengthMM * 72 / 25.4
            let atPaperSize = preservePaperScale && abs(bounds.width - paperWidth) < 1 && abs(bounds.height - paperHeight) < 1
            scale = atPaperSize ? Double(RollWidth.dpi) / 72 : min(Double(width) / bounds.width, rowCount / bounds.height)
        } else {
            scale = Double(width) / bounds.width
            rowCount = ceil(bounds.height * scale)
        }
        guard rowCount.isFinite, rowCount >= 1, rowCount <= Double(RasterPage.maximumRows) else {
            throw PrintFailure.rollPageTooLong
        }
        guard scale.isFinite, scale > 0 else { throw PrintFailure.invalidRaster }
        height = Int(rowCount)
    }

    func transform(bottom: Int) -> CGAffineTransform {
        let x = (Double(width) - bounds.width * scale) / 2 - bounds.minX * scale
        let y = (Double(height) - bounds.height * scale) / 2 - bounds.minY * scale - Double(bottom)
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x, ty: y)
    }
}

private extension CGRect {
    var isFiniteForPrinting: Bool {
        minX.isFinite && minY.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
    }
}

private struct PDFArtwork {
    private let document: CGPDFDocument
    let page: CGPDFPage
    let bounds: CGRect

    init(url: URL, index: Int) throws {
        guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: index) else {
            throw PrintFailure.invalidDocument
        }
        self.document = document
        self.page = page
        let box = page.getBoxRect(.cropBox)
        let rotated = !page.rotationAngle.isMultiple(of: 180)
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            throw PrintFailure.invalidDocument
        }
        bounds = CGRect(origin: .zero, size: size)
    }

    func draw(in context: CGContext) {
        context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        withExtendedLifetime(document) { context.drawPDFPage(page) }
    }

    func rollLayout(settings: PrintSettings, paperLengthMM: Double?, isCanceled: () -> Bool) throws -> RollLayout? {
        let region: CGRect
        if paperLengthMM != nil {
            region = bounds
        } else {
            guard let content = try contentBounds(isCanceled: isCanceled) else { return nil }
            region = content
        }
        return try RollLayout(bounds: region, settings: settings, paperLengthMM: paperLengthMM, preservePaperScale: true)
    }

    func rollCanvas(layout: RollLayout, rows: Range<Int>) throws -> CGContext {
        let context = try Self.canvas(width: layout.width, height: rows.count)
        context.concatenate(layout.transform(bottom: layout.height - rows.upperBound))
        draw(in: context)
        return context
    }

    func contentBounds(isCanceled: () -> Bool) throws -> CGRect? {
        // Inspect the laid-out PDF at reduced resolution to estimate its outside white margins.
        let longestSide = max(bounds.width, bounds.height)
        let width = max(1, Int(ceil(2048 * (bounds.width / longestSide))))
        let height = max(1, Int(ceil(2048 * (bounds.height / longestSide))))
        let context = try Self.canvas(width: width, height: height)
        context.scaleBy(x: Double(width) / bounds.width, y: Double(height) / bounds.height)
        draw(in: context)
        guard let samples = context.data?.assumingMemoryBound(to: UInt8.self) else { throw PrintFailure.invalidRaster }

        return try withExtendedLifetime(context) {
            var left = width, right = -1, top = height, bottom = -1
            for row in 0..<height {
                if row.isMultiple(of: 32) {
                    try Task.checkCancellation()
                    if isCanceled() { throw CancellationError() }
                }
                for column in 0..<width where samples[row * width + column] < UInt8.max {
                    left = min(left, column)
                    right = max(right, column)
                    top = min(top, row)
                    bottom = max(bottom, row)
                }
            }
            guard right >= left else { return nil }
            let xScale = bounds.width / Double(width)
            let yScale = bounds.height / Double(height)
            let x = Double(max(0, left - 1)) * xScale
            let y = Double(max(0, height - bottom - 2)) * yScale
            let maxX = Double(min(width, right + 2)) * xScale
            let maxY = Double(min(height, height - top + 1)) * yScale
            return CGRect(x: x, y: y, width: maxX - x, height: maxY - y)
        }
    }

    static func canvas(width: Int, height: Int) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw PrintFailure.invalidRaster }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        return context
    }
}
