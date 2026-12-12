import Foundation

/// Encodes the LZO1X literal and M3 match instructions used by the printer.
/// https://www.kernel.org/doc/html/latest/staging/lzo.html
enum LZO1X {
    static let blockSize = 4096

    static func encodeBlock(_ input: Data) -> [UInt8] {
        precondition(input.count <= blockSize)
        let bytes = Array(input)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var positions: [UInt32: Int] = [:]
        var position = 0
        var literalStart = 0
        var previousMatchOffset: Int?

        while position + 4 <= bytes.count {
            let sequence = UInt32(bytes[position]) | UInt32(bytes[position + 1]) << 8
                | UInt32(bytes[position + 2]) << 16 | UInt32(bytes[position + 3]) << 24
            guard let earlier = positions.updateValue(position, forKey: sequence) else {
                position += 1
                continue
            }

            appendLiterals(bytes[literalStart..<position], after: previousMatchOffset, to: &output)
            var length = 4
            while position + length < bytes.count, bytes[earlier + length] == bytes[position + length] {
                length += 1
            }
            if length <= 33 {
                output.append(0x20 | UInt8(length - 2))
            } else {
                output.append(0x20)
                appendExtendedLength(length - 33, to: &output)
            }

            let distance = (position - earlier - 1) << 2
            previousMatchOffset = output.count
            output.append(UInt8(truncatingIfNeeded: distance))
            output.append(UInt8(distance >> 8))
            position += length
            literalStart = position
        }

        appendLiterals(bytes[literalStart...], after: previousMatchOffset, to: &output)
        output.append(contentsOf: [0x11, 0, 0])
        return output
    }

    private static func appendLiterals(
        _ bytes: ArraySlice<UInt8>, after matchOffset: Int?, to output: inout [UInt8]
    ) {
        let count = bytes.count
        guard count > 0 else { return }
        if let matchOffset, count <= 3 {
            // The low bits of the match offset hold a short run of trailing literals.
            output[matchOffset] |= UInt8(count)
        } else if matchOffset == nil, count <= 238 {
            output.append(UInt8(17 + count))
        } else if count <= 18 {
            output.append(UInt8(count - 3))
        } else {
            output.append(0)
            appendExtendedLength(count - 18, to: &output)
        }
        output.append(contentsOf: bytes)
    }

    private static func appendExtendedLength(_ length: Int, to output: inout [UInt8]) {
        var remaining = length
        while remaining > 255 {
            output.append(0)
            remaining -= 255
        }
        output.append(UInt8(remaining))
    }
}
