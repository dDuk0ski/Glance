//
//  ChatAttachment.swift
//  Glance
//
//  Shelf items attached to a prompt, and how each kind of file is turned into
//  something the model can read.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A shelf item attached to a prompt.
struct ChatAttachment: Identifiable, Equatable {
    enum Payload: Equatable {
        case image(jpeg: Data)
        case pdf(Data)
        case text(String)
        /// Can't be sent. The reason is shown on the chip.
        case unsupported(String)
        /// From a saved conversation, where only the name was kept.
        case notSaved
    }

    /// The shelf item's ID, so the same item isn't attached twice.
    let id: UUID
    /// Shown on the chip.
    let name: String
    /// Sent to the model with the file.
    let fileName: String
    /// SF Symbol for the chip.
    let symbol: String
    /// Nil while the file is still being read.
    var payload: Payload?

    var isLoading: Bool { payload == nil }

    var isSendable: Bool {
        switch payload {
        case .image, .pdf, .text: true
        default: false
        }
    }

    var problem: String? {
        if case .unsupported(let reason) = payload { return reason }
        return nil
    }
}

enum AttachmentLoader {
    /// Text beyond this is cut off, so one big log file can't burn through credits.
    static let maxTextBytes = 100_000
    static let maxPDFBytes = 20_000_000
    static let maxImageBytes = 40_000_000
    /// Files of unknown type are read as text only if they're this small.
    static let maxSniffBytes = 2_000_000

    @MainActor
    static func attachment(for item: ShelfItem) -> ChatAttachment {
        switch item.kind {
        case .text(let string):
            let name = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return ChatAttachment(id: item.id, name: name, fileName: "snippet.txt", symbol: "text.quote", payload: .text(string))
        case .link(let url):
            return ChatAttachment(id: item.id, name: item.displayName, fileName: "link", symbol: "link", payload: .text("Link: \(url.absoluteString)"))
        case .file:
            let url = item.fileURL
            let fileName = url?.lastPathComponent ?? item.displayName
            return ChatAttachment(id: item.id, name: item.displayName, fileName: fileName, symbol: symbol(for: url), payload: nil)
        }
    }

    /// Reads a shelf file off the main thread.
    @MainActor
    static func load(_ item: ShelfItem) async -> ChatAttachment.Payload {
        guard case .file = item.kind else { return attachment(for: item).payload ?? .unsupported("Nothing to send") }
        guard let url = item.fileURL else { return .unsupported("File not found") }
        return await Task.detached(priority: .userInitiated) {
            url.accessSecurityScopedResource { payload(forFileAt: $0) }
        }.value
    }

    static func payload(forFileAt url: URL) -> ChatAttachment.Payload {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey, .fileSizeKey])
        if values?.isDirectory == true {
            return .unsupported("Folders can't be sent")
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            return .unsupported("Glance can't open this file")
        }
        let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension)
        let size = values?.fileSize ?? 0
        let ext = url.pathExtension.lowercased()

        // Links and text the shelf saved as files.
        if ext == "webloc", let link = webloc(at: url) {
            return .text("Link: \(link)")
        }
        if ext == "json", url.path.contains("TextBlocks"), let text = textBlock(at: url) {
            return .text(text)
        }

        if let type, type.conforms(to: .image) {
            guard size <= maxImageBytes else { return .unsupported("Image is too large") }
            guard let jpeg = downscaledJPEG(at: url) else { return .unsupported("Couldn't read this image") }
            return .image(jpeg: jpeg)
        }
        if let type, type.conforms(to: .pdf) {
            guard size <= maxPDFBytes else { return .unsupported("PDF is over 20 MB") }
            guard let data = try? Data(contentsOf: url) else { return .unsupported("Couldn't read this PDF") }
            return .pdf(data)
        }
        if let type, type.conforms(to: .text) || type.conforms(to: .sourceCode) {
            return readText(at: url, size: size) ?? .unsupported("Couldn't read this file as text")
        }
        // Unknown types (e.g. a Makefile or .env) are sent if they turn out to be plain text.
        if size <= maxSniffBytes, let text = readText(at: url, size: size) {
            return text
        }
        return .unsupported("Can't read this file type")
    }

    // MARK: - Readers

    private static func readText(at url: URL, size: Int) -> ChatAttachment.Payload? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxTextBytes) else { return nil }
        // Binary files have NUL bytes; text files practically never do.
        guard !data.prefix(8192).contains(0) else { return nil }
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        if size > maxTextBytes {
            text += "\n[… cut off here. The full file is \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).]"
        }
        return .text(text)
    }

    /// Same size limit as screenshots, so images cost about the same to send.
    private static func downscaledJPEG(at url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: ScreenCapture.maxLongEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    private static func webloc(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["URL"] as? String
    }

    private static func textBlock(at url: URL) -> String? {
        struct Block: Decodable { let content: String }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(Block.self, from: data))?.content
    }

    private static func symbol(for url: URL?) -> String {
        guard let url else { return "doc" }
        let type = UTType(filenameExtension: url.pathExtension)
        if url.hasDirectoryPath { return "folder" }
        if let type {
            if type.conforms(to: .image) { return "photo" }
            if type.conforms(to: .pdf) { return "doc.richtext" }
            if type.conforms(to: .sourceCode) { return "chevron.left.forwardslash.chevron.right" }
            if type.conforms(to: .text) { return "doc.text" }
        }
        return "doc"
    }
}
