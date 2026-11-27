import XCTest
@testable import GridVids

final class GridVidsTests: XCTestCase {
    func testVideoLibraryAvoidsDuplicatesWhenEnoughVideosExist() {
        let library = VideoLibrary()
        let items = (0..<10).map { VideoItem.photoAsset(localIdentifier: "vid-\($0)") }
        library.setItems(items)

        let active: Set<String> = Set(items.prefix(4).map(\.id))
        let next = library.pickRandomItems(count: 1, excluding: active)

        XCTAssertEqual(next.count, 1)
        XCTAssertFalse(active.contains(next[0].id))
    }

    func testVideoLibraryRecyclesWhenFewerThanFourVideosExist() {
        let library = VideoLibrary()
        let items = [
            VideoItem.photoAsset(localIdentifier: "a"),
            VideoItem.photoAsset(localIdentifier: "b")
        ]
        library.setItems(items)

        let picked = library.pickRandomItems(count: 4)
        XCTAssertEqual(picked.count, 4)
        XCTAssertEqual(Set(picked.map(\.id)).count, 2)
    }

    func testShuffledSlotQueueVisitsAllFourSlotsBeforeRepeating() {
        var queue = ShuffledSlotQueue(slotCount: 4)
        var previousLast: Int?

        for _ in 0..<10 {
            let cycle = (0..<4).map { _ in queue.nextSlotIndex() }
            XCTAssertEqual(Set(cycle), Set([0, 1, 2, 3]))
            if let prev = previousLast {
                XCTAssertNotEqual(prev, cycle.first)
            }
            previousLast = cycle.last
        }
    }

    func testShuffledSlotQueueVisitsAllNineSlotsBeforeRepeating() {
        var queue = ShuffledSlotQueue(slotCount: 9)
        var previousLast: Int?

        for _ in 0..<5 {
            let cycle = (0..<9).map { _ in queue.nextSlotIndex() }
            XCTAssertEqual(Set(cycle), Set(0..<9))
            if let prev = previousLast {
                XCTAssertNotEqual(prev, cycle.first)
            }
            previousLast = cycle.last
        }
    }

    func testRandomStartCalculatorClampsShortVideosAndPartitionsInstances() {
        XCTAssertEqual(RandomStartCalculator.startSeconds(duration: 4.0, randomUnit: 0.5), 0)

        let firstHalf = RandomStartCalculator.startSeconds(
            duration: 102.0,
            totalInstances: 2,
            instanceIndex: 0,
            randomUnit: 0.5
        )
        let secondHalf = RandomStartCalculator.startSeconds(
            duration: 102.0,
            totalInstances: 2,
            instanceIndex: 1,
            randomUnit: 0.5
        )

        XCTAssertEqual(firstHalf, 25.0, accuracy: 0.01)
        XCTAssertEqual(secondHalf, 75.0, accuracy: 0.01)
    }
}
