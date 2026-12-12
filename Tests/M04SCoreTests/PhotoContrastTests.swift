import Foundation
import XCTest
@testable import M04SCore

final class PhotoContrastTests: XCTestCase {
    func testAutoContrastIgnoresWhiteMarginsAndIsolatedTonalOutliers() throws {
        var settings = PrintSettings()
        settings.rendering = .photo
        settings.autoContrast = true
        let tones: [UInt8] = [64, 96, 128, 160, 192]
        let gray = Data([1] + tones.flatMap { Array(repeating: $0, count: 32) } + [254])
        let padded = gray + Data(repeating: 255, count: 300)
        let result = try PhotoContrast.apply(to: padded, width: padded.count, height: 1, settings: settings)

        let expected: [UInt8] = [0, 64, 128, 191, 255]
        XCTAssertEqual(Data(result.prefix(gray.count)),
                       Data([0] + expected.flatMap { Array(repeating: $0, count: 32) } + [255]))
        XCTAssertTrue(result.dropFirst(gray.count).allSatisfy { $0 == 255 })
        let flat = Data(repeating: 118, count: 40)
        XCTAssertEqual(try PhotoContrast.apply(to: flat, width: 20, height: 2, settings: settings), flat)
    }

    func testLocalContrastEmphasizesAnEdgeAndPreservesFlatAreas() throws {
        var settings = PrintSettings()
        settings.rendering = .photo
        settings.localContrast = true
        let gray = Data(repeating: 100, count: 12) + Data(repeating: 150, count: 12)
        let horizontal = try PhotoContrast.apply(to: gray, width: gray.count, height: 1, settings: settings)

        XCTAssertEqual(horizontal[0], 100)
        XCTAssertLessThan(horizontal[11], 100)
        XCTAssertGreaterThan(horizontal[12], 150)
        XCTAssertEqual(horizontal[23], 150)

        let vertical = try PhotoContrast.apply(to: gray, width: 1, height: gray.count, settings: settings)
        XCTAssertEqual(vertical, horizontal)
    }

    func testContrastOptionsAffectThePhotoRasterAndKeepTextThreshold() throws {
        var settings = PrintSettings()
        settings.roll = .narrow
        let width = settings.roll.dots
        let row = Data(repeating: 110, count: width / 2) + Data(repeating: 170, count: width / 2)
        let gray = row + row

        let text = try Rasterizer.laidOutPage(gray: gray, width: width, height: 2, settings: settings)
        settings.autoContrast = true
        settings.localContrast = true
        let textWithOptions = try Rasterizer.laidOutPage(gray: gray, width: width, height: 2, settings: settings)
        XCTAssertEqual(textWithOptions, text)

        settings.rendering = .photo
        let adjustedPhoto = try Rasterizer.laidOutPage(gray: gray, width: width, height: 2, settings: settings)
        settings.autoContrast = false
        settings.localContrast = false
        let photo = try Rasterizer.laidOutPage(gray: gray, width: width, height: 2, settings: settings)
        XCTAssertNotEqual(adjustedPhoto, photo)
    }
}
