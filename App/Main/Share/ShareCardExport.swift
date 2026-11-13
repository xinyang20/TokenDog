import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

enum ShareCardExportError: Error { case render }

@MainActor enum ShareCardExport {
    static let scale: CGFloat = 2

    static func image(_ data: ShareCardData, options: ShareCardOptions) throws -> CGImage {
        let renderer = ImageRenderer(content: ShareCardView(data: data, options: options))
        renderer.scale = scale
        renderer.isOpaque = true
        guard let image = renderer.cgImage else { throw ShareCardExportError.render }
        return image
    }

    static func png(_ data: ShareCardData, options: ShareCardOptions) throws -> Data {
        let rep = NSBitmapImageRep(cgImage: try image(data, options: options))
        rep.size = options.size.points
        guard let png = rep.representation(using: .png, properties: [:]) else { throw ShareCardExportError.render }
        return png
    }

    static func copy(_ data: ShareCardData, options: ShareCardOptions, to pasteboard: NSPasteboard = .general) throws {
        let png = try png(data, options: options)
        guard let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation else { throw ShareCardExportError.render }
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        pasteboard.setData(tiff, forType: .tiff)
    }

    static func save(_ data: ShareCardData, options: ShareCardOptions) throws -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = data.fileName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        try png(data, options: options).write(to: url, options: .atomic)
        return true
    }
}

struct ShareCardImage: Transferable {
    let data: ShareCardData
    let options: ShareCardOptions
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            try await MainActor.run { try ShareCardExport.png(item.data, options: item.options) }
        }.suggestedFileName { $0.data.fileName }
    }
}
