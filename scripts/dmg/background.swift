// SPDX-License-Identifier: GPL-3.0-or-later
// Draws the background of the disk image, once for normal and once for Retina screens.   swiftc background.swift -o draw && ./draw folder
import AppKit

let width: CGFloat = 680, height: CGFloat = 440 // as in layout.py, where the icons are at (170, 268) and (510, 268)

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

for scale in [1, 2] {
    let c = CGContext(data: nil, width: Int(width) * scale, height: Int(height) * scale, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.translateBy(x: 0, y: height * CGFloat(scale)) // from the top
    c.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)

    // Always light: Finder writes the names in black on a picture.
    color(0xF4F8FD).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()

    let title = NSAttributedString(string: "DISMTools System Deployment Services Manager", attributes: [.font: NSFont.systemFont(ofSize: 21, weight: .semibold), .foregroundColor: color(0x1D3557)])
    title.draw(at: NSPoint(x: (width - title.size().width) / 2, y: 88))

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 306, y: 268))
    arrow.line(to: NSPoint(x: 374, y: 268))
    arrow.move(to: NSPoint(x: 355, y: 249))
    arrow.line(to: NSPoint(x: 374, y: 268))
    arrow.line(to: NSPoint(x: 355, y: 287))
    (arrow.lineWidth, arrow.lineCapStyle, arrow.lineJoinStyle) = (5, .round, .round)
    color(0x0B5CFF).setStroke()
    arrow.stroke()

    let picture = NSBitmapImageRep(cgImage: c.makeImage()!)
    picture.size = NSSize(width: width, height: height)
    try picture.representation(using: .png, properties: [:])!.write(to: URL(filePath: CommandLine.arguments[1]).appending(path: scale == 1 ? "background.png" : "background@2x.png"))
}
