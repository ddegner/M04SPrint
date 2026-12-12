import Foundation

enum PhotoToneCurve {
    private static let standard = (0...255).map { Double($0) }
    private static let lifted = (0...255).map { 255 * pow(Double($0) / 255, 0.78) }

    // Match steps in relative lightness from paper white to solid black.
    // These dot coverage percentages invert the response from the 110 mm
    // roll swatches, measured from a photo and rounded to whole percentages.
    private static let targetDarkness: [Double] = [0, 5, 10, 20, 35, 50, 65, 80, 90, 95, 100]
    private static let calibratedLight = calibrated(dotCoverage: [0, 9, 15, 27, 42, 53, 63, 76, 85, 91, 100])
    private static let calibratedNormal = calibrated(dotCoverage: [0, 8, 15, 26, 39, 49, 59, 70, 80, 87, 100])

    static func samples(for settings: PrintSettings) -> [Double] {
        guard settings.rendering == .photo else { return standard }
        switch settings.effectivePhotoTone {
        case .standard: return standard
        case .lifted: return lifted
        case .calibrated110mm: return settings.darkness == .light ? calibratedLight : calibratedNormal
        }
    }

    private static func calibrated(dotCoverage: [Double]) -> [Double] {
        var segment = targetDarkness.count - 2
        return (0...255).map { sample in
            let darkness = Double(255 - sample) * 100 / 255
            while darkness < targetDarkness[segment] {
                segment -= 1
            }
            let start = targetDarkness[segment]
            let end = targetDarkness[segment + 1]
            let progress = (darkness - start) / (end - start)
            let coverage = dotCoverage[segment] + progress * (dotCoverage[segment + 1] - dotCoverage[segment])
            return 255 * (1 - coverage / 100)
        }
    }
}
