import ImageIO
import SwiftUI

/// Covers, made as small as they're shown off the main thread, and kept in memory: a list
/// scrolls without decoding or fetching each one again.
final class Pictures: @unchecked Sendable {
    static let shared = Pictures()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession

    init() {
        memory.totalCostLimit = 60_000_000
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 4_000_000, diskCapacity: 150_000_000)
        session = URLSession(configuration: config)
    }

    private func key(_ url: URL, _ pixels: Int) -> NSString { "\(pixels) \(url.absoluteString)" as NSString }

    func ready(_ url: URL, pixels: Int) -> UIImage? { memory.object(forKey: key(url, pixels)) }

    nonisolated func data(_ url: URL) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        return try? await session.data(from: url).0
    }

    /// `pixels`: its longer side, at most.
    nonisolated func load(_ url: URL, pixels: Int) async -> UIImage? {
        if let image = ready(url, pixels: pixels) { return image }
        guard let data = await data(url), !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: small)
        memory.setObject(image, forKey: key(url, pixels), cost: small.bytesPerRow * small.height)
        return image
    }
}

/// The picture at `url`, or a note till it's here. It fills the room it's given: a wide one
/// is cut, and never makes what's around it wider.
struct Picture: View {
    let url: URL?
    let pixels: Int
    @State private var got: (url: URL, image: UIImage)?

    private var image: UIImage? {
        guard let url else { return nil }
        return got?.url == url ? got?.image : Pictures.shared.ready(url, pixels: pixels)
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
            .clipped()
            .contentShape(Rectangle())
        .task(id: url) {
            guard let url, got?.url != url, let image = await Pictures.shared.load(url, pixels: pixels), !Task.isCancelled else { return }
            got = (url, image)
        }
    }
}
