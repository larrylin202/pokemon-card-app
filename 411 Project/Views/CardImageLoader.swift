import SwiftUI
import UIKit

/// Loads card pictures with a timeout and retries, and keeps them in memory.
///
/// `AsyncImage` gives up for good when a request fails, leaving a blank card. The image
/// host refuses requests (503) when too many arrive at once, and its connection sometimes
/// stalls. So this loader downloads only a few pictures at a time, newest request first,
/// backs off and retries, and shares one download between every view of a picture.
nonisolated final class CardImageLoader: @unchecked Sendable {
    static let shared = CardImageLoader()

    private let cache = NSCache<NSURL, UIImage>()
    private let lock = NSLock()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private let limiter = DownloadLimiter(slots: 4)

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(memoryCapacity: 20 << 20, diskCapacity: 300 << 20)
        session = URLSession(configuration: config)
        cache.countLimit = 600
    }

    func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    /// The picture at `url`, or nil if it could not be loaded after several tries.
    /// The download keeps going if the asking view goes away, so it is ready next time.
    func image(for url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[url] { return existing }
            let task = Task.detached(priority: .userInitiated) { [self] in
                let image = await download(url)
                lock.withLock { inFlight[url] = nil }
                return image
            }
            inFlight[url] = task
            return task
        }
        return await task.value
    }

    private func download(_ url: URL) async -> UIImage? {
        for attempt in 0..<6 {
            if attempt > 0 {
                // Back off: 1, 2, 4, 8, 8 seconds, plus a little jitter so retries spread out.
                let delay = min(8.0, pow(2.0, Double(attempt - 1))) + Double.random(in: 0...0.5)
                try? await Task.sleep(for: .seconds(delay))
            }
            await limiter.acquire()
            let result = try? await session.data(from: url)
            await limiter.release()

            guard let (data, response) = result,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = UIImage(data: data) else { continue }
            let decoded = await image.byPreparingForDisplay() ?? image
            cache.setObject(decoded, forKey: url as NSURL)
            return decoded
        }
        return nil
    }
}

/// Lets a few downloads run at once. Waiting downloads start newest first, so the page
/// on screen loads before pages that were flipped past.
private actor DownloadLimiter {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(slots: Int) { free = slots }

    func acquire() async {
        if free > 0 {
            free -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        if let next = waiting.popLast() {
            next.resume()          // hands the slot straight to the newest waiter
        } else {
            free += 1
        }
    }
}

/// A card picture loaded through `CardImageLoader`, with a placeholder until it arrives.
struct RemoteCardImage<Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    init(url: URL?, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.placeholder = placeholder
        // Show a picture that is already in memory right away, without a flash.
        _image = State(initialValue: url.flatMap { CardImageLoader.shared.cached($0) })
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let cached = CardImageLoader.shared.cached(url) {
                image = cached
                return
            }
            image = nil
            image = await CardImageLoader.shared.image(for: url)
        }
    }
}
