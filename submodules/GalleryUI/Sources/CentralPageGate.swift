import Foundation

/// Holds one piece of work until its gallery page is the central one. `offer` returns the work to start now (the page
/// is central) or keeps it; `centralityUpdated(true)` hands back what was kept. Leaving the centre never takes work
/// back: a started job finishes.
struct CentralPageGate<Work> {
    private(set) var isCentral: Bool = false
    private(set) var pending: Work?

    mutating func offer(_ work: Work) -> Work? {
        if self.isCentral {
            self.pending = nil
            return work
        }
        self.pending = work
        return nil
    }

    mutating func centralityUpdated(_ isCentral: Bool) -> Work? {
        self.isCentral = isCentral
        if isCentral, let work = self.pending {
            self.pending = nil
            return work
        }
        return nil
    }

    mutating func discardPending() {
        self.pending = nil
    }
}
