import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
enum GenerateAppIcon {
    private static let canvasSize = 1024
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static func main() throws {
        let mac = drawIcon(mac: true)
        for size in [16, 32, 64, 128, 256, 512, 1024] {
            let bitmap = canvas(size, opaque: false)
            bitmap.interpolationQuality = .high
            bitmap.draw(mac, in: CGRect(x: 0, y: 0, width: size, height: size))
            try save(bitmap.makeImage()!, to: "Mac/Assets.xcassets/AppIcon.appiconset/AppIcon-\(size).png")
        }
        try save(drawIcon(mac: false), to: "iOS/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
    }

    private static func drawIcon(mac: Bool) -> CGImage {
        let bitmap = canvas(canvasSize, opaque: !mac)
        let bounds = CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize)
        let tile = mac ? bounds.insetBy(dx: 56, dy: 56) : bounds
        let corner: CGFloat = mac ? 204 : 0
        let tilePath = CGPath(roundedRect: tile, cornerWidth: corner, cornerHeight: corner, transform: nil)

        bitmap.addPath(tilePath)
        bitmap.clip()
        gradient(bitmap, from: 0x395046, to: 0x14211e, in: tile)

        let paper = paperPath()
        bitmap.saveGState()
        bitmap.setShadow(offset: CGSize(width: 0, height: -23), blur: 34, color: ink(0x061210, alpha: 0.6))
        bitmap.setFillColor(ink(0xf9f1df))
        bitmap.addPath(paper)
        bitmap.fillPath()
        bitmap.restoreGState()

        bitmap.saveGState()
        bitmap.addPath(paper)
        bitmap.clip()
        gradient(bitmap, from: 0xfff9eb, to: 0xe8d9b9, in: paper.boundingBoxOfPath)
        bitmap.restoreGState()

        bitmap.setFillColor(ink(0x14201d))
        bitmap.fill(printedDots())
        return bitmap.makeImage()!
    }

    private static func paperPath() -> CGPath {
        let paper = CGRect(x: 240, y: 200, width: 544, height: 622)
        let corner: CGFloat = 28
        let teeth = 16
        let toothWidth = paper.width / CGFloat(teeth)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: paper.minX, y: paper.minY + 16))
        path.addArc(tangent1End: CGPoint(x: paper.minX, y: paper.maxY),
                    tangent2End: CGPoint(x: paper.maxX, y: paper.maxY), radius: corner)
        path.addArc(tangent1End: CGPoint(x: paper.maxX, y: paper.maxY),
                    tangent2End: CGPoint(x: paper.maxX, y: paper.minY), radius: corner)
        path.addLine(to: CGPoint(x: paper.maxX, y: paper.minY + 16))
        for tooth in (0..<teeth).reversed() {
            let x = paper.minX + CGFloat(tooth) * toothWidth
            path.addLine(to: CGPoint(x: x + toothWidth / 2, y: paper.minY))
            path.addLine(to: CGPoint(x: x, y: paper.minY + 16))
        }
        path.closeSubpath()
        return path
    }

    private static func printedDots() -> [CGRect] {
        let side = 48
        let pitch = 9
        let origin = CGPoint(x: 296, y: 306)
        let thresholds = BlueNoise.thresholds
        var dots = [CGRect]()

        for row in 0..<side {
            for column in 0..<side {
                let x = (Double(column) + 0.5) * 2 / Double(side) - 1
                let y = 1 - (Double(row) + 0.5) * 2 / Double(side)
                let distanceSquared = x * x + y * y
                guard distanceSquared < 1 else { continue }
                let depth = sqrt(1 - distanceSquared)
                let light = max(0, -0.55 * x + 0.55 * y + 0.63 * depth)
                let gray = 12 + 243 * pow(light, 1.65)
                guard gray < thresholds[row * BlueNoise.side + column] else { continue }
                dots.append(CGRect(x: Int(origin.x) + column * pitch,
                                   y: Int(origin.y) + (side - row - 1) * pitch,
                                   width: pitch, height: pitch))
            }
        }
        return dots
    }

    private static func canvas(_ size: Int, opaque: Bool) -> CGContext {
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        return CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                         bytesPerRow: 0, space: colorSpace, bitmapInfo: alpha.rawValue)!
    }

    private static func gradient(_ bitmap: CGContext, from light: Int, to dark: Int, in bounds: CGRect) {
        let colors = [ink(light), ink(dark)] as CFArray
        let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: nil)!
        bitmap.drawLinearGradient(gradient,
                                  start: CGPoint(x: bounds.minX, y: bounds.maxY),
                                  end: CGPoint(x: bounds.maxX, y: bounds.minY),
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func ink(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
        let red = CGFloat((hex >> 16) & 255) / 255
        let green = CGFloat((hex >> 8) & 255) / 255
        let blue = CGFloat(hex & 255) / 255
        return CGColor(colorSpace: colorSpace, components: [red, green, blue, alpha])!
    }

    private static func save(_ image: CGImage, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
    }
}
