import Foundation

enum PhotoContrast {
    static let localRadius = 4

    static func apply(to gray: Data, width: Int, height: Int, settings: PrintSettings,
                      isCanceled: () -> Bool = { false }) throws -> Data {
        guard settings.rendering == .photo else { return gray }
        var lookup: [UInt8]?
        if settings.autoContrast {
            var histogram = Array(repeating: 0, count: 256)
            try accumulateHistogram(of: gray, width: width, height: height, into: &histogram, isCanceled: isCanceled)
            lookup = toneMap(for: histogram)
        }
        return try adjust(gray, width: width, height: height, lookup: lookup,
                          sharpen: settings.localContrast, isCanceled: isCanceled)
    }

    static func accumulateHistogram(of gray: Data, width: Int, height: Int, into histogram: inout [Int],
                                    isCanceled: () -> Bool) throws {
        try gray.withUnsafeBytes { input in
            let samples = input.bindMemory(to: UInt8.self)
            for row in 0..<height {
                if row.isMultiple(of: 32) { try checkCancellation(isCanceled) }
                let start = row * width
                for index in start..<(start + width) {
                    histogram[Int(samples[index])] += 1
                }
            }
        }
    }

    static func toneMap(for histogram: [Int]) -> [UInt8]? {
        // White margins and already solid black marks stay out of the exposure estimate.
        let tonalPixels = histogram[1..<255].reduce(0, +)
        guard tonalPixels > 0 else { return nil }
        let clippedPixels = tonalPixels / 100
        var blackPoint = 1
        var whitePoint = 254
        var darkPixels = clippedPixels
        var brightPixels = clippedPixels
        while histogram[blackPoint] <= darkPixels {
            darkPixels -= histogram[blackPoint]
            blackPoint += 1
        }
        while histogram[whitePoint] <= brightPixels {
            brightPixels -= histogram[whitePoint]
            whitePoint -= 1
        }

        let tonalRange = whitePoint - blackPoint
        guard tonalRange >= 12 else { return nil }
        // Limit contrast gain to about 2× on narrow tonal ranges.
        let span = max(128, tonalRange)
        let start = max(0, min((blackPoint + whitePoint - span) / 2, 255 - span))
        return (0...255).map { UInt8(clamping: (($0 - start) * 255 + span / 2) / span) }
    }

    static func adjust(_ gray: Data, width: Int, height: Int, lookup: [UInt8]?, sharpen: Bool,
                       isCanceled: () -> Bool) throws -> Data {
        let adjusted = try lookup.map {
            try stretchTones(gray, width: width, height: height, lookup: $0, isCanceled: isCanceled)
        } ?? gray
        if sharpen {
            return try sharpenEdges(adjusted, width: width, height: height, isCanceled: isCanceled)
        }
        return adjusted
    }

    private static func stretchTones(_ gray: Data, width: Int, height: Int, lookup: [UInt8],
                                     isCanceled: () -> Bool) throws -> Data {
        var adjusted = Data(count: gray.count)
        try gray.withUnsafeBytes { input in
            let samples = input.bindMemory(to: UInt8.self)
            try adjusted.withUnsafeMutableBytes { output in
                let result = output.bindMemory(to: UInt8.self)
                for row in 0..<height {
                    if row.isMultiple(of: 32) { try checkCancellation(isCanceled) }
                    let offset = row * width
                    for index in offset..<(offset + width) {
                        result[index] = lookup[Int(samples[index])]
                    }
                }
            }
        }
        return adjusted
    }

    private static func sharpenEdges(_ gray: Data, width: Int, height: Int, isCanceled: () -> Bool) throws -> Data {
        let radius = localRadius
        let area = (2 * radius + 1) * (2 * radius + 1)
        var sharpened = Data(count: gray.count)
        try gray.withUnsafeBytes { input in
            let samples = input.bindMemory(to: UInt8.self)
            // Keep a rolling box blur of the grayscale image using one row of column sums.
            var columnSums = Array(repeating: 0, count: width)
            for offset in -radius...radius {
                let rowStart = min(height - 1, max(0, offset)) * width
                for column in 0..<width {
                    columnSums[column] += Int(samples[rowStart + column])
                }
            }

            try sharpened.withUnsafeMutableBytes { output in
                let result = output.bindMemory(to: UInt8.self)
                for row in 0..<height {
                    if row.isMultiple(of: 32) { try checkCancellation(isCanceled) }
                    let rowStart = row * width
                    let incoming = min(height - 1, row + radius + 1) * width
                    let outgoing = max(0, row - radius) * width
                    var window = 0
                    for offset in -radius...radius {
                        window += columnSums[min(width - 1, max(0, offset))]
                    }

                    for column in 0..<width {
                        let sample = Int(samples[rowStart + column])
                        let mean = (window + area / 2) / area
                        let detail = sample - mean
                        // Leave very small variations alone to limit noise amplification.
                        let strength = max(0, abs(detail) - 3) * 3 / 4
                        result[rowStart + column] = UInt8(clamping: sample + detail.signum() * strength)
                        window += columnSums[min(width - 1, column + radius + 1)] - columnSums[max(0, column - radius)]
                    }
                    for column in 0..<width {
                        columnSums[column] += Int(samples[incoming + column]) - Int(samples[outgoing + column])
                    }
                }
            }
        }
        return sharpened
    }

    private static func checkCancellation(_ isCanceled: () -> Bool) throws {
        try Task.checkCancellation()
        if isCanceled() { throw CancellationError() }
    }
}
