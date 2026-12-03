import Foundation
import SwiftSignalKit

/// Everything a share sheet's state keeps subscribed while the sheet is up: the chats of its pages and their presence
/// and member counts, the recent peers, the folders, the peers' messaging requirements. Most of them are Postbox views,
/// and every Postbox transaction updates each live view that shows what it touched.
///
/// They end together when the sheet goes away (`stop()`), not when its state is freed. In the field (13.2 to 13.5,
/// APPCRIT-01) the state of a closed sheet stayed alive: each use left about 1 multiple-peers view and 440 peer,
/// cached-data and basic-peer views behind, up to ten sets at once, mostly until the process ended.
///
/// A slot is a `MetaDisposable`. One set after `stop()`, or handed out after it, ends what it is given at once, so a
/// load that completes after the sheet closed (a page of chats, the folder list) opens nothing. Slots are held weakly:
/// one its owner drops (a folder page's, replaced on each query) is forgotten. Main queue.
final class ShareScreenSubscriptions {
    private struct WeakSlot {
        weak var disposable: MetaDisposable?
    }

    private var slots: [WeakSlot] = []
    private(set) var isStopped = false

    /// The slots still held by their owners, for the tests.
    var liveSlotCount: Int {
        return self.slots.filter { $0.disposable != nil }.count
    }

    init() {
    }

    func slot() -> MetaDisposable {
        let disposable = MetaDisposable()
        if self.isStopped {
            disposable.dispose()
            return disposable
        }
        self.slots.removeAll(where: { $0.disposable == nil })
        self.slots.append(WeakSlot(disposable: disposable))
        return disposable
    }

    /// Ends every slot's subscription; later ones end at once. Idempotent.
    func stop() {
        if self.isStopped {
            return
        }
        self.isStopped = true
        let slots = self.slots
        self.slots.removeAll()
        for slot in slots {
            slot.disposable?.dispose()
        }
    }
}
