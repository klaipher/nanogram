import Foundation
import SwiftSignalKit
import ManagedFile

public final class MediaBoxFileManager {
    public enum Mode {
        case read
        case readwrite
    }
    
    public enum AccessError: Error {
        case generic
    }
    
    final class Item {
        final class Accessor {
            private let file: ManagedFile
            
            init(file: ManagedFile) {
                self.file = file
            }
            
            func write(_ data: UnsafeRawPointer, count: Int) -> Int {
                return self.file.write(data, count: count)
            }
            
            func read(_ data: UnsafeMutableRawPointer, _ count: Int) -> Int {
                return self.file.read(data, count)
            }
            
            func readData(count: Int) -> Data {
                return self.file.readData(count: count)
            }
            
            func seek(position: Int64) -> Bool {
                return self.file.seek(position: position)
            }
        }
        
        weak var manager: MediaBoxFileManager?
        let path: String
        let mode: Mode
        
        weak var context: ItemContext?
        /// Whether this item had a handle before. A handle that the manager evicted is opened again on the next
        /// access: that is a re-open.
        private var hadContext = false
        
        init(manager: MediaBoxFileManager, path: String, mode: Mode) {
            self.manager = manager
            self.path = path
            self.mode = mode
        }
        
        deinit {
            if let manager = self.manager, let context = self.context {
                manager.discardItemContext(context: context)
            }
        }
        
        func access(_ f: (Accessor) throws -> Void) throws {
            if let context = self.context {
                self.manager?.noteUse(of: context)
                try f(Accessor(file: context.file))
            } else {
                if let manager = self.manager {
                    if let context = manager.takeContext(path: self.path, mode: self.mode, isReopen: self.hadContext) {
                        self.context = context
                        self.hadContext = true
                        try f(Accessor(file: context.file))
                    } else {
                        throw AccessError.generic
                    }
                } else {
                    throw AccessError.generic
                }
            }
        }
        
        func sync() {
            if let context = self.context {
                context.sync()
            }
        }
        
        func barrierSync() {
            if let context = self.context {
                context.barrierSync()
            }
        }
        
        func closeFile() {
            if let manager = self.manager, let context = self.context {
                manager.discardItemContext(context: context)
            }
            self.context = nil
            // Closed on purpose, not evicted: the next access is not counted as a re-open.
            self.hadContext = false
        }
    }
    
    final class ItemContext {
        let id: Int
        let path: String
        let mode: Mode
        let file: ManagedFile
        /// Position in the manager's use order; the handle with the lowest one is evicted first.
        var lastUse: Int = 0
        
        private var isDisposed: Bool = false
        
        init?(id: Int, path: String, mode: Mode) {
            let mappedMode: ManagedFile.Mode
            switch mode {
            case .read:
                mappedMode = .read
            case .readwrite:
                mappedMode = .readwrite
            }
            
            guard let file = ManagedFile(queue: nil, path: path, mode: mappedMode) else {
                return nil
            }
            self.file = file
            
            self.id = id
            self.path = path
            self.mode = mode
        }
        
        deinit {
            assert(self.isDisposed)
        }
        
        func dispose() {
            if !self.isDisposed {
                self.isDisposed = true
                self.file._unsafeClose()
            } else {
                assertionFailure()
            }
        }
        
        func sync() {
            self.file.sync()
        }
        
        func barrierSync() {
            self.file.barrierSync()
        }
    }
    
    private let queue: Queue?
    private var contexts: [Int: ItemContext] = [:]
    private var nextItemId: Int = 0
    private var useCounter: Int = 0
    private let maxOpenFiles: Int
    /// Number of files opened so far (for tests).
    private(set) var openedFileCount: Int = 0
    /// Number of files opened again after their handle was evicted (for tests).
    var reopenedFileCount: Int {
        return self.stats.reopened
    }
    private var stats = MediaBoxFileManagerStats()
    /// Number of files open right now (for tests).
    var currentlyOpenFileCount: Int {
        return self.contexts.count
    }
    
    public init(queue: Queue?) {
        self.queue = queue
        self.maxOpenFiles = 16
    }
    
    /// Items must be released on the manager's queue. Takes over `item` and releases it there.
    /// No other strong reference may be held by the caller, or the last release could still
    /// happen on the calling thread.
    func releaseOnQueue(_ item: inout Item?) {
        guard item != nil, let queue = self.queue, !queue.isCurrent() else {
            item = nil
            return
        }
        let unmanaged = Unmanaged.passRetained(item!)
        item = nil
        queue.async {
            unmanaged.release()
        }
    }
    
    func open(path: String, mode: Mode) -> Item? {
        if let queue = self.queue {
            assert(queue.isCurrent())
        }
        
        return Item(manager: self, path: path, mode: mode)
    }
    
    private func takeContext(path: String, mode: Mode, isReopen: Bool) -> ItemContext? {
        if let queue = self.queue {
            assert(queue.isCurrent())
        }
        
        if self.contexts.count > self.maxOpenFiles {
            if let leastRecentlyUsed = self.contexts.values.min(by: { $0.lastUse < $1.lastUse }) {
                self.discardItemContext(context: leastRecentlyUsed)
            }
        }
        
        let id = self.nextItemId
        self.nextItemId += 1
        let context = ItemContext(id: id, path: path, mode: mode)
        if let context {
            self.noteUse(of: context)
        }
        if context != nil {
            self.openedFileCount += 1
            self.stats.noteOpen(isReopen: isReopen)
            if isReopen {
                NanogramSignposts.event(PerformanceSignpostName.mediaBoxReopen)
            }
            if let line = self.stats.takeLogLine(now: Date().timeIntervalSince1970, currentlyOpen: self.contexts.count + 1) {
                postboxLog(line)
            }
        }
        self.contexts[id] = context
        return context
    }
    
    fileprivate func noteUse(of context: ItemContext) {
        self.useCounter += 1
        context.lastUse = self.useCounter
    }
    
    private func discardItemContext(context: ItemContext) {
        if let queue = self.queue {
            assert(queue.isCurrent())
        }
        
        if let context = self.contexts.removeValue(forKey: context.id) {
            context.dispose()
        }
    }
}

