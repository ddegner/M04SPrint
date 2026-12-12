import CoreGraphics
import Foundation
import XCTest
@testable import M04SCore

final class PrintEngineTests: XCTestCase {
    func testProvenFrameAndFeedStayInOneRasterStream() throws {
        let rows = 96
        let settings = PrintSettings()
        let raster = Data(repeating: 0xa5, count: rows * settings.roll.rowBytes)
        let page = try RasterPage(width: 1232, height: rows, bits: raster)
        let packets = try M04SWire.packets(page: page, settings: settings, limit: 244)
        XCTAssertTrue(packets.allSatisfy { $0.count <= 205 })
        XCTAssertEqual(packets.last, Data(Array(repeating: 0xa5, count: 8) + [0x1b, 0x64, 2, 0x1b, 0x64, 2]))
        let stream = packets.reduce(into: Data()) { $0.append($1) }
        XCTAssertEqual(Data(stream.prefix(23)), Data([
            0x1f, 0x11, 0x02, 0x04, 0x1f, 0x11, 0x37, 0x96, 0x1f, 0x11, 0x0b,
            0x1f, 0x11, 0x35, 0, 0x1d, 0x76, 0x30, 0, 154, 0, 96, 0
        ]))
        XCTAssertEqual(Data(stream.dropFirst(23).dropLast(6)), raster)
    }

    func testCompressedRasterFramesFullAndPartialBlocks() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        let raster = Data(repeating: 0xa5, count: 55 * settings.roll.rowBytes)
        let page = try RasterPage(width: settings.roll.dots, height: 55, bits: raster)
        let packets = try M04SWire.packets(page: page, settings: settings, limit: 29, supportsCompression: true)
        let stream = packets.reduce(into: Data()) { $0.append($1) }

        XCTAssertTrue(packets.allSatisfy { $0.count <= 29 })
        XCTAssertEqual(Array(stream[11..<23]), [0x1f, 0x11, 0x35, 1, 0x1d, 0x76, 0x30, 0, 75, 0, 55, 0])
        // The first block has one literal and a 4095-byte match. The last has a 28-byte match.
        let fullBlock: [UInt8] = [24, 0, 0, 0x12, 0xa5, 0x20] + Array(repeating: 0, count: 15)
            + [237, 0, 0, 0x11, 0, 0]
        let partialBlock: [UInt8] = [8, 0, 0, 0x12, 0xa5, 0x3a, 0, 0, 0x11, 0, 0]
        XCTAssertEqual(Array(stream.dropFirst(23).dropLast(6)), fullBlock + partialBlock)
        XCTAssertEqual(packets.last?.suffix(6), Data([0x1b, 0x64, 2, 0x1b, 0x64, 2]))
    }

    func testIncompressibleRasterKeepsTheRawFrame() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        let raster = Data((0..<settings.roll.rowBytes).map { UInt8($0) })
        let page = try RasterPage(width: settings.roll.dots, height: 1, bits: raster)
        XCTAssertEqual(
            try M04SWire.packets(page: page, settings: settings, limit: 244, supportsCompression: true),
            try M04SWire.packets(page: page, settings: settings, limit: 244)
        )
    }

    func testPackPolarityAlignmentAndOptionalTrim() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        settings.trimTrailingBlank = true
        var gray = Data(repeating: 255, count: 604 * 3)
        gray[2] = 0
        gray[9] = 0
        gray[10] = 0
        let page = try Rasterizer.laidOutPage(gray: gray, width: 604, height: 3, settings: settings)
        XCTAssertEqual(page.height, 1)
        XCTAssertEqual(Array(page.bits.prefix(2)), [0x81, 0x80])
        XCTAssertEqual(page.bits.count, 75)
    }

    func testPDFPageOrderAndOrientation() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var bounds = CGRect(x: 0, y: 0, width: 36, height: 72)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 60, width: 36, height: 12))
        context.endPDFPage()
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()

        let document = try PrintableDocument(url: url, kind: .pdf)
        var settings = PrintSettings()
        settings.roll = .narrow
        let page = try document.render(page: 1, settings: settings)
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertEqual(page.height, 1200)
        let markedRows = (0..<page.height).filter { row in
            page.bits[row * page.rowBytes + page.rowBytes / 2] != 0
        }
        XCTAssertEqual(markedRows.first, 0)
        XCTAssertEqual(markedRows.last, 199)
        XCTAssertTrue(try document.render(page: 2, settings: settings).bits.allSatisfy { $0 == 0 })
    }

    func testPreviewHasOpaqueMarksInTheSamePositionsAsTheRaster() throws {
        let width = RollWidth.narrow.dots
        var bits = Data(repeating: 0, count: 2 * width / 8)
        bits[0] = 0x81
        bits[bits.count - 1] = 0x01
        let raster = try RasterPage(width: width, height: 2, bits: bits)
        let image = try XCTUnwrap(raster.preview())
        let pixels = try XCTUnwrap(image.dataProvider?.data) as Data

        func pixel(row: Int, column: Int) -> [UInt8] {
            let offset = row * image.bytesPerRow + column * 4
            return Array(pixels[offset..<(offset + 4)])
        }

        XCTAssertEqual(pixel(row: 0, column: 0), [0, 0, 0, 255])
        XCTAssertEqual(pixel(row: 0, column: 7), [0, 0, 0, 255])
        XCTAssertEqual(pixel(row: 0, column: 1), [255, 255, 255, 255])
        XCTAssertEqual(pixel(row: 1, column: width - 1), [0, 0, 0, 255])
    }

    func testExistingPhotoSettingsDecodeWithNeutralDefaults() throws {
        let data = Data("""
        {
          "printer": {"id": "E7430CC4-E2BE-4273-A0B4-359BB1F649E4", "name": "M04S"},
          "settings": {
            "roll": 80, "darkness": "Light", "rendering": "Photo",
            "trimTrailingBlank": true, "feed": "Short"
          }
        }
        """.utf8)
        var configuration = try JSONDecoder().decode(PrinterConfiguration.self, from: data)
        XCTAssertEqual(configuration.printer?.name, "M04S")
        XCTAssertEqual(configuration.settings.roll, .medium)
        XCTAssertEqual(configuration.settings.darkness, .light)
        XCTAssertEqual(configuration.settings.rendering, .photo)
        XCTAssertEqual(configuration.settings.photoDither, .floydSteinberg)
        XCTAssertEqual(configuration.settings.photoTone, .standard)
        XCTAssertFalse(configuration.settings.autoContrast)
        XCTAssertFalse(configuration.settings.localContrast)
        XCTAssertTrue(configuration.settings.trimTrailingBlank)
        XCTAssertEqual(configuration.settings.feed, .short)

        configuration.settings.photoDither = .atkinson
        configuration.settings.photoTone = .lifted
        configuration.settings.autoContrast = true
        configuration.settings.localContrast = true
        let saved = try JSONEncoder().encode(configuration)
        XCTAssertEqual(try JSONDecoder().decode(PrinterConfiguration.self, from: saved), configuration)
    }

    func testPhotoDiffusionAlternatesDirectionAndSupportsAtkinson() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        settings.rendering = .photo
        let width = settings.roll.dots
        var gray = Data(repeating: 255, count: width * 2)
        gray[width + 10] = 100
        gray[width + 11] = 100

        let floyd = try Rasterizer.laidOutPage(gray: gray, width: width, height: 2, settings: settings)
        // On the second row the right-hand dot is visited first.
        XCTAssertEqual(floyd.bits[floyd.rowBytes + 1], 0x10)
        settings.photoDither = .atkinson
        let atkinson = try Rasterizer.laidOutPage(gray: gray, width: width, height: 2, settings: settings)
        XCTAssertEqual(atkinson.bits[atkinson.rowBytes + 1], 0x30)
    }

    func testBlueNoisePreservesCoverageAcrossASwatch() throws {
        var settings = PrintSettings()
        settings.rendering = .photo
        settings.photoDither = .blueNoise
        let side = BlueNoise.side
        let tilePixels = side * side
        let width = settings.roll.dots

        for sample: UInt8 in [0, 12, 64, 128, 192, 243, 255] {
            let gray = Data(repeating: sample, count: width * side)
            let page = try Rasterizer.laidOutPage(gray: gray, width: width, height: side, settings: settings)
            var blackDots = 0
            for row in 0..<side {
                let offset = row * page.rowBytes
                for byte in page.bits[offset..<(offset + side / 8)] {
                    blackDots += byte.nonzeroBitCount
                }
            }
            let expected = Int((Double(tilePixels) * Double(255 - sample) / 255).rounded())
            XCTAssertEqual(blackDots, expected, "Gray sample \(sample)")
        }
    }

    func testMidtoneLiftLightensPhotoDotsAndPreservesTextThreshold() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        settings.rendering = .photo
        let width = settings.roll.dots
        let gray = Data(repeating: 124, count: width * 24)

        let standard = try Rasterizer.laidOutPage(gray: gray, width: width, height: 24, settings: settings)
        settings.photoTone = .lifted
        let lifted = try Rasterizer.laidOutPage(gray: gray, width: width, height: 24, settings: settings)
        XCTAssertLessThan(lifted.bits.reduce(0) { $0 + $1.nonzeroBitCount },
                          standard.bits.reduce(0) { $0 + $1.nonzeroBitCount })

        settings.rendering = .text
        let text = try Rasterizer.laidOutPage(gray: gray, width: width, height: 24, settings: settings)
        XCTAssertTrue(text.bits.allSatisfy { $0 == 0xff })
    }

    func testRollCalibrationFollowsDarknessAndUsesTheMeasuredRollAndDither() throws {
        var settings = PrintSettings()
        settings.rendering = .photo
        settings.photoDither = .blueNoise
        settings.photoTone = .calibrated110mm
        let height = BlueNoise.side
        let width = settings.roll.dots
        let darkGray = Data(repeating: 26, count: width * height)

        func blackDots(_ settings: PrintSettings) throws -> Int {
            let page = try Rasterizer.laidOutPage(gray: darkGray, width: width, height: height, settings: settings)
            return page.bits.reduce(0) { $0 + $1.nonzeroBitCount }
        }

        let normal = try blackDots(settings)
        settings.darkness = .light
        let light = try blackDots(settings)
        let curve = PhotoToneCurve.samples(for: settings)
        XCTAssertEqual(curve.first, 0)
        XCTAssertEqual(curve.last, 255)
        XCTAssertTrue(zip(curve, curve.dropFirst()).allSatisfy { $0.0 <= $0.1 })
        XCTAssertLessThan(normal, light)
        XCTAssertGreaterThan(light, 0)

        settings.roll = .medium
        let standard = (0...255).map { Double($0) }
        XCTAssertEqual(settings.effectivePhotoTone, .standard)
        XCTAssertEqual(PhotoToneCurve.samples(for: settings), standard)
        settings.roll = .wide
        settings.photoDither = .atkinson
        XCTAssertEqual(PhotoToneCurve.samples(for: settings), standard)
        settings.photoDither = .floydSteinberg
        XCTAssertEqual(PhotoToneCurve.samples(for: settings), curve)
        settings.rendering = .text
        XCTAssertEqual(PhotoToneCurve.samples(for: settings), standard)
    }

    func testFullSizePhotoHasNoAddedRowsAtBluetoothPacketBoundaries() throws {
        var settings = PrintSettings()
        settings.rendering = .photo
        let width = settings.roll.dots
        let height = 1643
        var gray = Data(repeating: 255, count: width * height)
        for start in stride(from: 0, to: gray.count, by: width) {
            gray.replaceSubrange(start..<(start + 16), with: repeatElement(UInt8(0), count: 16))
        }
        let raster = try Rasterizer.laidOutPage(gray: gray, width: width, height: height, settings: settings)
        let firstGap = stride(from: 0, to: raster.bits.count, by: raster.rowBytes).first { offset in
            raster.bits[offset] != 0xff || raster.bits[offset + 1] != 0xff
        }
        XCTAssertNil(firstGap.map { $0 / raster.rowBytes }, "The solid calibration bar must mark every row.")
        let packets = try M04SWire.packets(page: raster, settings: settings, limit: 244)
        let stream = packets.reduce(into: Data()) { $0.append($1) }
        XCTAssertEqual(Array(stream[21...22]), [0x6b, 0x06])
        XCTAssertEqual(Data(stream.dropFirst(23).dropLast(6)), raster.bits)
    }

    func testStatusDoesNotTreatUnrecognizedNotificationsAsCompletion() {
        XCTAssertEqual(M04SEvent(status: Data([0x1a, 0x06, 0x88])), .paperPresent(false))
        XCTAssertEqual(M04SEvent(status: Data([0x1a, 0x05, 0x98])), .coverClosed(true))
        XCTAssertEqual(M04SEvent(status: Data([0x1a, 0x0f, 0x0c])), .end)
        XCTAssertEqual(M04SEvent(status: Data([0x1a, 0x08]) + Data("Q016XXXXXXXXXXX".utf8)), .hardwareRevision("Q016"))
        XCTAssertNil(M04SEvent(status: Data([0x1a, 0x08]) + Data("Q01".utf8)))
        XCTAssertNil(M04SEvent(status: Data([0x1a, 0x08]) + Data("Qf16".utf8)))
        XCTAssertNil(M04SEvent(status: Data([0x02, 0xf4, 0x00])))
        XCTAssertNil(M04SEvent(status: Data([0x1a, 0x0f, 0x0b])))
    }
}
