// Renders the app icon PNG at the given size. Usage: make-icon <size> <out.png>
import AppKit

let size = CGFloat(Double(CommandLine.arguments[1])!)
let out = CommandLine.arguments[2]

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let inset = size * 0.09
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.22, yRadius: rect.width * 0.22)
NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.17, blue: 0.22, alpha: 1),
           ending: NSColor(srgbRed: 0.07, green: 0.08, blue: 0.11, alpha: 1))!.draw(in: path, angle: -90)

// Blue accent bar like the selected row in the account list.
let bar = NSRect(x: rect.minX, y: rect.midY - rect.height * 0.07, width: rect.width, height: rect.height * 0.14)
NSGraphicsContext.current?.saveGraphicsState()
path.addClip()
NSColor(srgbRed: 0.04, green: 0.50, blue: 0.84, alpha: 0.9).setFill()
bar.fill()
NSGraphicsContext.current?.restoreGraphicsState()

let config = NSImage.SymbolConfiguration(pointSize: rect.width * 0.5, weight: .semibold)
    .applying(.init(paletteColors: [.white]))
if let sym = NSImage(systemSymbolName: "person.2.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
    let s = sym.size
    sym.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2, width: s.width, height: s.height))
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
