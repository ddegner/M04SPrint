import Foundation

enum BlueNoise {
    static let side = 64
    static let thresholds = makeThresholds()
    private static let count = side * side

    // Robert Ulichney, The Void-and-Cluster Method for Generating Dither Arrays (1993).
    // https://cv.ulichney.com/papers/1993-void-cluster.pdf
    private static func makeThresholds() -> [Double] {
        let seedCount = count / 10
        var pattern = Pattern()
        var positions = Array(0..<count)
        var seed: UInt64 = 1
        for end in (count - seedCount..<count).reversed() {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let choice = Int((seed >> 32) % UInt64(end + 1))
            positions.swapAt(choice, end)
            pattern.set(positions[end], filled: true)
        }

        // Move seed dots out of clusters. Prefer the original position on a tie.
        for _ in 0..<count {
            let cluster = pattern.extreme(filled: true)
            pattern.set(cluster, filled: false)
            let void = pattern.extreme(filled: false, prefer: cluster)
            pattern.set(void, filled: true)
            if cluster == void { break }
        }

        let initialPattern = pattern
        var ranks = Array(repeating: 0, count: count)
        for rank in (0..<seedCount).reversed() {
            let cluster = pattern.extreme(filled: true)
            ranks[cluster] = rank
            pattern.set(cluster, filled: false)
        }

        pattern = initialPattern
        for rank in seedCount..<count {
            // The sparsest filled-dot neighborhood is also the densest empty-dot neighborhood.
            // The same search works after empty dots become the minority.
            let void = pattern.extreme(filled: false)
            ranks[void] = rank
            pattern.set(void, filled: true)
        }

        // Bin centers preserve pure black and white and give even steps in average coverage.
        return ranks.map { (Double($0) + 0.5) * 255 / Double(count) }
    }

    private struct Pattern {
        private static let kernel = makeKernel()
        private var filled = Array(repeating: false, count: BlueNoise.count)
        private var density = Array(repeating: 0, count: BlueNoise.count)

        mutating func set(_ index: Int, filled: Bool) {
            self.filled[index] = filled
            let row = index / BlueNoise.side
            let column = index % BlueNoise.side
            let sign = filled ? 1 : -1
            // Wrap the Gaussian across both sides of the tile.
            let mask = BlueNoise.side - 1
            for (dy, dx, weight) in Self.kernel {
                let neighborRow = (row + dy) & mask
                let neighborColumn = (column + dx) & mask
                density[neighborRow * BlueNoise.side + neighborColumn] += sign * weight
            }
        }

        func extreme(filled: Bool, prefer: Int? = nil) -> Int {
            // Clusters maximize density. Voids minimize it.
            let sign = filled ? 1 : -1
            var bestIndex = prefer ?? 0
            var bestScore = prefer.map { sign * density[$0] } ?? Int.min
            for index in density.indices where self.filled[index] == filled {
                let score = sign * density[index]
                if score > bestScore {
                    bestIndex = index
                    bestScore = score
                }
            }
            return bestIndex
        }

        private static func makeKernel() -> [(dy: Int, dx: Int, weight: Int)] {
            let sigma = 1.5
            let radius = 6
            var kernel = [(dy: Int, dx: Int, weight: Int)]()
            for dy in -radius...radius {
                for dx in -radius...radius {
                    let normalizedDistance = Double(dx * dx + dy * dy) / (2 * sigma * sigma)
                    // Integer weights keep equal densities equal after adding and removing dots.
                    let weight = Int((1_000_000 * exp(-normalizedDistance)).rounded())
                    kernel.append((dy, dx, weight))
                }
            }
            return kernel
        }
    }
}
