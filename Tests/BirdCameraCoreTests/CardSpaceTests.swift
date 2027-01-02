import Foundation
import Testing
@testable import BirdCameraCore

struct CardSpaceTests {
    @Test func unknownSizeSaysNothing() { #expect(CardSpace(gigabytes: 0, used: 5) == nil) }

    @Test func everySizeHasRoom() {
        for size in CardSpace.sizes {
            let card = CardSpace(gigabytes: size, used: 0)!
            #expect(card.level == .fine && card.room > 2_500_000_000 && card.room < Int64(size) * 1_000_000_000)
        }
    }

    @Test func warnsBeforeItIsFull() {
        let room = CardSpace(gigabytes: 32, used: 0)!.room
        #expect(CardSpace(gigabytes: 32, used: room - 2_100_000_000)!.level == .fine)
        #expect(CardSpace(gigabytes: 32, used: room - 1_900_000_000)!.level == .low)
        #expect(CardSpace(gigabytes: 32, used: room - 100_000_000)!.level == .full)
        let over = CardSpace(gigabytes: 32, used: room * 2)!
        #expect(over.level == .full && over.left == 0 && over.fraction == 1)
    }

    @Test func unknownSizesCountAsTheAverageOfTheirKind() {
        let photos = (1...4).map { RemoteFile(kind: .photos, name: "p\($0)") }, videos = (1...3).map { RemoteFile(kind: .videos, name: "v\($0)") }
        #expect(CardSpace.used(by: photos + videos, sizes: [photos[0]: 2, photos[1]: 4, videos[0]: 100]) == 312)
        #expect(CardSpace.used(by: [], sizes: [:]) == 0)
        // Never nothing, or a card full of videos would look empty.
        #expect(CardSpace.used(by: photos + videos, sizes: [photos[0]: 2]) == 8 + 3 * CardSpace.usual(.videos))
    }
}
