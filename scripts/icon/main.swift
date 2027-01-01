// SPDX-License-Identifier: GPL-3.0-or-later
// Draws Resources/icon.png after the icon of SDSMAN, in the shape and size that macOS wants.   swiftc main.swift -o draw && ./draw icon.png
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.translateBy(x: 0, y: 1024) // from the top
c.scaleBy(x: 1, y: -1)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath { CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil) }
func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    path.closeSubpath()
    return path
}
func fill(_ path: CGPath, _ color: CGColor) {
    c.addPath(path)
    c.setFillColor(color)
    c.fillPath()
}
func fill(_ path: CGPath, _ colors: [CGColor], isDiagonal: Bool = false) {
    let box = path.boundingBox
    c.saveGState()
    c.addPath(path)
    c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!, start: CGPoint(x: box.minX, y: box.minY),
                         end: CGPoint(x: isDiagonal ? box.maxX : box.minX, y: box.maxY), options: [])
    c.restoreGState()
}

// The tile: 824 of 1024 pixels, with a shadow.
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).cgPath
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0.3))
fill(tile, color(0xE4F0FB))
c.restoreGState()
fill(tile, [color(0xFDFEFF), color(0xCFE3F7)])
c.addPath(tile)
c.clip()

let screen = [color(0x0B5CFF), color(0x22D3D8)], frame = [color(0x7FA6D2), color(0x567FB0)]

func monitor(_ x: CGFloat, _ y: CGFloat) {
    fill(round(x + 82, y + 150, 36, 34, 2), color(0x4A709E))
    fill(round(x + 52, y + 178, 96, 18, 9), color(0x567FB0))
    fill(round(x, y, 200, 156, 16), frame)
    fill(round(x + 13, y + 13, 174, 130, 6), screen, isDiagonal: true)
    for (dx, dy) in [(0, 0), (29, 0), (0, 29), (29, 29)] as [(CGFloat, CGFloat)] { fill(round(x + 73 + dx, y + 51 + dy, 25, 25, 2), color(0xFFFFFF)) }
}
monitor(166, 246)
monitor(658, 246)
monitor(412, 176)

// The computer that they get everything from.
fill(round(286, 452, 452, 316, 26), frame)
fill(round(308, 474, 408, 268, 8), screen, isDiagonal: true)
fill(polygon([(286, 768), (738, 768), (790, 836), (234, 836)]), [color(0x7FA6D2), color(0x5F88BA)])
fill(round(234, 828, 556, 24, 12), color(0x4A709E))
fill(polygon([(440, 800), (584, 800), (598, 828), (426, 828)]), color(0x4A709E))

func page(_ x: CGFloat, _ y: CGFloat) {
    let corner: CGFloat = 34, w: CGFloat = 104, h: CGFloat = 136
    let sheet = polygon([(x, y), (x + w - corner, y), (x + w, y + corner), (x + w, y + h), (x, y + h)])
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: color(0x0A2A5A, 0.45))
    fill(sheet, color(0xFFFFFF))
    c.restoreGState()
    fill(polygon([(x + w - corner, y), (x + w, y + corner), (x + w - corner, y + corner)]), color(0xB9D4F0))
}
page(498, 508)
page(470, 526)
page(442, 544)

let data = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
try data.write(to: URL(filePath: CommandLine.arguments[1]))
