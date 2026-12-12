import Foundation

public enum M04SWire {
    public static let maximumChunkSize = 205
    private static let tailByteCount = 8

    struct PacketStream {
        let packets: [Data]
        let isCompressed: Bool
    }

    public static func packets(
        page: RasterPage, settings: PrintSettings, limit: Int, supportsCompression: Bool = false
    ) throws -> [Data] {
        try packetStream(page: page, settings: settings, limit: limit, supportsCompression: supportsCompression).packets
    }

    static func packetStream(
        page: RasterPage, settings: PrintSettings, limit: Int, supportsCompression: Bool
    ) throws -> PacketStream {
        guard page.width == settings.roll.dots else { throw PrintFailure.invalidRaster }
        let compressed = supportsCompression ? compressedRaster(page.bits) : nil
        let raster = compressed ?? page.bits
        let width = page.rowBytes
        let rows = page.height
        let prefix = Data([
            0x1f, 0x11, 0x02, settings.darkness.densityByte,
            0x1f, 0x11, 0x37, settings.darkness.heatByte,
            0x1f, 0x11, 0x0b,
            0x1f, 0x11, 0x35, compressed == nil ? 0x00 : 0x01,
            0x1d, 0x76, 0x30, 0x00, UInt8(truncatingIfNeeded: width), UInt8(width >> 8),
            UInt8(truncatingIfNeeded: rows), UInt8(rows >> 8)
        ])
        let chunkSize = min(maximumChunkSize, limit)
        guard chunkSize >= prefix.count else { throw PrintFailure.incompatible }

        let leadingBytes = prefix + raster.dropLast(tailByteCount)
        var packets = stride(from: 0, to: leadingBytes.count, by: chunkSize).map { offset in
            Data(leadingBytes[offset..<min(offset + chunkSize, leadingBytes.count)])
        }
        // Keep the feed attached to raster bytes. Standalone ESC packets have a different path through the bridge.
        var finalPacket = Data(raster.suffix(tailByteCount))
        for _ in 0..<settings.feed.repetitions {
            finalPacket.append(contentsOf: [0x1b, 0x64, 0x02])
        }
        packets.append(finalPacket)
        return PacketStream(packets: packets, isCompressed: compressed != nil)
    }

    private static func compressedRaster(_ raster: Data) -> Data? {
        var framed = Data()
        for start in stride(from: raster.startIndex, to: raster.endIndex, by: LZO1X.blockSize) {
            let block = raster[start..<min(start + LZO1X.blockSize, raster.endIndex)]
            let compressed = LZO1X.encodeBlock(block)
            let length = compressed.count
            framed.append(contentsOf: [UInt8(truncatingIfNeeded: length), UInt8(length >> 8), 0])
            framed.append(contentsOf: compressed)
        }
        return framed.count < raster.count ? framed : nil
    }
}

enum M04SEvent: Equatable {
    case coverClosed(Bool)
    case paperPresent(Bool)
    case battery(Int)
    case hardwareRevision(String)
    case end

    init?(status: Data) {
        let bytes = Array(status.prefix(3))
        guard bytes.count == 3, bytes[0] == 0x1a else { return nil }
        switch (bytes[1], bytes[2]) {
        case (0x05, 0x98): self = .coverClosed(true)
        case (0x05, 0x99): self = .coverClosed(false)
        case (0x06, 0x88): self = .paperPresent(false)
        case (0x06, 0x89): self = .paperPresent(true)
        case (0x04, 0...100): self = .battery(Int(bytes[2]))
        case (0x08, 0x51):
            let revision = status.dropFirst(2).prefix(4)
            guard revision.count == 4, revision.dropFirst().allSatisfy({ (0x30...0x39).contains($0) })
            else { return nil }
            self = .hardwareRevision(String(decoding: revision, as: UTF8.self))
        case (0x0f, 0x0c): self = .end
        default: return nil
        }
    }
}
