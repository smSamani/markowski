import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image the user attached to a prompt.
///
/// The payload is kept as already-encoded bytes plus its MIME type, because
/// that is exactly what both provider APIs want (base64 inline data). The
/// thumbnail is derived once, at attach time, so scrolling the conversation
/// never decodes the full-size image again.
struct AIImageAttachment: Identifiable, Equatable, Codable {
    let id: UUID
    let fileName: String
    let mimeType: String
    let data: Data
    let pixelSize: CGSize
    let thumbnail: NSImage?

    init(
        id: UUID = UUID(),
        fileName: String,
        mimeType: String,
        data: Data,
        pixelSize: CGSize,
        thumbnail: NSImage?
    ) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.data = data
        self.pixelSize = pixelSize
        self.thumbnail = thumbnail
    }

    // `NSImage` isn't `Codable`, and it doesn't need to be: the thumbnail is
    // derived from `data`, so it is rebuilt rather than stored.
    private enum CodingKeys: String, CodingKey {
        case id, fileName, mimeType, data, pixelSize
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fileName = try container.decode(String.self, forKey: .fileName)
        mimeType = try container.decode(String.self, forKey: .mimeType)
        data = try container.decode(Data.self, forKey: .data)
        pixelSize = try container.decode(CGSize.self, forKey: .pixelSize)
        thumbnail = NSImage(data: data)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(fileName, forKey: .fileName)
        try container.encode(mimeType, forKey: .mimeType)
        try container.encode(data, forKey: .data)
        try container.encode(pixelSize, forKey: .pixelSize)
    }

    var base64: String { data.base64EncodedString() }

    var byteCountDescription: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    var dimensionsDescription: String {
        "\(Int(pixelSize.width)) × \(Int(pixelSize.height))"
    }

    static func == (lhs: AIImageAttachment, rhs: AIImageAttachment) -> Bool {
        lhs.id == rhs.id
    }
}

/// Long pasted text, held beside the prompt instead of dumped into it.
///
/// Pasting a whole article into the composer buries the actual question and
/// makes the field unusable, so anything past `pasteThreshold` becomes a
/// numbered chip the user can open, read, and edit.
struct PastedTextItem: Identifiable, Equatable {
    let id: UUID
    /// 1-based, shown as "Pasted text 1". Stays stable when earlier chips are
    /// removed so the label never renumbers under the user.
    let number: Int
    var text: String

    init(id: UUID = UUID(), number: Int, text: String) {
        self.id = id
        self.number = number
        self.text = text
    }

    var title: String { "Pasted text \(number)" }

    var lineCount: Int {
        text.components(separatedBy: .newlines).count
    }

    var summary: String {
        "\(lineCount) lines · \(text.count) chars"
    }

    var previewLine: String {
        text
            .components(separatedBy: .newlines)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }
}

enum PromptAttachmentLimits {
    /// Below this a paste is just typing — inserting it inline is what the
    /// user expects. Above it, the composer would become unreadable.
    static let pasteThreshold = 320
    static let pasteLineThreshold = 8

    /// Providers reject very large inline images and bill by pixels, so cap
    /// the long edge. Screenshots are usually far above this.
    static let maximumImageDimension: CGFloat = 1568
    static let maximumImageBytes = 5 * 1024 * 1024

    static func shouldBecomeChip(_ text: String) -> Bool {
        text.count > pasteThreshold
            || text.components(separatedBy: .newlines).count > pasteLineThreshold
    }
}

/// Turns arbitrary image input — a file, a drag, a clipboard paste — into an
/// `AIImageAttachment` sized for a provider.
enum ImageAttachmentLoader {
    enum LoadError: LocalizedError {
        case unreadable(String)
        case tooLarge(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name):
                return "“\(name)” couldn’t be read as an image."
            case .tooLarge(let name):
                return "“\(name)” is too large to send even after downscaling."
            }
        }
    }

    static let supportedTypes: [UTType] = [.png, .jpeg, .gif, .bmp, .tiff, .webP, .heic, .heif]

    static func isSupported(url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else {
            return false
        }
        return supportedTypes.contains { type.conforms(to: $0) }
    }

    enum Input {
        case file(URL)
        case bytes(Data, name: String)

        var name: String {
            switch self {
            case .file(let url): return url.lastPathComponent
            case .bytes(_, let name): return name
            }
        }
    }

    // Finder may provide both a URL and an icon. Prefer local file contents,
    // never fetch a network URL copied as text, and consume one format per item.
    @MainActor
    static func pastedImages(from pasteboard: NSPasteboard) -> [Input] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            if let path = item.string(forType: .fileURL), let url = URL(string: path), url.isFileURL {
                return isSupported(url: url) ? .file(url) : nil
            }
            for type in supportedTypes {
                let format = NSPasteboard.PasteboardType(type.identifier)
                if item.types.contains(format), let data = item.data(forType: format), !data.isEmpty {
                    return .bytes(data, name: "Pasted image." + (type.preferredFilenameExtension ?? "png"))
                }
            }
            return nil
        }
    }

    static func load(from url: URL) async throws -> AIImageAttachment {
        try await load(.file(url))
    }

    static func load(from image: NSImage, fileName: String = "Pasted image.png") async throws -> AIImageAttachment {
        guard let data = image.tiffRepresentation else { throw LoadError.unreadable(fileName) }
        return try await load(.bytes(data, name: fileName))
    }

    /// Decode directly at provider size, without creating a full-size NSImage
    /// on the UI thread. ImageIO also applies camera orientation.
    static func load(_ input: Input) async throws -> AIImageAttachment {
        try await Task.detached(priority: .userInitiated) {
            let source: CGImageSource?
            var scopedURL: URL?
            defer { scopedURL?.stopAccessingSecurityScopedResource() }
            switch input {
            case .file(let url):
                guard url.isFileURL else { throw LoadError.unreadable(input.name) }
                if url.startAccessingSecurityScopedResource() { scopedURL = url }
                source = CGImageSourceCreateWithURL(url as CFURL, nil)
            case .bytes(let data, _):
                source = CGImageSourceCreateWithData(data as CFData, nil)
            }
            guard let source, CGImageSourceGetCount(source) > 0,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else {
                throw LoadError.unreadable(input.name)
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), Int(PromptAttachmentLimits.maximumImageDimension)),
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw LoadError.unreadable(input.name)
            }

            let bitmap = NSBitmapImageRep(cgImage: preview)
            guard var data = bitmap.representation(using: .png, properties: [:]) else {
                throw LoadError.unreadable(input.name)
            }
            var mime = "image/png"
            if data.count > PromptAttachmentLimits.maximumImageBytes {
                guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.82]),
                      jpeg.count <= PromptAttachmentLimits.maximumImageBytes else { throw LoadError.tooLarge(input.name) }
                data = jpeg
                mime = "image/jpeg"
            }
            return AIImageAttachment(fileName: input.name, mimeType: mime, data: data,
                pixelSize: CGSize(width: width, height: height), thumbnail: NSImage(cgImage: preview, size: .zero))
        }.value
    }
}
