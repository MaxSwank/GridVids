import Foundation

final class VideoLibrary {
    private(set) var items: [VideoItem] = []

    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }

    func setItems(_ newItems: [VideoItem]) {
        items = newItems
    }

    func clear() {
        items = []
    }

    func removeItem(id: String) {
        items.removeAll { $0.id == id }
    }

    /// Selects `count` random items, avoiding `excluding` IDs whenever possible.
    /// If fewer than `count` items exist in the library, recycles items cyclically.
    func pickRandomItems(count: Int, excluding: Set<String> = []) -> [VideoItem] {
        guard count > 0, !items.isEmpty else { return [] }

        var available = items.filter { !excluding.contains($0.id) }
        if available.count >= count {
            available.shuffle()
            return Array(available.prefix(count))
        }

        // Fall back to full pool when there aren't enough non-excluded videos
        var pool = items.shuffled()
        var selected: [VideoItem] = []
        selected.reserveCapacity(count)

        // Prefer non-excluded items first if any exist
        if !available.isEmpty {
            available.shuffle()
            selected.append(contentsOf: available)
        }

        let alreadyPicked = Set(selected.map(\.id))
        let remainingUnique = pool.filter { !alreadyPicked.contains($0.id) }
        for item in remainingUnique where selected.count < count {
            selected.append(item)
        }

        // Recycle cyclically if the entire library has fewer than `count` videos
        if selected.count < count {
            if pool.isEmpty { pool = items }
            var idx = 0
            while selected.count < count {
                selected.append(pool[idx % pool.count])
                idx += 1
            }
        }

        return selected
    }
}
