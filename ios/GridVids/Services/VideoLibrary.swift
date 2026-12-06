import Foundation

final class VideoLibrary {
    private(set) var items: [VideoItem] = []
    private var playedIDs: Set<String> = []

    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }

    func setItems(_ newItems: [VideoItem]) {
        items = newItems
        playedIDs.removeAll()
    }

    func clear() {
        items = []
        playedIDs.removeAll()
    }

    func removeItem(id: String) {
        items.removeAll { $0.id == id }
        playedIDs.remove(id)
    }

    func markPlayed(_ id: String) {
        playedIDs.insert(id)
    }

    /// Picks `slotCount` per-slot candidate lists (1 primary + up to `fallbacksPerSlot` backups)
    /// while guaranteeing:
    /// 1. Every slot gets a distinct primary video whenever `items.count >= slotCount`.
    /// 2. Currently active/in-flight (`excluding`) videos are NEVER chosen unless the entire library
    ///    has fewer non-excluded videos than `slotCount`.
    /// 3. Unplayed videos are exhausted before repeating earlier videos.
    func pickUniqueBatches(
        slotCount: Int,
        fallbacksPerSlot: Int = 2,
        excluding: Set<String> = []
    ) -> [[VideoItem]] {
        guard slotCount > 0, !items.isEmpty else { return [] }

        var chosenPrimaries: [VideoItem] = []
        chosenPrimaries.reserveCapacity(slotCount)
        var usedIDs: Set<String> = []

        // Tier 1: Unplayed AND not currently active/staged/in-flight
        var fresh = items.filter { !excluding.contains($0.id) && !playedIDs.contains($0.id) }
        fresh.shuffle()
        for item in fresh where chosenPrimaries.count < slotCount {
            chosenPrimaries.append(item)
            usedIDs.insert(item.id)
        }

        // If we exhausted all unplayed non-excluded items, start a fresh cycle
        if chosenPrimaries.count < slotCount {
            playedIDs.removeAll()
            // Tier 2: Any non-excluded item not already picked as a primary
            var nonExcluded = items.filter { !excluding.contains($0.id) && !usedIDs.contains($0.id) }
            nonExcluded.shuffle()
            for item in nonExcluded where chosenPrimaries.count < slotCount {
                chosenPrimaries.append(item)
                usedIDs.insert(item.id)
            }
        }

        // Tier 3: Only if the entire library has fewer non-excluded videos than `slotCount`
        if chosenPrimaries.count < slotCount {
            var remaining = items.filter { !usedIDs.contains($0.id) }
            remaining.shuffle()
            for item in remaining where chosenPrimaries.count < slotCount {
                chosenPrimaries.append(item)
                usedIDs.insert(item.id)
            }
        }

        // Final cyclic recycle only if total library < slotCount
        if chosenPrimaries.count < slotCount {
            let pool = items.shuffled()
            var idx = 0
            while chosenPrimaries.count < slotCount {
                chosenPrimaries.append(pool[idx % pool.count])
                idx += 1
            }
        }

        // Build per-slot candidate lists starting with each slot's unique primary
        var batches: [[VideoItem]] = chosenPrimaries.map { [$0] }

        // Add strictly non-excluded fallback candidates (never stuffing active videos as fallbacks)
        if fallbacksPerSlot > 0 {
            var fallbackPool = items.filter { !excluding.contains($0.id) && !usedIDs.contains($0.id) }
            fallbackPool.shuffle()
            var cursor = 0
            for _ in 0..<fallbacksPerSlot {
                for slotIdx in 0..<slotCount {
                    guard cursor < fallbackPool.count else { break }
                    batches[slotIdx].append(fallbackPool[cursor])
                    cursor += 1
                }
            }
        }

        return batches
    }

    /// Selects `count` random items, exhausting all unplayed non-excluded videos before repeating,
    /// and avoiding any `excluding` (currently active/staged) IDs unless the library is smaller than needed.
    func pickRandomItems(count: Int, excluding: Set<String> = []) -> [VideoItem] {
        guard count > 0, !items.isEmpty else { return [] }

        var selected: [VideoItem] = []
        selected.reserveCapacity(count)

        // Tier 1: Unplayed AND not currently active/staged
        var fresh = items.filter { !excluding.contains($0.id) && !playedIDs.contains($0.id) }
        fresh.shuffle()
        let takeFresh = min(count, fresh.count)
        selected.append(contentsOf: fresh.prefix(takeFresh))

        if selected.count >= count {
            return selected
        }

        // All unplayed non-excluded items are exhausted: start a fresh cycle
        if fresh.count <= takeFresh {
            playedIDs.removeAll()
        }

        var alreadyPicked = Set(selected.map(\.id))

        // Tier 2: Not currently active/staged (from the new cycle)
        var nonExcluded = items.filter { !excluding.contains($0.id) && !alreadyPicked.contains($0.id) }
        nonExcluded.shuffle()
        for item in nonExcluded where selected.count < count {
            selected.append(item)
            alreadyPicked.insert(item.id)
        }

        if selected.count >= count {
            return selected
        }

        // Tier 3: Only when the entire library is smaller than active + requested slots
        var remaining = items.filter { !alreadyPicked.contains($0.id) }
        remaining.shuffle()
        for item in remaining where selected.count < count {
            selected.append(item)
            alreadyPicked.insert(item.id)
        }

        // Recycle cyclically if the entire library has fewer than `count` videos
        if selected.count < count {
            let pool = items.shuffled()
            var idx = 0
            while selected.count < count {
                selected.append(pool[idx % pool.count])
                idx += 1
            }
        }

        return selected
    }
}
