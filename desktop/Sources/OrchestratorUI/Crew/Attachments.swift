import AppKit
import ImageIO
import OrchestratorCore
import SwiftUI

/// Small pictures of files: a picture shrunk once and kept, any other file its icon.
@MainActor
enum Thumbs {
    private static let cache = NSCache<NSString, NSImage>()
    static let pictureKinds: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp"]

    static func isPicture(_ path: String) -> Bool { pictureKinds.contains((path as NSString).pathExtension.lowercased()) }

    /// Never the whole picture in memory: ImageIO reads only what the size needs.
    static func image(_ path: String, side: CGFloat) -> NSImage? {
        // Lines of a file (`path:3-9`) have the picture of their file.
        let path = FileReference.parse(path)?.path ?? path
        guard !path.isEmpty else { return nil }
        let key = "\(path)#\(Int(side))" as NSString
        if let kept = cache.object(forKey: key) { return kept }
        var made: NSImage?
        if isPicture(path), let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(side * 2),
            ]
            if let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                made = NSImage(cgImage: picture, size: NSSize(width: picture.width / 2, height: picture.height / 2))
            }
        }
        if made == nil, FileManager.default.fileExists(atPath: path) { made = NSWorkspace.shared.icon(forFile: path) }
        if let made { cache.setObject(made, forKey: key) }
        return made
    }
}

/// One file as a square: the picture, or the file's icon, or a sign while unknown.
struct Thumb: View {
    let path: String
    let side: CGFloat

    var body: some View {
        Group {
            if let image = Thumbs.image(path, side: side) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: Thumbs.isPicture(path) ? .fill : .fit)
            } else {
                Image(systemName: "photo").font(Crew.font(side * 0.4, 1)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.text.opacity(0.06))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 40 ? 10 : 6, style: .continuous))
    }
}

/// What goes with the message, above the text in the entry box. A chip comes off with its x.
struct AttachmentChips: View {
    @ObservedObject var model: AppModel
    @Environment(\.textScale) private var scale

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(model.attachments, id: \.self) { path in
                    HStack(spacing: 8) {
                        Thumb(path: path, side: 28 * scale)
                        SwiftUI.Text(Self.name(path)).font(Crew.small(scale)).foregroundStyle(Theme.text)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 160 * scale, alignment: .leading)
                        Button { model.detach(path) } label: {
                            Image(systemName: "xmark").font(Crew.font(9, scale, .bold)).foregroundStyle(Theme.muted)
                                .frame(width: 18 * scale, height: 18 * scale).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(Self.name(path))")
                    }
                    .padding(.leading, 4).padding(.trailing, 6).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous).fill(Theme.text.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous).strokeBorder(Theme.line, lineWidth: Crew.hair))
                    .help(path)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Attached: \(Self.name(path))")
                }
            }
        }
        .scrollIndicators(.never)
        .probe("attachments")
    }

    /// A pasted picture's own file name says nothing, so it is just a picture.
    static func name(_ path: String) -> String {
        let file = (path as NSString).lastPathComponent
        return file.hasPrefix("picture-") ? (Thumbs.isPicture(path) ? "Picture" : "File") : file
    }
}

/// The pictures and files a message took, on the right above what was said.
struct PictureStrip: View {
    let pictures: [String]
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(pictures.enumerated()), id: \.offset) { _, path in
                // In its own shape, as claude.ai shows it. A file that is not a picture,
                // or one not known yet, is a square.
                if Thumbs.isPicture(path), let image = Thumbs.image(path, side: 240 * scale), image.size.width > 0, image.size.height > 0 {
                    let fit = min(240 * scale / image.size.width, 140 * scale / image.size.height)
                    Image(nsImage: image).resizable()
                        .frame(width: image.size.width * fit, height: image.size.height * fit)
                        .clipShape(RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous))
                        .help(path)
                } else {
                    Thumb(path: path, side: 96 * scale).help(path)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pictures.count == 1 ? "1 picture" : "\(pictures.count) pictures")
    }
}
