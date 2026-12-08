import AppKit
import ImageIO
import UniformTypeIdentifiers
import AiruCore

/// Clipboard access stays on the main actor; raster conversion/file writes do not.
enum ClipboardImageImporter {
    enum Payload: Sendable { case files([URL]), image(Data) }
    private static let supported = Set(["jpg", "jpeg", "png", "heic", "heif", "webp", "avif"])
    @MainActor private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg")]
    @MainActor static func canRead(_ pasteboard: NSPasteboard) -> Bool {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls.contains { $0.isFileURL && supported.contains($0.pathExtension.lowercased()) } }
        // Menu validation must not request/convert potentially large image data.
        return pasteboard.availableType(from: imageTypes) != nil
    }
    @MainActor static func read(_ pasteboard: NSPasteboard) -> Payload? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            let images = urls.filter { $0.isFileURL && supported.contains($0.pathExtension.lowercased()) }
            // Finder may also provide a thumbnail; always prefer original files.
            return images.isEmpty ? nil : .files(images)
        }
        for type in imageTypes {
            if let data = pasteboard.data(forType: type), !data.isEmpty { return .image(data) }
        }
        return nil
    }
    static func store(_ data: Data, in directory: URL) throws -> URL {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, Int64(width) * Int64(height) <= 100_000_000 else {
            throw AiruError("invalidClipboardImage", "The clipboard does not contain a readable image of at most 100 megapixels")
        }
        let png: Data
        if CGImageSourceGetType(source) == UTType.png.identifier as CFString {
            png = data
        } else {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
                throw AiruError("clipboardImportFailed", "Cannot create the clipboard image")
            }
            CGImageDestinationAddImageFromSource(destination, source, 0, nil)
            guard CGImageDestinationFinalize(destination) else { throw AiruError("clipboardImportFailed", "Cannot encode the clipboard image") }
            png = output as Data
        }
        try Task.checkCancellation()
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let url = folder.appendingPathComponent("Clipboard image \(formatter.string(from: Date())).png")
            try png.write(to: url, options: .atomic)
            try Task.checkCancellation()
            return url
        } catch { try? FileManager.default.removeItem(at: folder); throw error }
    }
}

/// A window-chain fallback: native text editors handle Paste before it reaches us.
@MainActor public final class ClipboardPasteResponder: NSResponder, NSUserInterfaceValidations {
    private let model: CompressionViewModel
    public init(model: CompressionViewModel) { self.model = model; super.init() }
    public required init?(coder: NSCoder) { nil }
    @objc public func paste(_ sender: Any?) {
        if !model.pasteImages() { NSSound.beep() }
    }
    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action != #selector(paste(_:)) || ClipboardImageImporter.canRead(.general)
    }
}
