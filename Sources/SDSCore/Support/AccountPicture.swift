// SPDX-License-Identifier: GPL-3.0-or-later
// The picture that somebody chose for an account. It stays on this Mac.
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The square part of a picture that is shown.
public struct PictureCrop: Equatable, Sendable {
    public static let zooms = 1.0...5.0
    public let size: CGSize
    public private(set) var center: CGPoint
    public private(set) var zoom = 1.0

    public init(size: CGSize) {
        self.size = size
        center = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    public var side: CGFloat { min(size.width, size.height) / zoom }
    /// From the top left corner, in pixels.
    public var part: CGRect { CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side) }

    public mutating func set(zoom new: Double) {
        zoom = min(max(new, Self.zooms.lowerBound), Self.zooms.upperBound)
        move(x: 0, y: 0)
    }
    /// By parts of what is shown: 1 is its whole width.
    public mutating func move(x: CGFloat, y: CGFloat) {
        func fit(_ value: CGFloat, _ length: CGFloat) -> CGFloat { min(max(value, side / 2), max(side / 2, length - side / 2)) }
        center = CGPoint(x: fit(center.x + x * side, size.width), y: fit(center.y + y * side, size.height))
    }
}

public struct AccountPictures: Sendable {
    static let savedSize = 256
    let folder: URL

    public init(folder: URL = .applicationSupportDirectory.appending(path: "net.codingwonders.SdsManager/Pictures")) { self.folder = folder }

    private func file(_ account: String) -> URL {
        let name = SHA256.hash(data: Data(account.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name.prefix(32) + ".png")
    }

    public func picture(of account: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file(account) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    public func remove(_ account: String) throws {
        do { try FileManager.default.removeItem(at: file(account)) } catch CocoaError.fileNoSuchFile {}
    }
    public func save(_ image: CGImage, _ crop: PictureCrop, for account: String) throws {
        let size = Self.savedSize
        guard let part = image.cropping(to: crop.part),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SDSError(tr("AccountPictureStore", "FileNotPictureProgramCan.Message"))
        }
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(x: 0, y: 0, width: size, height: size))
        let data = NSMutableData()
        guard let result = context.makeImage(), let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, result, nil)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (data as Data).write(to: file(account), options: .atomic)
    }

    /// Reads a picture. Photos are large; more than 2000 pixels are never seen.
    /// - Parameter isUpright: Turns a photo the way that the camera was held.
    public static func read(_ file: URL, isUpright: Bool = true) throws -> (image: CGImage, canTurn: Bool) {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: isUpright, kCGImageSourceThumbnailMaxPixelSize: 2000] as [CFString: Any]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SDSError(tr("AccountPictureStore", "FileNotPictureProgramCan.Message"))
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (image, (properties?[kCGImagePropertyOrientation] as? Int ?? 1) != 1)
    }

    /// One or two letters for an account without a picture.
    public static func initials(_ account: String) -> String {
        let name = account.split(separator: "\\").last?.split(separator: "@").first ?? ""
        let letters = name.split { $0.isWhitespace || "._-".contains($0) }.compactMap(\.first).map { $0.uppercased() }
        return letters.count > 2 ? letters[0] + letters[letters.count - 1] : letters.joined()
    }
}
