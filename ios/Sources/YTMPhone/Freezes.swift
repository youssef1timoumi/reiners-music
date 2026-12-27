import UIKit

/// Notes when the screen stood still, and for how long, in a small file on this iPhone:
/// where to look when the app feels slow. It holds no song and no name, and is sent nowhere.
final class Freezes: @unchecked Sendable {
    static let shared = Freezes()
    private let lock = NSLock()
    private var active = false
    private var place = ""
    private var started = false
    private static var file: URL { URL.applicationSupportDirectory.appending(path: "freezes.txt") }

    @MainActor func watch(active: Bool) {
        let start = lock.withLock {
            self.active = active
            defer { started = true }
            return !started
        }
        guard start else { return }
        let thread = Thread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 0.25)
                guard lock.withLock({ self.active }) else { continue }
                let answered = DispatchSemaphore(value: 0)
                let asked = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let took = ProcessInfo.processInfo.systemUptime - asked
                // One that began on screen and ended off it is iOS putting the app to sleep.
                let (on, place) = lock.withLock { (self.active, self.place) }
                if on, took > 0.3 { note(took, place) }
            }
        }
        thread.name = "freezes"
        thread.qualityOfService = .utility
        thread.start()
    }

    func at(_ place: String) { lock.withLock { self.place = place } }

    private func note(_ took: Double, _ place: String) {
        let old = (try? String(contentsOf: Self.file, encoding: .utf8))?.split(separator: "\n").suffix(199).map(String.init) ?? []
        let line = "\(Date().ISO8601Format()) \(String(format: "%.2f", took)) s, \(place)"
        try? (old + [line]).joined(separator: "\n").write(to: Self.file, atomically: true, encoding: .utf8)
    }
}
