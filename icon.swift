// Draws the app icon: a circle that is half blurred, half sharp.
// Usage: swift icon.swift   (updates AppIcon.icns; run ./build.sh afterwards)
import AppKit

func rgb(_ h: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
}

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let k = CGFloat(px) / 1024          // everything is laid out on a 1024 canvas; shadows are not scaled, so they are multiplied by k
    c.scaleBy(x: k, y: k)

    // Background
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor.white.setFill()
    tile.fill()
    c.restoreGState()
    NSGradient(starting: rgb(0xFFFFFF), ending: rgb(0xF1F1F4))!.draw(in: tile, angle: -90)

    let blue = rgb(0x3657FF), circle = CGRect(x: 306, y: 306, width: 412, height: 412)
    // Left half: the blurred shadow of a circle outside the canvas
    c.saveGState()
    c.clip(to: CGRect(x: 0, y: 0, width: 512, height: 1024))
    c.setShadow(offset: CGSize(width: 2000 * k, height: 0), blur: 110 * k, color: blue.cgColor)
    c.setFillColor(.black)
    c.fillEllipse(in: circle.offsetBy(dx: -2000, dy: 0))
    c.restoreGState()
    // Right half: the sharp circle
    c.saveGState()
    c.clip(to: CGRect(x: 512, y: 0, width: 512, height: 1024))
    c.setFillColor(blue.cgColor)
    c.fillEllipse(in: circle)
    c.restoreGState()

    return rep.representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("TVQuality-\(getpid()).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
    try draw(n).write(to: set.appendingPathComponent("icon_\(n)x\(n).png"))
    try draw(n * 2).write(to: set.appendingPathComponent("icon_\(n)x\(n)@2x.png"))
}
// The icon is written next to this file, whatever folder the script is run from.
let out = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("AppIcon.icns").path
let p = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", out])
p.waitUntilExit()
try FileManager.default.removeItem(at: set)
guard p.terminationStatus == 0 else {
    print("iconutil failed")
    exit(1)
}
print("Ready: \(out)")
