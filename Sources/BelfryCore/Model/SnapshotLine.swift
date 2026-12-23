import Foundation

/// Snapshots built off the main thread, one at a time. What is asked for while one is being built
/// makes ONE more afterwards (`again`), also when the finished one is of no use any more (another
/// account was opened meanwhile): without that the new account's screens waited for their next event.
/// Call it from one thread (the main one); BUILD runs on the line's own queue, DONE and AGAIN on DELIVER.
public final class SnapshotLine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "belfry.snapshots", qos: .userInitiated)
    private let deliver: DispatchQueue
    public private(set) var building = false
    private var again: (() -> Void)?

    public init(deliver: DispatchQueue = .main) { self.deliver = deliver }

    public func run(_ build: @escaping () -> Derive, done: @escaping (Derive) -> Void, again next: @escaping () -> Void) {
        if building { again = next; return }
        building = true
        queue.async {
            // handed over once, never touched here again
            let job = Handed(build())
            self.deliver.async {
                self.building = false
                let next = self.again
                self.again = nil
                done(job.derive)
                next?()
            }
        }
    }

    private final class Handed: @unchecked Sendable {
        let derive: Derive
        init(_ d: Derive) { derive = d }
    }
}
