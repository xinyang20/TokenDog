// Generates macOS app icon renditions using only AppKit.
import AppKit
import Foundation

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("Usage: swift render.swift <source.svg> <AppIcon.appiconset>\n".utf8))
    exit(2)
}
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let image = NSImage(contentsOf: source), image.isValid else {
    FileHandle.standardError.write(Data("The original icon could not be read.\n".utf8))
    exit(1)
}

for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    let bounds = NSRect(x: 0, y: 0, width: pixels, height: pixels)
    NSColor.clear.setFill()
    bounds.fill(using: .copy)
    image.draw(in: bounds)
    NSGraphicsContext.restoreGraphicsState()

    let output = destination.appending(path: "TokenDog-\(pixels).png")
    try bitmap.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
}
