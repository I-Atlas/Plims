// Regenerate the EXIF orientation 6 fixture on macOS with ImageIO.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let width = 1500
let height = 3000
let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!
for (index, color) in [
    CGColor(red: 1, green: 0, blue: 0, alpha: 1),
    CGColor(red: 0, green: 1, blue: 0, alpha: 1),
    CGColor(red: 0, green: 0, blue: 1, alpha: 1),
    CGColor(red: 1, green: 1, blue: 0, alpha: 1),
].enumerated() {
    context.setFillColor(color)
    context.fill(CGRect(x: (index % 2) * width / 2, y: (1 - index / 2) * height / 2,
                        width: width / 2, height: height / 2))
}

let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("rotated.jpg")
let destination = CGImageDestinationCreateWithURL(path as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
let settings = [
    kCGImagePropertyOrientation: 6 as NSNumber,
    kCGImageDestinationLossyCompressionQuality: 0.9 as NSNumber,
]
CGImageDestinationAddImage(destination, context.makeImage()!, settings as CFDictionary)
precondition(CGImageDestinationFinalize(destination))
let check = CGImageSourceCreateWithURL(path as CFURL, nil)!
let info = CGImageSourceCopyPropertiesAtIndex(check, 0, nil)! as NSDictionary
precondition(info[kCGImagePropertyOrientation] as? Int == 6)
precondition(info[kCGImagePropertyPixelWidth] as? Int == width)
precondition(info[kCGImagePropertyPixelHeight] as? Int == height)
