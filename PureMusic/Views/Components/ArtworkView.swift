import SwiftUI
import UIKit

final class ImageMemoryCache {
    static let shared = ImageMemoryCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 200
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 12
    @State private var loadedImage: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            if let image = loadedImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url?.absoluteString) {
            await loadArtwork()
        }
    }

    private func loadArtwork() async {
        guard let url else {
            loadedImage = nil
            return
        }

        let key = url.absoluteString
        if let cached = ImageMemoryCache.shared.image(forKey: key) {
            loadedImage = cached
            return
        }

        var request = URLRequest(url: url)
        request.setValue(BilibiliCredentialStore.standardReferer + "/", forHTTPHeaderField: "Referer")
        request.setValue(BilibiliCredentialStore.standardUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let image = UIImage(data: data)
        else { return }

        ImageMemoryCache.shared.insert(image, forKey: key)
        if !Task.isCancelled {
            loadedImage = image
        }
    }
}
