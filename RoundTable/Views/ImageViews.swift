import AppKit
import ImageIO
import SwiftUI

nonisolated enum ImagePaths {
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg"]

    static func isImage(_ path: String) -> Bool {
        extensions.contains((normalize(path) as NSString).pathExtension.lowercased())
    }

    /// file:// URLs, ~ and percent-encoding → a plain absolute path.
    static func normalize(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>")))
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? String(path.dropFirst(7)) }
        path = path.removingPercentEncoding ?? path
        return (path as NSString).expandingTildeInPath
    }

    /// Paths of local images embedded with ![alt](path).
    static func inMarkdown(_ text: String) -> [String] {
        text.matches(of: /!\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)/).map { String($0.1) }
            .filter { normalize($0).hasPrefix("/") && isImage($0) }
    }
}

/// A local image shown in the conversation: click opens it, drag it out, right-click for more.
struct ImageThumbnail: View {
    var path: String
    var caption: String = ""
    var maxHeight: CGFloat = 320
    var maxWidth: CGFloat = 560
    @State private var image: NSImage?

    var body: some View {
        let url = URL(fileURLWithPath: ImagePaths.normalize(path))
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let image {
                    // Sized to the picture itself, so the rounded border hugs it.
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                        .fixedSize(horizontal: false, vertical: false)
                } else {
                    Rectangle().fill(Color.secondary.opacity(0.1))
                        .overlay(ProgressView().controlSize(.small))
                        .frame(width: min(220, maxWidth), height: min(160, maxHeight))
                }
            }
            .clipShape(.rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.2)))
            .contentShape(.rect)
            .onTapGesture { NSWorkspace.shared.open(url) }
            .draggable(url)
            .contextMenu {
                Button("Open") { NSWorkspace.shared.open(url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Copy Image") {
                    if let image { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image]) }
                }
            }
            .help("Click to open · drag to use elsewhere")
            if !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: maxWidth, alignment: .leading)
            }
        }
        .task(id: path) { image = await Self.load(url, maxPixel: 1400) }
    }

    /// Downsampled loading, so large PNGs don't use much memory.
    static func load(_ url: URL, maxPixel: Int) async -> NSImage? {
        await Task.detached(priority: .utility) { () -> NSImage? in
            if url.pathExtension.lowercased() == "svg" { return NSImage(contentsOf: url) }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixel]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
    }
}

/// The latest images on a board card, as small squares.
struct ImageStrip: View {
    var paths: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(paths, id: \.self) { path in
                ImageThumbnail(path: path, maxHeight: 64, maxWidth: 96)

            }
            Spacer(minLength: 0)
        }
    }
}
