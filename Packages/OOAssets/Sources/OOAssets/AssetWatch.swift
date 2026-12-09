import Foundation

public enum AssetWatchEvent: Sendable {
    case imported(URL, AssetRecord)
    case failed(URL, String)
}

extension ManagedAssetLibrary {
    /// Waits for an unchanged scan before importing. Cancelling iteration stops the watcher.
    public func watchFolder(at folder: URL, interval: Duration = .seconds(2),
                            storage: AssetStorage = .managed) -> AsyncStream<AssetWatchEvent> {
        AsyncStream { continuation in
            let worker = Task.detached(priority: .utility) {
                let access = folder.startAccessingSecurityScopedResource()
                defer {
                    if access { folder.stopAccessingSecurityScopedResource() }
                    continuation.finish()
                }
                var observed: [URL: [WatchStamp]] = [:]
                var processed: [URL: [WatchStamp]] = [:]
                var folderFailure: String?
                while !Task.isCancelled {
                    do {
                        let urls = try FileManager.default.contentsOfDirectory(
                            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
                        )
                        folderFailure = nil
                        var scan: [URL: [WatchStamp]] = [:]
                        for url in urls {
                            try Task.checkCancellation()
                            guard let source = try? AssetSource.describe(url),
                                  let stamp = try? source.watchSignature() else { continue }
                            scan[url] = stamp
                            guard stamp == observed[url], stamp != processed[url] else { continue }
                            do {
                                let asset = try await self.importAsset(at: url, storage: storage)
                                continuation.yield(.imported(url, asset))
                            } catch is CancellationError {
                                return
                            } catch {
                                continuation.yield(.failed(url, error.localizedDescription))
                            }
                            processed[url] = stamp
                        }
                        observed = scan
                        processed = processed.filter { scan[$0.key] != nil }
                    } catch is CancellationError {
                        return
                    } catch {
                        let message = error.localizedDescription
                        if folderFailure != message { continuation.yield(.failed(folder, message)) }
                        folderFailure = message
                    }
                    do {
                        try await Task.sleep(for: max(interval, .milliseconds(50)))
                    } catch {
                        return
                    }
                }
            }
            continuation.onTermination = { @Sendable _ in worker.cancel() }
        }
    }
}
