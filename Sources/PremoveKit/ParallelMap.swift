import Foundation

/// Runs `body` on every element at the same time and returns the results in
/// the input's order.
///
/// For calls that mostly WAIT, such as Accessibility reads of apps that answer
/// slowly. Measured: right after a desktop switch several apps each
/// took the full 2s Accessibility timeout, and reading them one after another
/// made a single desktop's scan take 13–50s.
public enum ParallelMap {
    public static func map<T, U>(_ items: [T], _ body: (T) -> U) -> [U] {
        guard items.count > 1 else { return items.map(body) }
        var results = [U?](repeating: nil, count: items.count)
        let lock = NSLock()
        // One task per item rather than concurrentPerform, which runs only as
        // many at once as there are CPU cores: these calls mostly wait, so
        // twenty slow apps would still queue up behind each other.
        let group = DispatchGroup()
        withoutActuallyEscaping(body) { body in
            for index in items.indices {
                DispatchQueue.global(qos: .userInitiated).async(group: group) {
                    let value = body(items[index])
                    lock.lock(); results[index] = value; lock.unlock()
                }
            }
            group.wait()
        }
        return results.map { $0! }
    }

    /// Runs `first` here and `second` on another thread at the same time,
    /// and returns when both are done. An error from either is rethrown
    /// after both have finished, `first`'s before `second`'s, so nothing is
    /// still running when the caller sees it.
    public static func both<A, B>(_ first: () throws -> A, _ second: () throws -> B) throws -> (A, B) {
        var other: Result<B, Error>?
        let group = DispatchGroup()
        let mine: Result<A, Error> = withoutActuallyEscaping(second) { second in
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                other = Result { try second() }
            }
            let result = Result { try first() }
            group.wait()
            return result
        }
        return (try mine.get(), try other!.get())
    }
}
