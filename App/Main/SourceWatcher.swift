import CoreServices
import Foundation

/// One stream for enabled sources. The callback never reads the changed files.
@MainActor final class SourceWatcher {
    typealias Delivery = @MainActor (Set<URL>?) -> Void
    private final class Target {
        weak var owner: SourceWatcher?
        init(_ owner: SourceWatcher) { self.owner = owner }
    }
    private final class Stream {
        let ref: FSEventStreamRef
        init(_ ref: FSEventStreamRef) { self.ref = ref }
        deinit { FSEventStreamStop(ref); FSEventStreamInvalidate(ref); FSEventStreamRelease(ref) }
    }
    private var stream: Stream?
    private var debounce: Task<Void, Never>?
    private var pending: Set<URL> = []
    private var fullScan = false
    private var roots: Set<String> = []
    private var delivery: Delivery?
    private var interested: @MainActor (URL) -> Bool = { _ in true }
    private var burstStart: ContinuousClock.Instant?

    func observe(_ urls: [URL], interested: @escaping @MainActor (URL) -> Bool, delivery: @escaping Delivery) {
        self.delivery = delivery
        self.interested = interested
        let next = Set(urls.map { url -> String in
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue {
                return url.deletingLastPathComponent().standardizedFileURL.path
            }
            return url.standardizedFileURL.path
        })
        guard next != roots else { return }
        stop()
        roots = next
        guard !next.isEmpty else { return }
        let target = Target(self)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(target).toOpaque(),
            retain: { pointer in _ = Unmanaged<Target>.fromOpaque(pointer!).retain(); return pointer },
            release: { pointer in Unmanaged<Target>.fromOpaque(pointer!).release() }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, context, count, paths, flags, _ in
            guard let context else { return }
            let strings = paths.assumingMemoryBound(to: UnsafeMutablePointer<CChar>?.self)
            let dropped = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
            var changed: Set<URL> = [], reset = false
            for index in 0..<count {
                if flags[index] & dropped != 0 { reset = true }
                if let path = strings[index] { changed.insert(URL(fileURLWithPath: String(cString: path))) }
            }
            // The stream is bound to the main dispatch queue below.
            MainActor.assumeIsolated {
                Unmanaged<Target>.fromOpaque(context).takeUnretainedValue().owner?.receive(changed, full: reset)
            }
        }
        // Watch the configured paths. WatchRoot also opens every ancestor for each
        // root, exhausting the process file limit for deep, overlapping layouts.
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let ref = withExtendedLifetime(target, {
            FSEventStreamCreate(nil, callback, &context, Array(next) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags)
        }) else { return }
        stream = Stream(ref)
        FSEventStreamSetDispatchQueue(ref, .main)
        if !FSEventStreamStart(ref) { stop() }
    }

    private func receive(_ paths: Set<URL>, full: Bool) {
        let relevant = paths.filter(interested)
        let rescan = full || paths.contains { roots.contains($0.standardizedFileURL.path) }
        guard rescan || !relevant.isEmpty else { return }
        pending.formUnion(relevant)
        fullScan = fullScan || rescan
        if pending.count > 4_096 { pending.removeAll(); fullScan = true }
        let start = burstStart ?? .now
        burstStart = start
        debounce?.cancel()
        debounce = Task { [weak self] in
            // Keep ordinary changes debounced; continuous writes still reach the UI.
            let burstDeadline = start.advanced(by: .seconds(6))
            let quietDeadline = ContinuousClock.now.advanced(by: .seconds(3))
            do { try await Task.sleep(until: min(burstDeadline, quietDeadline), clock: .continuous) } catch { return }
            guard let self else { return }
            let paths = pending, rescan = fullScan
            pending.removeAll(); fullScan = false; burstStart = nil
            delivery?(rescan ? nil : paths)
        }
    }

    func stop() {
        debounce?.cancel()
        stream = nil; roots = []; pending = []; fullScan = false; burstStart = nil
    }
}
