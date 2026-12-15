import M04SCore
import SwiftUI

enum RollLengthChoice: String, CaseIterable, Identifiable {
    case automatic = "Fit Content to Roll"
    case custom = "Custom Length"

    var id: Self { self }

    func paperLength(customLength: Double) -> Double? {
        guard self == .custom else { return nil }
        return customLength.isFinite ? customLength : 0
    }

    static func accepts(_ length: Double?) -> Bool {
        guard let length else { return true }
        return (10...Double(RasterPage.maximumLengthMM)).contains(length)
    }

    static var lengthError: PrintFailure {
        .transport("Enter a length between 10 and \(RasterPage.maximumLengthMM.formatted()) mm.")
    }
}

struct PhotoOrientationPicker: View {
    @Binding var selection: PhotoOrientation
    let roll: RollWidth
    let horizontal: PhotoPrintLayout?
    let vertical: PhotoPrintLayout?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let rollWidth = CGFloat(roll.rawValue)
        let diagramHeight: CGFloat = 80
        let scale = diagramHeight / max(rollWidth, horizontal?.paperLengthMM ?? 0, vertical?.paperLengthMM ?? 0)
        let arrangement = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))

        Section {
            arrangement {
                orientationButton(.horizontal, layout: horizontal, other: vertical,
                                  rollWidth: rollWidth, scale: scale, diagramHeight: diagramHeight)
                orientationButton(.vertical, layout: vertical, other: horizontal,
                                  rollWidth: rollWidth, scale: scale, diagramHeight: diagramHeight)
            }
        } header: {
            Text("Photo Orientation")
        } footer: {
            Text("Photo dimensions across × along the roll.")
        }
    }

    private func orientationButton(_ orientation: PhotoOrientation, layout: PhotoPrintLayout?, other: PhotoPrintLayout?,
                                   rollWidth: CGFloat, scale: CGFloat, diagramHeight: CGFloat) -> some View {
        let selected = selection == orientation
        return Button {
            selection = orientation
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(orientation.rawValue).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                }
                if let layout {
                    paperDiagram(layout, rollWidth: rollWidth, scale: scale)
                        .frame(maxWidth: .infinity)
                        .frame(height: diagramHeight, alignment: .top)
                        .accessibilityHidden(true)
                    let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
                    Text("\(layout.photoSizeMM.width.formatted(format)) × \(layout.photoSizeMM.height.formatted(format)) mm")
                        .monospacedDigit()
                    if let other {
                        Text(sizeComparison(layout.photoSizeMM, other.photoSizeMM)).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Size unavailable")
                        .foregroundStyle(.secondary)
                        .frame(minHeight: diagramHeight, alignment: .topLeading)
                }
            }
            .font(.footnote)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func paperDiagram(_ layout: PhotoPrintLayout, rollWidth: CGFloat, scale: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(.white)
            Rectangle().fill(.gray.opacity(0.45))
                .frame(width: layout.photoSizeMM.width * scale, height: layout.photoSizeMM.height * scale)
        }
        .frame(width: rollWidth * scale, height: layout.paperLengthMM * scale)
        .overlay { Rectangle().strokeBorder(.secondary.opacity(0.6)) }
    }

    private func sizeComparison(_ size: CGSize, _ other: CGSize) -> String {
        let longEdge = max(size.width, size.height)
        let otherLongEdge = max(other.width, other.height)
        if abs(longEdge - otherLongEdge) < 0.05 { return "Same size" }
        return longEdge > otherLongEdge ? "Larger photo" : "Smaller photo"
    }
}
