import AppKit
import Darwin
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private typealias ViewState<Value> = SwiftUI.State<Value>

extension CardThumbnailLoader {
    /// Serialize comparisons and result-card thumbnails on the same actor.
    /// Crop the oriented original to match the framing of a center-crop export.
    func pair(original: URL, saved: URL, bytes: UInt64, geometry: Geometry?) -> (CGImage, CGImage)? {
        guard [original, saved].allSatisfy({ $0.isFileURL && ["", "localhost"].contains($0.host ?? "") }),
              let left = Self.still(original.path, bytes: nil, limit: 2048, geometry: geometry),
              let right = Self.still(saved.path, bytes: bytes, limit: 2048)
        else { return nil }
        return (left, right)
    }

    static func still(_ path: String, bytes: UInt64?, limit: Int, geometry: Geometry? = nil) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...64 * 1024 * 1024).contains(info.st_size), bytes == nil || UInt64(info.st_size) == bytes,
              let data = try? file.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size,
              !Task.isCancelled,
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(image) as String?,
              [UTType.webP, .png, .jpeg].contains(where: { $0.identifier == type }),
              CGImageSourceGetCount(image) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 24_000_000 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(limit, max(width, height)),
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary),
              !Task.isCancelled else { return nil }
        guard case let .crop(w, h) = geometry else { return bitmap }
        let rotated = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let (orientedWidth, orientedHeight) = rotated ? (height, width) : (width, height)
        guard w > 0, h > 0, w <= orientedWidth, h <= orientedHeight else { return nil }
        let crop = CGRect(x: (orientedWidth - Int(w)) / 2, y: (orientedHeight - Int(h)) / 2,
                          width: Int(w), height: Int(h))
        let scale = CGAffineTransform(scaleX: CGFloat(bitmap.width) / CGFloat(orientedWidth),
                                      y: CGFloat(bitmap.height) / CGFloat(orientedHeight))
        return bitmap.cropping(to: crop.applying(scale).integral)
    }
}

/// The two sides use one transform even when the candidate was downsampled.
struct CompareViewport {
    let image: CGRect
    let visible: CGRect
    let offset: CGSize

    init(canvas: CGSize, source: CGSize, zoom: CGFloat, pan: CGSize) {
        let fit = min(canvas.width / max(1, source.width), canvas.height / max(1, source.height))
        let size = CGSize(width: source.width * fit * zoom, height: source.height * fit * zoom)
        let dx = max(0, (size.width - canvas.width) / 2)
        let dy = max(0, (size.height - canvas.height) / 2)
        offset = CGSize(width: max(-dx, min(dx, pan.width)), height: max(-dy, min(dy, pan.height)))
        image = CGRect(x: (canvas.width - size.width) / 2 + offset.width,
                       y: (canvas.height - size.height) / 2 + offset.height, width: size.width, height: size.height)
        let overlap = image.intersection(CGRect(origin: .zero, size: canvas))
        visible = overlap.isNull ? .zero : overlap
    }

    func fraction(at x: CGFloat) -> CGFloat {
        min(1, max(0, (x - visible.minX) / max(1, visible.width)))
    }
}

struct CompareWipe: View {
    let original: NSImage
    let candidate: NSImage
    let zoom: CGFloat
    @ViewState private var fraction: CGFloat = 0.5
    @ViewState private var pan = CGSize.zero
    @GestureState private var drag = CGSize.zero

    var body: some View {
        GeometryReader { proxy in
            let viewport = viewport(proxy.size, delta: drag)
            let region = viewport.visible
            let split = region.minX + region.width * fraction
            Canvas { context, _ in
                // Paint the background once, then clip *both* images. A translucent
                // pixel should reveal the grid, never the opposite image.
                context.clip(to: Path(region))
                context.fill(Path(region), with: .color(Color(white: 0.79)))
                var tiles = Path()
                for y in stride(from: region.minY, to: region.maxY, by: 20) {
                    for x in stride(from: region.minX, to: region.maxX, by: 20) {
                        tiles.addRect(CGRect(x: x, y: y, width: 10, height: 10))
                        tiles.addRect(CGRect(x: x + 10, y: y + 10, width: 10, height: 10))
                    }
                }
                context.fill(tiles, with: .color(Color(white: 0.65)))
                let (left, right) = region.divided(atDistance: split - region.minX, from: .minXEdge)
                for (bitmap, clip) in [(original, left), (candidate, right)] where !clip.isEmpty {
                    var side = context
                    side.clip(to: Path(clip))
                    side.draw(Image(nsImage: bitmap), in: viewport.image)
                }
            }
            .gesture(DragGesture()
                .updating($drag) { value, drag, _ in drag = value.translation }
                .onEnded { pan = self.viewport(proxy.size, delta: $0.translation).offset })
            .accessibilityHidden(true)

            Rectangle().fill(.white).frame(width: 2, height: region.height)
                .overlay {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                        .frame(width: 30, height: 30).background(.white, in: Circle())
                }
                .shadow(color: .black.opacity(0.5), radius: 2)
                .frame(width: 36)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("comparison"))
                    .onChanged { fraction = viewport.fraction(at: $0.location.x) })
                .focusable()
                .onKeyPress(.leftArrow) { move(-0.05); return .handled }
                .onKeyPress(.rightArrow) { move(0.05); return .handled }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Comparison divider")
                .accessibilityValue("\(Int((fraction * 100).rounded()))% original")
                .accessibilityAdjustableAction { move($0 == .increment ? 0.05 : -0.05) }
                .position(x: split, y: region.midY)
        }
        .coordinateSpace(name: "comparison")
        .onChange(of: zoom) { pan = .zero }
        .clipped()
    }

    private func viewport(_ size: CGSize, delta: CGSize) -> CompareViewport {
        CompareViewport(canvas: size, source: original.size, zoom: zoom,
                        pan: CGSize(width: pan.width + delta.width, height: pan.height + delta.height))
    }

    private func move(_ step: CGFloat) {
        fraction = min(1, max(0, fraction + step))
    }
}
