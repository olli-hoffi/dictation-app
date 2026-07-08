import Foundation

/// Live-reload watcher for config.json + snippets.json (PRD SettingsStore/SnippetEngine).
///
/// Two layers, because editors save differently: the directory source catches atomic replaces
/// (write-temp-then-rename, what most editors and our own saves do), the per-file sources catch
/// in-place writes (nano, shell redirection). File descriptors go stale when a file is replaced,
/// so file sources are re-armed after every event. Debounced; callback on the main queue.
final class DirectoryWatcher {
    private let files: [URL]
    private let onChange: () -> Void
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSources: [DispatchSourceFileSystemObject] = []
    private var pending: DispatchWorkItem?

    init?(directory: URL, files: [URL] = [], onChange: @escaping () -> Void) {
        self.files = files
        self.onChange = onChange

        let dirDescriptor = open(directory.path, O_EVTONLY)
        guard dirDescriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirDescriptor, eventMask: [.write], queue: .main)
        source.setEventHandler { [weak self] in self?.fire() }
        source.setCancelHandler { close(dirDescriptor) }
        source.resume()
        directorySource = source

        armFileSources()
    }

    deinit {
        directorySource?.cancel()
        fileSources.forEach { $0.cancel() }
    }

    private func fire() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.armFileSources()   // replaced files leave stale descriptors behind
            self.onChange()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func armFileSources() {
        fileSources.forEach { $0.cancel() }
        fileSources = files.compactMap { file in
            let descriptor = open(file.path, O_EVTONLY)
            guard descriptor >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .extend, .delete, .rename],
                queue: .main)
            source.setEventHandler { [weak self] in self?.fire() }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            return source
        }
    }
}
