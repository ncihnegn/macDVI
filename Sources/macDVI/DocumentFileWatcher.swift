import Foundation

struct DocumentFileSnapshot: Equatable {
    let exists: Bool
    let modificationDate: Date?
    let fileSize: Int64?
    let inode: UInt64?

    static func snapshot(of url: URL) -> DocumentFileSnapshot {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        var st = stat()
        if stat(path, &st) == 0 {
            let modDate = Date(
                timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)
                    + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000
            )
            return DocumentFileSnapshot(
                exists: true,
                modificationDate: modDate,
                fileSize: st.st_size,
                inode: UInt64(st.st_ino)
            )
        } else {
            return DocumentFileSnapshot(
                exists: false,
                modificationDate: nil,
                fileSize: nil,
                inode: nil
            )
        }
    }
}

final class DocumentFileWatcher {
    let url: URL
    let path: String
    let directoryPath: String

    var debounceInterval: TimeInterval
    var onChange: (() -> Void)?

    private var fileDescriptor: Int32 = -1
    private var fileSource: DispatchSourceFileSystemObject?
    private var dirDescriptor: Int32 = -1
    private var dirSource: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private let queue: DispatchQueue
    private(set) var lastKnownSnapshot: DocumentFileSnapshot
    private(set) var isWatching: Bool = false

    init(url: URL, debounceInterval: TimeInterval = 0.25, queue: DispatchQueue? = nil) {
        self.url = url
        self.path = url.standardizedFileURL.resolvingSymlinksInPath().path
        self.directoryPath = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        self.debounceInterval = debounceInterval
        self.queue = queue ?? DispatchQueue(label: "com.macDVI.filewatcher.\(UUID().uuidString)", qos: .utility)
        self.lastKnownSnapshot = DocumentFileSnapshot.snapshot(of: url)
    }

    deinit {
        stop()
    }

    func start() {
        guard !isWatching else { return }
        isWatching = true
        lastKnownSnapshot = DocumentFileSnapshot.snapshot(of: url)
        startFileWatcher()
        startDirWatcher()
    }

    func stop() {
        isWatching = false
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        stopFileWatcher()
        stopDirWatcher()
    }

    func updateSnapshot() {
        lastKnownSnapshot = DocumentFileSnapshot.snapshot(of: url)
    }

    private func startFileWatcher() {
        stopFileWatcher()
        guard isWatching else { return }
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        fileDescriptor = descriptor

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .extend, .attrib],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            self?.scheduleCheck()
        }
        // The cancel handler runs asynchronously on `queue` and owns `descriptor`,
        // so it must close exactly that descriptor. A re-arm can finish opening a
        // replacement before this handler runs; closing `self.fileDescriptor` then
        // would close the new descriptor instead, leaving the replacement source
        // watching a dead descriptor and silently missing every later change.
        src.setCancelHandler {
            close(descriptor)
        }
        src.resume()
        self.fileSource = src
    }

    private func stopFileWatcher() {
        if let src = fileSource {
            src.cancel()
            fileSource = nil
            // Ownership of the descriptor moves to the cancel handler above.
            fileDescriptor = -1
        } else if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    private func startDirWatcher() {
        stopDirWatcher()
        guard isWatching else { return }
        let descriptor = open(directoryPath, O_EVTONLY)
        guard descriptor >= 0 else { return }
        dirDescriptor = descriptor

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .attrib, .rename],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            self?.scheduleCheck()
        }
        // See startFileWatcher: close this source's own descriptor, never the
        // property, which a re-arm may already have pointed at a new descriptor.
        src.setCancelHandler {
            close(descriptor)
        }
        src.resume()
        self.dirSource = src
    }

    private func stopDirWatcher() {
        if let src = dirSource {
            src.cancel()
            dirSource = nil
            // Ownership of the descriptor moves to the cancel handler above.
            dirDescriptor = -1
        } else if dirDescriptor >= 0 {
            close(dirDescriptor)
            dirDescriptor = -1
        }
    }

    private func scheduleCheck() {
        guard isWatching else { return }
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.check()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }

    private func check() {
        guard isWatching else { return }
        let currentSnapshot = DocumentFileSnapshot.snapshot(of: url)

        if currentSnapshot.exists {
            // If the file was replaced or recreated, re-arm the file descriptor
            if fileDescriptor < 0 || currentSnapshot.inode != lastKnownSnapshot.inode {
                startFileWatcher()
            }

            if currentSnapshot != lastKnownSnapshot {
                lastKnownSnapshot = currentSnapshot
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isWatching else { return }
                    self.onChange?()
                }
            }
        } else {
            // File might have been temporarily unlinked during build
            stopFileWatcher()
        }
    }
}
