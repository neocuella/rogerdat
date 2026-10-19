import Foundation

/// Calls back (on the main actor) when a file is written to. If the file is replaced (written anew and moved
/// into place), it's watched again at the same path.
final class FileWatcher {
    private let url: URL
    private let onChange: @MainActor () -> Void
    private var source: DispatchSourceFileSystemObject?

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.url = url
        self.onChange = onChange
        open()
    }

    deinit { source?.cancel() }

    private func open() {
        source?.cancel()
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.source?.data else { return }
                if event.contains(.delete) || event.contains(.rename) {
                    // Replaced: pick up the new file once it's there.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.open() }
                }
                self.onChange()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }
}
