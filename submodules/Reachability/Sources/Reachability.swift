import Foundation
import SwiftSignalKit

import Network

#if canImport(LegacyReachability)
import LegacyReachability

private final class WrappedLegacyReachability: NSObject {
    @objc private static func threadImpl() {
        while true {
            RunLoop.current.run(until: .distantFuture)
        }
    }
    
    private static let thread: Thread = {
        let thread = Thread(target: WrappedLegacyReachability.self, selector: #selector(WrappedLegacyReachability.threadImpl), object: nil)
        thread.start()
        return thread
    }()
    
    @objc private static func dispatchOnThreadImpl(_ f: @escaping () -> Void) {
        f()
    }
    
    private static func dispatchOnThread(_ f: @escaping @convention(block) () -> Void) {
        WrappedLegacyReachability.perform(#selector(WrappedLegacyReachability.dispatchOnThreadImpl(_:)), on: WrappedLegacyReachability.thread, with: f, waitUntilDone: false)
    }
    
    private let reachability: LegacyReachability
    
    let value: ValuePromise<Reachability.NetworkType>
    
    override init() {
        assert(Thread.current === WrappedLegacyReachability.thread)
        self.reachability = LegacyReachability.forInternetConnection()
        let type: Reachability.NetworkType
        switch self.reachability.currentReachabilityStatus() {
            case NotReachable:
                type = .none
            case ReachableViaWiFi:
                type = .wifi
            case ReachableViaWWAN:
                type = .cellular
            default:
                type = .none
        }
        self.value = ValuePromise<Reachability.NetworkType>(type)
        
        super.init()
        
        self.reachability.reachabilityChanged = { [weak self] status in
            WrappedLegacyReachability.dispatchOnThread {
                guard let strongSelf = self else {
                    return
                }
                let internalNetworkType: Reachability.NetworkType
                switch status {
                    case NotReachable:
                        internalNetworkType = .none
                    case ReachableViaWiFi:
                        internalNetworkType = .wifi
                    case ReachableViaWWAN:
                        internalNetworkType = .cellular
                    default:
                        internalNetworkType = .none
                }
                strongSelf.value.set(internalNetworkType)
            }
        }
        self.reachability.startNotifier()
    }
    
    private static var valueRef: Unmanaged<WrappedLegacyReachability>?
    
    static func withInstance(_ f: @escaping (WrappedLegacyReachability) -> Void) {
        WrappedLegacyReachability.dispatchOnThread {
            if self.valueRef == nil {
                self.valueRef = Unmanaged.passRetained(WrappedLegacyReachability())
            }
            if let valueRef = self.valueRef {
                let value = valueRef.takeUnretainedValue()
                f(value)
            }
        }
    }
}
#endif

@available(iOSApplicationExtension 12.0, iOS 12.0, macOS 14.0, *)
private final class PathMonitor {
    private let queue: Queue
    private let monitor: NWPathMonitor
    
    let networkType = Promise<Reachability.NetworkType>()
    let isConstrained = Promise<Bool>()
    let isExpensive = Promise<Bool>()
    
    init(queue: Queue) {
        self.queue = queue
        self.monitor = NWPathMonitor()
        
        self.monitor.pathUpdateHandler = { [weak self] path in
            queue.async {
                guard let strongSelf = self else {
                    return
                }
                let networkType: Reachability.NetworkType
                if path.status == .satisfied {
                    if path.usesInterfaceType(.cellular) {
                        networkType = .cellular
                    } else {
                        networkType = .wifi
                    }
                } else {
                    networkType = .none
                }
                
                strongSelf.networkType.set(.single(networkType))
                strongSelf.isConstrained.set(.single(pathIsConstrained(path)))
                strongSelf.isExpensive.set(.single(path.isExpensive))
            }
        }
        
        self.monitor.start(queue: self.queue.queue)
        
        let networkType: Reachability.NetworkType
        let path = self.monitor.currentPath
        if path.status == .satisfied {
            if path.usesInterfaceType(.cellular) {
                networkType = .cellular
            } else {
                networkType = .wifi
            }
        } else {
            networkType = .none
        }
        
        self.networkType.set(.single(networkType))
        self.isConstrained.set(.single(pathIsConstrained(path)))
        self.isExpensive.set(.single(path.isExpensive))
    }
}

// Low Data Mode.
@available(iOSApplicationExtension 12.0, iOS 12.0, macOS 14.0, *)
private func pathIsConstrained(_ path: NWPath) -> Bool {
    if #available(iOSApplicationExtension 13.0, iOS 13.0, *) {
        return path.isConstrained
    } else {
        return false
    }
}

@available(iOSApplicationExtension 12.0, iOS 12.0, macOS 14.0, *)
private final class SharedPathMonitor {
    static let queue = Queue()
    static let impl = QueueLocalObject<PathMonitor>(queue: queue, generate: {
        return PathMonitor(queue: queue)
    })
}

public enum Reachability {
    public enum NetworkType: Equatable {
        case none
        case wifi
        case cellular
    }
    
    public static var networkType: Signal<NetworkType, NoError> {
        #if canImport(LegacyReachability)
        guard #available(iOSApplicationExtension 12.0, iOS 12.0, macOS 14.0, *) else {
            return Signal { subscriber in
                let disposable = MetaDisposable()

                WrappedLegacyReachability.withInstance({ impl in
                    disposable.set(impl.value.get().start(next: { next in
                        subscriber.putNext(next)
                    }))
                })

                return disposable
            }
            |> distinctUntilChanged
        }
        #endif
        return Signal { subscriber in
            let disposable = MetaDisposable()

            SharedPathMonitor.impl.with { impl in
                disposable.set(impl.networkType.get().start(next: { value in
                    subscriber.putNext(value)
                }))
            }

            return disposable
        }
        |> distinctUntilChanged
    }

    // True while the current path is in Low Data Mode.
    public static var isConstrained: Signal<Bool, NoError> {
        #if canImport(LegacyReachability)
        guard #available(iOSApplicationExtension 12.0, iOS 12.0, macOS 14.0, *) else {
            return .single(false)
        }
        #endif
        return Signal { subscriber in
            let disposable = MetaDisposable()

            SharedPathMonitor.impl.with { impl in
                disposable.set(impl.isConstrained.get().start(next: { value in
                    subscriber.putNext(value)
                }))
            }

            return disposable
        }
        |> distinctUntilChanged
    }

    public static var isExpensive: Signal<Bool, NoError> {
        #if canImport(LegacyReachability)
        guard #available(iOSApplicationExtension 12.0, iOS 12.0, macOS 14.0, *) else {
            return .single(false)
        }
        #endif
        return Signal { subscriber in
            let disposable = MetaDisposable()

            SharedPathMonitor.impl.with { impl in
                disposable.set(impl.isExpensive.get().start(next: { value in
                    subscriber.putNext(value)
                }))
            }

            return disposable
        }
        |> distinctUntilChanged
    }
}
