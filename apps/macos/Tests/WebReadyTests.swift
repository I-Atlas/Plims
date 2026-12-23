import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Check the reported paths and the published pixels using the system decoder.
private struct Report: Decodable {
    let preset: String
    let items: [Item]

    struct Item: Decodable {
        let status: String
        let destination: String
        let output: ImageInfo
    }

    struct ImageInfo: Decodable {
        let mediaType: String
        let width, height, bytes: Int
        let transparent: Bool
    }
}

@main
struct WebReadyTests {
    static func main() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let report = try decoder.decode(Report.self, from: FileHandle.standardInput.readDataToEndOfFile())
        precondition(report.preset == "web-ready" && report.items.count == 2)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        for (index, name) in ["landscape", "rotated"].enumerated() {
            let item = report.items[index]
            let url = directory.appendingPathComponent("\(name).plims.webp")
            precondition(item.status == "published" && item.destination == url.path)
            let data = try Data(contentsOf: url)
            let info = item.output
            precondition(info.mediaType == "image/webp" && info.bytes == data.count)
            precondition(info.width == 1920 && info.height == 960 && info.transparent == (index == 0))

            let source = CGImageSourceCreateWithData(data as CFData, nil)!
            precondition(CGImageSourceGetType(source) as String? == UTType.webP.identifier)
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            precondition(image.width == info.width && image.height == info.height)
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
            func sample(_ x: Int, _ y: Int) -> [UInt8] {
                let offset = y * context.bytesPerRow + x * 4
                return Array(UnsafeBufferPointer(start: pixels + offset, count: 4))
            }
            if index == 0 {
                precondition(sample(0, 0) == [255, 0, 0, 255])
                precondition(sample(1919, 0) == [0, 128, 0, 128])
                precondition(sample(0, 959) == [0, 0, 64, 64])
                precondition(sample(1919, 959) == [255, 255, 0, 255])
                precondition(sample(960, 480)[3] == 0)
            } else {
                // EXIF 6 puts blue and red above yellow and green.
                precondition(sample(0, 0)[2] > 200 && sample(1919, 0)[0] > 200)
                precondition(sample(0, 959)[0] > 200 && sample(0, 959)[1] > 200)
                precondition(sample(1919, 959)[0] < 80 && sample(1919, 959)[1] > 180)
            }
            print("PASS ImageIO \(name) \(image.width)x\(image.height) WebP")
        }
    }
}
