import CoreGraphics
import Foundation
import ImageIO

// Read exactly the same atlas cell used by the app's astronaut preset.
guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: swift Scripts/Icon.swift Assets/Portraits.png VoxLoom.iconset")
}
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
guard let atlas = CGImageSourceCreateWithURL(source as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(atlas, 0, nil),
      image.width % 4 == 0, image.height % 3 == 0, image.width / 4 == image.height / 3 else {
    fatalError("Expected a 4 × 3 grid of square portraits")
}
let tile = image.width / 4
let bounds = CGRect(x: tile + 1, y: 1, width: tile - 2, height: tile - 2)
guard let portrait = image.cropping(to: bounds) else { fatalError("Invalid portrait cell") }
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func render(pixels: Int, filename: String) {
    let scale = CGFloat(pixels) / 1024
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("Unable to allocate an icon bitmap")
    }

    // Use the large macOS icon grid and slightly tighter padding at menu sizes.
    let inset: CGFloat = pixels <= 32 ? 64 : 100
    let frame = CGRect(x: 0, y: 0, width: 1024, height: 1024).insetBy(dx: inset, dy: inset)
    let radius = frame.width * 0.225
    let shape = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
    context.scaleBy(x: scale, y: scale)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -13 * scale), blur: 24 * scale,
                      color: CGColor(red: 0.06, green: 0.01, blue: 0.15, alpha: 0.37))
    context.setFillColor(CGColor(red: 0.35, green: 0.20, blue: 0.5, alpha: 1))
    context.addPath(shape)
    context.fillPath()
    context.restoreGState()

    context.addPath(shape)
    context.clip()
    context.interpolationQuality = .high
    context.draw(portrait, in: frame)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.38))
    context.setLineWidth(5)
    context.addPath(shape)
    context.strokePath()

    let url = destination.appendingPathComponent(filename)
    guard let icon = context.makeImage(),
          let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { fatalError("Could not create \(filename)") }
    CGImageDestinationAddImage(writer, icon, nil)
    guard CGImageDestinationFinalize(writer) else { fatalError("Could not save \(filename)") }
}

for points in [16, 32, 128, 256, 512] {
    let name = "icon_\(points)x\(points)"
    render(pixels: points, filename: name + ".png")
    render(pixels: points * 2, filename: name + "@2x.png")
}
