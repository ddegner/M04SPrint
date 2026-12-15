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

    func testPhotoOrientationRotatesTheRasterAndReportsTheFittedSize() throws {
        try withLandscapePhoto { document in
            var settings = PrintSettings()
            settings.roll = .narrow
            XCTAssertEqual(document.originalPhotoOrientation, .horizontal)

            let horizontal = try document.renderBandedRoll(page: 1, settings: settings, photoOrientation: .horizontal)
            let vertical = try document.renderBandedRoll(page: 1, settings: settings, photoOrientation: .vertical)
            XCTAssertEqual(horizontal.height, 400)
            XCTAssertEqual(vertical.height, 900)
            XCTAssertEqual(horizontal.bits[10 * horizontal.rowBytes + 1], 0xff)
            XCTAssertEqual(horizontal.bits[10 * horizontal.rowBytes + 70], 0)
            XCTAssertEqual(vertical.bits[10 * vertical.rowBytes + 1], 0)
            XCTAssertEqual(vertical.bits[10 * vertical.rowBytes + 70], 0xff)

            let horizontalFit = try document.photoLayout(orientation: .horizontal, settings: settings)
            let verticalFit = try document.photoLayout(orientation: .vertical, settings: settings)
            XCTAssertEqual(horizontalFit.photoSizeMM.width, 50.8, accuracy: 0.01)
            XCTAssertEqual(verticalFit.photoSizeMM.width, 50.8, accuracy: 0.01)
            XCTAssertEqual(horizontalFit.photoSizeMM.height, horizontal.lengthMM, accuracy: 0.01)
            XCTAssertEqual(verticalFit.photoSizeMM.height, vertical.lengthMM, accuracy: 0.01)

            let horizontalFixed = try document.photoLayout(orientation: .horizontal, settings: settings, paperLengthMM: 50)
            let verticalFixed = try document.photoLayout(orientation: .vertical, settings: settings, paperLengthMM: 50)
            let fixedRaster = try document.renderBandedRoll(page: 1, settings: settings, paperLengthMM: 50,
                                                            photoOrientation: .vertical)
            XCTAssertEqual(horizontalFixed.paperLengthMM, fixedRaster.lengthMM, accuracy: 0.01)
            XCTAssertEqual(verticalFixed.paperLengthMM, fixedRaster.lengthMM, accuracy: 0.01)
            XCTAssertEqual(horizontalFixed.photoSizeMM, horizontalFit.photoSizeMM)
            XCTAssertEqual(verticalFixed.photoSizeMM.width, fixedRaster.lengthMM * 2 / 3, accuracy: 0.01)
            XCTAssertEqual(verticalFixed.photoSizeMM.height, fixedRaster.lengthMM, accuracy: 0.01)
            XCTAssertLessThan(verticalFixed.photoSizeMM.height, horizontalFixed.photoSizeMM.width)
            XCTAssertEqual(fixedRaster.bits[10 * fixedRaster.rowBytes + 57], 0xff)
            XCTAssertEqual(fixedRaster.bits[10 * fixedRaster.rowBytes + 65], 0)
        }
    }

    func testPhotoOrientationStartsFromTheExifOrientedImage() throws {
        try withLandscapePhoto(exifOrientation: .right) { document in
            var settings = PrintSettings()
            settings.roll = .narrow
            XCTAssertEqual(document.originalPhotoOrientation, .vertical)
            let original = try document.renderBandedRoll(page: 1, settings: settings)
            let vertical = try document.renderBandedRoll(page: 1, settings: settings, photoOrientation: .vertical)
            let horizontal = try document.renderBandedRoll(page: 1, settings: settings, photoOrientation: .horizontal)
            XCTAssertEqual(original, vertical)
            XCTAssertEqual(vertical.height, 900)
            XCTAssertEqual(horizontal.height, 400)
            XCTAssertEqual(vertical.bits[10 * vertical.rowBytes + 70], 0xff)
            XCTAssertEqual(horizontal.bits[390 * horizontal.rowBytes + 70], 0xff)
        }
    }

    func testMacPDFPhotoOrientationFitsAndRotatesVisibleContent() throws {
        try withPDF(size: CGSize(width: 612, height: 792), draw: { context in
            context.fill(CGRect(x: 200, y: 500, width: 40, height: 30))
            context.fill(CGRect(x: 340, y: 400, width: 40, height: 30))
        }) { document in
            var settings = PrintSettings()
            settings.roll = .narrow
            let horizontal = try document.renderRollPDF(page: 1, settings: settings, photoOrientation: .horizontal)
            let vertical = try document.renderRollPDF(page: 1, settings: settings, photoOrientation: .vertical)
            XCTAssertEqual(try document.renderRollPDF(page: 1, settings: settings), horizontal)
            XCTAssertEqual(Double(horizontal.height), 600 * 130 / 180, accuracy: 8)
            XCTAssertEqual(Double(vertical.height), 600 * 180 / 130, accuracy: 8)
            XCTAssertEqual(horizontal.bits[20 * horizontal.rowBytes + 8], 0xff)
            XCTAssertEqual(horizontal.bits[20 * horizontal.rowBytes + 67], 0)
            XCTAssertEqual(vertical.bits[20 * vertical.rowBytes + 8], 0)
            XCTAssertEqual(vertical.bits[20 * vertical.rowBytes + 67], 0xff)

            let fixed = try document.renderRollPDF(page: 1, settings: settings, paperLengthMM: 50,
                                                   photoOrientation: .vertical)
            XCTAssertEqual(fixed.height, 590)
            XCTAssertEqual(fixed.bits[20 * fixed.rowBytes + 57], 0xff)
            XCTAssertEqual(fixed.bits[20 * fixed.rowBytes + 67], 0)
        }
    }

    func testMacRasterPhotoOrientationFitsAndRotatesVisibleContent() throws {
        let width = 120
        let height = 90
        var gray = Data(repeating: 255, count: width * height)
        for row in 25..<35 {
            gray.replaceSubrange((row * width + 30)..<(row * width + 45), with: repeatElement(UInt8(0), count: 15))
        }
        for row in 55..<65 {
            gray.replaceSubrange((row * width + 75)..<(row * width + 90), with: repeatElement(UInt8(0), count: 15))
        }
        var settings = PrintSettings()
        settings.roll = .narrow
        let horizontal = try Rasterizer.photoRollPage(gray: gray, width: width, height: height,
                                                      settings: settings, orientation: .horizontal)
        let vertical = try Rasterizer.photoRollPage(gray: gray, width: width, height: height,
                                                    settings: settings, orientation: .vertical)
        XCTAssertEqual(horizontal.height, 407)
        XCTAssertEqual(vertical.height, 886)
        XCTAssertEqual(horizontal.bits[30 * horizontal.rowBytes + 8], 0xff)
        XCTAssertEqual(horizontal.bits[30 * horizontal.rowBytes + 67], 0)
        XCTAssertEqual(vertical.bits[30 * vertical.rowBytes + 8], 0)
        XCTAssertEqual(vertical.bits[30 * vertical.rowBytes + 67], 0xff)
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

    private func withLandscapePhoto(exifOrientation: CGImagePropertyOrientation = .up,
                                    test: (PrintableDocument) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "m04s-\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8,
                                              bytesPerRow: 120, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 60, width: 30, height: 20))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyOrientation: exifOrientation.rawValue] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        try test(PrintableDocument(url: url, kind: .image))
    }
}
