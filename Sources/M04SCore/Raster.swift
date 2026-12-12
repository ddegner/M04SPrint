import CoreGraphics
import Foundation

public struct RasterPage: Equatable, Sendable {
    // GS v 0 encodes the height in an unsigned, two-byte row count.
    public static let maximumRows = Int(UInt16.max)
    public static let maximumLengthMM = Int(Double(maximumRows) * 25.4 / Double(RollWidth.dpi))
    public let width: Int
    public let height: Int
    public let bits: Data
    public var rowBytes: Int { width / 8 }
    public var lengthMM: Double { Double(height) * 25.4 / Double(RollWidth.dpi) }

    public init(width: Int, height: Int, bits: Data) throws {
        guard RollWidth.allCases.contains(where: { $0.dots == width }),
              (1...Self.maximumRows).contains(height), bits.count == width / 8 * height else {
            throw PrintFailure.invalidRaster
        }
        self.width = width
        self.height = height
        self.bits = bits
    }

    public func preview(maxDimension: Int = 2048) -> CGImage? {
        guard maxDimension > 0 else { return nil }
        let step = (max(width, height) - 1) / maxDimension + 1
        let previewWidth = (width - 1) / step + 1
        let previewHeight = (height - 1) / step + 1
        let bytesPerRow = previewWidth * MemoryLayout<UInt32>.size
        var bgra = Data(repeating: 255, count: bytesPerRow * previewHeight)
        bgra.withUnsafeMutableBytes { buffer in
            let pixels = buffer.bindMemory(to: UInt32.self)
            if step == 1 {
                for (index, packed) in bits.enumerated() where packed != 0 {
                    for bit in 0..<8 where packed & (0x80 >> bit) != 0 {
                        pixels[index * 8 + bit] = 0xff00_0000
                    }
                }
            } else {
                bits.withUnsafeBytes { packed in
                    let dots = packed.bindMemory(to: UInt8.self)
                    for y in 0..<previewHeight {
                        let rows = (y * step)..<min((y + 1) * step, height)
                        for x in 0..<previewWidth {
                            let columns = (x * step)..<min((x + 1) * step, width)
                            let ink = Self.inkCount(dots, rows: rows, columns: columns, rowBytes: rowBytes)
                            let gray = UInt32(255 - 255 * ink / (rows.count * columns.count))
                            pixels[y * previewWidth + x] = 0xff00_0000 | gray * 0x010101
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: bgra as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bitmapInfo: CGBitmapInfo = [
            .byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
        ]
        return CGImage(width: previewWidth, height: previewHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func inkCount(_ dots: UnsafeBufferPointer<UInt8>, rows: Range<Int>,
                                 columns: Range<Int>, rowBytes: Int) -> Int {
        let firstByte = columns.lowerBound / 8
        let lastColumn = columns.upperBound - 1
        let lastByte = lastColumn / 8
        let firstMask = UInt8.max >> (columns.lowerBound % 8)
        let lastMask = UInt8.max << (7 - lastColumn % 8)
        var count = 0
        for row in rows {
            let start = row * rowBytes
            if firstByte == lastByte {
                count += (dots[start + firstByte] & firstMask & lastMask).nonzeroBitCount
            } else {
                count += (dots[start + firstByte] & firstMask).nonzeroBitCount
                for byte in (firstByte + 1)..<lastByte { count += dots[start + byte].nonzeroBitCount }
                count += (dots[start + lastByte] & lastMask).nonzeroBitCount
            }
        }
        return count
    }
}

public enum Rasterizer {
    /// Apple raster represents laid-out paper. Keep pixel scale and center the printable head on that paper.
    public static func laidOutPage(gray: Data, width: Int, height: Int, settings: PrintSettings) throws -> RasterPage {
        guard (1...1600).contains(width), (1...RasterPage.maximumRows).contains(height),
              gray.count == width * height else { throw PrintFailure.invalidRaster }

        let targetWidth = settings.roll.dots
        if width == targetWidth {
            return try pack(gray: gray, height: height, settings: settings)
        }

        let count = min(width, targetWidth)
        let sourceOffset = (width - count) / 2
        let destinationOffset = (targetWidth - count) / 2
        var centered = Data(repeating: 255, count: targetWidth * height)
        centered.withUnsafeMutableBytes { destination in
            gray.withUnsafeBytes { source in
                guard let input = source.baseAddress, let output = destination.baseAddress else { return }
                for row in 0..<height {
                    output.advanced(by: row * targetWidth + destinationOffset)
                        .copyMemory(from: input.advanced(by: row * width + sourceOffset), byteCount: count)
                }
            }
        }
        return try pack(gray: centered, height: height, settings: settings)
    }

    static func pack(gray: Data, height: Int, settings: PrintSettings,
                     isCanceled: () -> Bool = { false }) throws -> RasterPage {
        let width = settings.roll.dots
        guard (1...RasterPage.maximumRows).contains(height), gray.count == width * height else {
            throw PrintFailure.invalidRaster
        }
        let adjusted = try PhotoContrast.apply(to: gray, width: width, height: height,
                                               settings: settings, isCanceled: isCanceled)
        var packer = RasterPacker(settings: settings, height: height)
        try packer.append(adjusted, fromRow: 0, count: height, isCanceled: isCanceled)
        return try packer.finish()
    }

    static func packBands(height: Int, settings: PrintSettings,
                          isCanceled: () -> Bool = { false }, render: (Range<Int>) throws -> Data) throws -> RasterPage {
        guard (1...RasterPage.maximumRows).contains(height) else { throw PrintFailure.invalidRaster }
        let width = settings.roll.dots
        let bandHeight = 512
        let photo = settings.rendering == .photo
        let sharpen = photo && settings.localContrast
        let halo = sharpen ? PhotoContrast.localRadius : 0
        var lookup: [UInt8]?
        if photo && settings.autoContrast {
            var histogram = Array(repeating: 0, count: 256)
            for start in stride(from: 0, to: height, by: bandHeight) {
                let band = start..<min(start + bandHeight, height)
                let gray = try render(band)
                guard gray.count == width * band.count else { throw PrintFailure.invalidRaster }
                try PhotoContrast.accumulateHistogram(of: gray, width: width, height: band.count,
                                                      into: &histogram, isCanceled: isCanceled)
            }
            lookup = PhotoContrast.toneMap(for: histogram)
        }

        var packer = RasterPacker(settings: settings, height: height)
        for start in stride(from: 0, to: height, by: bandHeight) {
            try Task.checkCancellation()
            if isCanceled() { throw CancellationError() }
            let end = min(start + bandHeight, height)
            let padded = max(0, start - halo)..<min(height, end + halo)
            let gray = try render(padded)
            guard gray.count == width * padded.count else { throw PrintFailure.invalidRaster }
            let adjusted = try PhotoContrast.adjust(gray, width: width, height: padded.count, lookup: lookup,
                                                    sharpen: sharpen, isCanceled: isCanceled)
            try packer.append(adjusted, fromRow: start - padded.lowerBound, count: end - start, isCanceled: isCanceled)
        }
        return try packer.finish()
    }
}

private struct RasterPacker {
    private let width: Int
    private let rowBytes: Int
    private let height: Int
    private let trim: Bool
    private let dither: PhotoDither?
    private let tones: [Double]
    private let thresholds: [Double]?
    private let diffusesError: Bool
    // The two cells at either edge absorb error that falls outside the page.
    private let emptyErrors: [Double]
    private var currentError: [Double]
    private var nextError: [Double]
    private var followingError: [Double]
    private var bits: Data
    private var nextRow = 0
    private var lastPrintedRow = 0

    init(settings: PrintSettings, height: Int) {
        let width = settings.roll.dots
        let rowBytes = settings.roll.rowBytes
        let dither = settings.rendering == .photo ? settings.photoDither : nil
        let errors = Array(repeating: 0.0, count: width + 4)
        self.width = width
        self.height = height
        self.rowBytes = rowBytes
        self.trim = settings.trimTrailingBlank
        self.dither = dither
        self.tones = PhotoToneCurve.samples(for: settings)
        self.thresholds = dither == .blueNoise ? BlueNoise.thresholds : nil
        self.diffusesError = dither == .floydSteinberg || dither == .atkinson
        self.emptyErrors = errors
        self.currentError = errors
        self.nextError = errors
        self.followingError = errors
        self.bits = Data(repeating: 0, count: rowBytes * height)
    }

    mutating func append(_ gray: Data, fromRow first: Int, count: Int, isCanceled: () -> Bool) throws {
        let firstOutputRow = nextRow
        // Keep the diffusion buffers and threshold coordinates in page space across bands.
        try gray.withUnsafeBytes { input in
            let samples = input.bindMemory(to: UInt8.self)
            try bits.withUnsafeMutableBytes { output in
                let dots = output.bindMemory(to: UInt8.self)
                for row in firstOutputRow..<(firstOutputRow + count) {
                    if row.isMultiple(of: 32) {
                        try Task.checkCancellation()
                        if isCanceled() { throw CancellationError() }
                    }
                    let forward = !diffusesError || row.isMultiple(of: 2)
                    let step = forward ? 1 : -1
                    let start = forward ? 0 : width - 1
                    let end = forward ? width : -1
                    let sampleOffset = (first + row - firstOutputRow) * width
                    let dotOffset = row * rowBytes
                    let thresholdOffset = (row % BlueNoise.side) * BlueNoise.side
                    for column in stride(from: start, to: end, by: step) {
                        let index = column + 2
                        let sample = tones[Int(samples[sampleOffset + column])]
                        let value = sample + currentError[index]
                        let threshold = thresholds?[thresholdOffset + column % BlueNoise.side] ?? 128
                        let black = value < threshold
                        if black {
                            dots[dotOffset + column / 8] |= UInt8(0x80 >> (column % 8))
                            lastPrintedRow = row
                        }
                        let error = value - (black ? 0 : 255)
                        switch dither {
                        case nil, .blueNoise?:
                            break
                        case .floydSteinberg?:
                            let share = error / 16
                            currentError[index + step] += share * 7
                            nextError[index - step] += share * 3
                            nextError[index] += share * 5
                            nextError[index + step] += share
                        case .atkinson?:
                            let share = error / 8
                            currentError[index + step] += share
                            currentError[index + 2 * step] += share
                            nextError[index - step] += share
                            nextError[index] += share
                            nextError[index + step] += share
                            followingError[index] += share
                        }
                    }
                    if diffusesError {
                        swap(&currentError, &nextError)
                        swap(&nextError, &followingError)
                        followingError = emptyErrors
                    }
                }
            }
        }
        nextRow += count
    }

    func finish() throws -> RasterPage {
        guard nextRow == height else { throw PrintFailure.invalidRaster }
        let rows = trim ? lastPrintedRow + 1 : height
        let output = rows == height ? bits : Data(bits.prefix(rowBytes * rows))
        return try RasterPage(width: width, height: rows, bits: output)
    }
}
