import Foundation

enum RandomStartCalculator {
    /// Computes a random start offset in seconds.
    /// Mirrors desktop GridVids: skips random start for clips <= 5s,
    /// leaves a 2s tail margin, and partitions the timeline when the same video
    /// is playing in multiple slots simultaneously.
    static func startSeconds(
        duration: Double,
        totalInstances: Int = 1,
        instanceIndex: Int = 0,
        randomUnit: Double = Double.random(in: 0..<1)
    ) -> Double {
        guard duration.isFinite, duration > 5.0 else { return 0 }

        let safeTotal = max(1, totalInstances)
        let safeIndex = min(max(0, instanceIndex), safeTotal - 1)
        let effectiveDuration = max(0, duration - 2.0)
        let segmentLength = effectiveDuration / Double(safeTotal)
        let segmentStart = Double(safeIndex) * segmentLength
        let clampedUnit = min(max(randomUnit, 0), 0.999999)

        return segmentStart + (clampedUnit * segmentLength)
    }
}

struct ShuffledSlotQueue {
    let slotCount: Int
    private var queue: [Int] = []
    private var lastReturned: Int?

    init(slotCount: Int = 4) {
        self.slotCount = max(1, slotCount)
    }

    mutating func nextSlotIndex() -> Int {
        if queue.isEmpty {
            var batch = Array(0..<slotCount)
            batch.shuffle()
            // Avoid back-to-back repeats on the same tile across cycle boundaries
            if slotCount > 1, let last = lastReturned, batch.first == last {
                batch.swapAt(0, batch.count - 1)
            }
            queue = batch
        }
        let next = queue.removeFirst()
        lastReturned = next
        return next
    }

    mutating func reset() {
        queue.removeAll()
        lastReturned = nil
    }
}
