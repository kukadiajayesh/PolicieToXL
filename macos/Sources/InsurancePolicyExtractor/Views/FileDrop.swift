import Foundation
import UniformTypeIdentifiers

/// Collects file URLs from dropped items. NSItemProvider calls back on arbitrary
/// background queues, so results are gathered under a lock and delivered on main.
enum FileDrop {
    /// Returns false when nothing in the drop can be a file, so the drop is refused.
    static func loadURLs(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        let lock = NSLock()
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                if let url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            let collected = lock.withLock { urls }
            MainActor.assumeIsolated { completion(collected) }
        }
        return true
    }
}
