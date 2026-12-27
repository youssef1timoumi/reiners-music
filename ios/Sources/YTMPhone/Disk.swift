import Foundation

/// Files written off the main thread, so saving never holds up the screen. One changed
/// again before its turn is written once, as it is by then.
final class Disk: @unchecked Sendable {
    static let shared = Disk()

    private struct Change {
        let number: Int
        let data: @Sendable () -> Data?
    }

    private let queue = DispatchQueue(label: "disk", qos: .utility)
    private let lock = NSLock()
    /// Until they're on disk, reads come from here.
    private var changes: [URL: Change] = [:]
    private var count = 0

    func write(_ value: some Encodable & Sendable, to url: URL) {
        let first = lock.withLock {
            count += 1
            return changes.updateValue(Change(number: count) { try? JSONEncoder().encode(value) }, forKey: url) == nil
        }
        if first { queue.asyncAfter(deadline: .now() + 0.25) { self.save(url) } }
    }

    func read<T: Decodable>(_ url: URL, as type: T.Type = T.self) -> T? {
        let change = lock.withLock { changes[url] }
        guard let data = change.map({ $0.data() }) ?? (try? Data(contentsOf: url)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func has(_ url: URL) -> Bool {
        lock.withLock { changes[url] != nil } || FileManager.default.fileExists(atPath: url.path)
    }

    func remove(_ urls: [URL]) {
        lock.withLock { for url in urls { changes[url] = nil } }
        queue.async {
            // Written again since: that one stays.
            for url in urls where self.lock.withLock({ self.changes[url] == nil }) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Everything on disk now: the app may be closed any moment.
    func flush() {
        queue.sync { for url in lock.withLock({ Array(changes.keys) }) { save(url) } }
    }

    private func save(_ url: URL) {
        while let change = lock.withLock({ changes[url] }) {
            try? change.data()?.write(to: url, options: .atomic)
            let done = lock.withLock {
                guard changes[url]?.number == change.number else { return false }
                changes[url] = nil
                return true
            }
            if done { return }
        }
    }
}
