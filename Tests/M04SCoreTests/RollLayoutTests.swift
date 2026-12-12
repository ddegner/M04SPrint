import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import M04SCore

final class RollLayoutTests: XCTestCase {
    func testAutoLengthFitsBothEndsOfTallContentAcrossTheRoll() throws {
        try withPDF(size: CGSize(width: 612, height: 792), draw: { context in
            context.fill(CGRect(x: 250, y: 60, width: 136, height: 7))
            context.fill(CGRect(x: 250, y: 717, width: 136, height: 15))
        }) { document in
            let settings = PrintSettings()
            let page = try document.renderRollPDF(page: 1, settings: settings)
            let expected = Double(settings.roll.dots) * 672 / 136
            XCTAssertEqual(page.width, settings.roll.dots)
            XCTAssertEqual(Double(page.height), expected, accuracy: 100)
            XCTAssertGreaterThan(page.height, RollWidth.maximumRows)
            let firstMark = try XCTUnwrap(page.bits.firstIndex(where: { $0 != 0 })) / page.rowBytes
            let lastMark = try XCTUnwrap(page.bits.lastIndex(where: { $0 != 0 })) / page.rowBytes
            XCTAssertLessThan(firstMark, 25)
            XCTAssertGreaterThan(lastMark, page.height - 25)
            XCTAssertEqual(try document.renderBandedRoll(page: 1, settings: settings), page)

            let fixed = try document.renderRollPDF(page: 1, settings: settings, paperLengthMM: 100)
            XCTAssertEqual(fixed.height, 1181)
            XCTAssertEqual(fixed.width, settings.roll.dots)
        }
    }

    func testBandBoundariesPreserveDitheringAndContrast() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        settings.rendering = .photo
        settings.autoContrast = true
        settings.localContrast = true
        let width = settings.roll.dots
        let height = 1030
        var gray = Data(count: width * height)
        gray.withUnsafeMutableBytes { bytes in
            let samples = bytes.bindMemory(to: UInt8.self)
            for row in 0..<height {
                for column in 0..<width {
                    samples[row * width + column] = UInt8((column / 7 + row * 3 + row / 19) % 256)
                }
            }
        }
        for dither in PhotoDither.allCases {
            settings.photoDither = dither
            let full = try Rasterizer.pack(gray: gray, height: height, settings: settings)
            let banded = try Rasterizer.packBands(height: height, settings: settings) { rows in
                gray.subdata(in: rows.lowerBound * width..<rows.upperBound * width)
            }
            XCTAssertEqual(banded, full, "\(dither.rawValue) must stay consistent across band boundaries")
        }
    }

    func testTallImageKeepsItsOrientationAndFullWidth() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "m04s-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 60, height: 480, bitsPerComponent: 8,
                                              bytesPerRow: 60, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 480))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 448, width: 30, height: 32))
        context.fill(CGRect(x: 30, y: 0, width: 30, height: 32))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        var settings = PrintSettings()
        settings.roll = .narrow
        let document = try PrintableDocument(url: url, kind: .image)
        let raster = try document.renderBandedRoll(page: 1, settings: settings)
        XCTAssertEqual(raster.width, 600)
        XCTAssertEqual(raster.height, 4800)
        XCTAssertEqual(raster.bits[8 * raster.rowBytes + 6], 0xff)
        XCTAssertEqual(raster.bits[8 * raster.rowBytes + 60], 0)
        XCTAssertEqual(raster.bits[4790 * raster.rowBytes + 6], 0)
        XCTAssertEqual(raster.bits[4790 * raster.rowBytes + 60], 0xff)
        let preview = try XCTUnwrap(raster.preview(maxDimension: 800))
        XCTAssertEqual(preview.height, 800)
        XCTAssertEqual(preview.width, 100)
        let custom = try document.renderBandedRoll(page: 1, settings: settings, paperLengthMM: 450)
        XCTAssertEqual(custom.height, 5314)
    }

    func testBlankAutoLengthDoesNotFeedAnEntirePage() throws {
        try withPDF(size: CGSize(width: 612, height: 792), draw: { _ in }) { document in
            let page = try document.renderRollPDF(page: 1, settings: PrintSettings())
            XCTAssertEqual(page.height, 1)
            XCTAssertTrue(page.bits.allSatisfy { $0 == 0 })
        }
    }

    func testWireHeightCanUseBothBytesWithoutWrapping() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        let rows = RasterPage.maximumRows
        let bits = Data(repeating: 0, count: rows * settings.roll.rowBytes)
        let page = try RasterPage(width: settings.roll.dots, height: rows, bits: bits)
        let first = try XCTUnwrap(M04SWire.packets(page: page, settings: settings, limit: 205).first)
        XCTAssertEqual(Array(first[21...22]), [0xff, 0xff])
        XCTAssertThrowsError(try RasterPage(width: page.width, height: rows + 1, bits: bits))
    }

    private func withPDF(size: CGSize, draw: (CGContext) -> Void,
                         test: (PrintableDocument) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "m04s-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var rect = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &rect, nil))
        context.beginPDFPage(nil)
        context.setFillColor(gray: 0, alpha: 1)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        try test(PrintableDocument(url: url, kind: .pdf))
    }
}
