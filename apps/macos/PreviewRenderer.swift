import AppKit
import ImageIO

struct ComparisonPreview {
    let image: NSImage
    let estimatedBytes: UInt64
}

private actor PreviewWorker {
    static let shared = PreviewWorker()

    // A slow encoder cannot fan out into concurrent renders during a drag.
    func render(_ request: PreviewRender, _ source: String, _ options: ImageExport) throws -> (CGImage, UInt64) {
        try Task.checkCancellation()
        guard let sample = request.render(source: source, options: options),
              let decoder = CGImageSourceCreateWithData(sample.encoded as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(decoder, 0,
                        [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else {
            try Task.checkCancellation()
            throw CocoaError(.fileReadCorruptFile)
        }
        return (image, sample.estimatedBytes)
    }
}

@MainActor
func renderComparison(original: URL, options: ImageOptions) async throws -> ComparisonPreview {
    guard original.isFileURL, let request = options.request else { throw CocoaError(.fileReadUnsupportedScheme) }
    let render = PreviewRender()
    let (image, bytes) = try await withTaskCancellationHandler {
        try await PreviewWorker.shared.render(render, original.path, request.options)
    } onCancel: {
        render.cancel()
    }
    try Task.checkCancellation()
    return ComparisonPreview(image: NSImage(cgImage: image, size: .zero), estimatedBytes: bytes)
}
