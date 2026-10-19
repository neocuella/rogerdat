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
    @State private var hovering = false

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
            // Under the pointer: a lit border and an "open" mark in the corner, so it reads as clickable.
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(hovering ? Phosphor.lit.opacity(0.7) : Color.secondary.opacity(0.2), lineWidth: hovering ? 1.5 : 1))
            .overlay(alignment: .topTrailing) {
                if hovering, image != nil {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Phosphor.screenOff)
                        .frame(width: 20, height: 20)
                        .background(Phosphor.lit, in: .rect(cornerRadius: 5))
                        .padding(6)
                        .transition(.opacity)
                }
            }
            .brightness(hovering ? 0.04 : 0)
            .contentShape(.rect)
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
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
