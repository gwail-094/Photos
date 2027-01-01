import BackgroundTasks
import CryptoKit
import Network
import Photos
import SwiftUI

/// Copies the iPhone's photos to Immich, one at a time. Off until switched on.
@MainActor @Observable
final class Backup {
    static let shared = Backup()

    /// The same keys as the app's page in the Settings app.
    enum Key {
        static let enabled = "backupEnabled"
        static let cellularPhotos = "cellularPhotos"
        static let cellularVideos = "cellularVideos"
        static let unlimited = "unlimitedUpdates"
        static let everything = "backupEverything"
        static let albums = "backupAlbums"
        static let syncAlbums = "syncAlbums"
        /// Which iPhone photo is which in Immich.
        static let done = "backedUp"
    }

    private(set) var running = false
    private(set) var remaining = 0
    private(set) var waitingForWifi = false
    private(set) var problem: String?
    /// Counts uploads, so the library knows to look at the server again.
    private(set) var uploads = 0

    private var task: Task<Void, Never>?
    private var done = UserDefaults.standard.dictionary(forKey: Key.done) as? [String: String] ?? [:]

    private var defaults: UserDefaults { .standard }
    var isEnabled: Bool { defaults.bool(forKey: Key.enabled) }

    /// The iPhone albums chosen for backup.
    var albums: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.albums) ?? []) }
        set { defaults.set(Array(newValue), forKey: Key.albums) }
    }

    private var everything: Bool { defaults.object(forKey: Key.everything) as? Bool ?? true }

    static func userAlbums() -> [PHAssetCollection] {
        var albums: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { album, _, _ in albums.append(album) }
        return albums.sorted { ($0.localizedTitle ?? "").localizedStandardCompare($1.localizedTitle ?? "") == .orderedAscending }
    }

    /// Starts unless it is already going, or stops if it has been switched off.
    /// `known` holds what the library has already matched up.
    func start(_ client: ImmichClient, known: [String: String] = [:], background: Bool = false) {
        guard isEnabled else { return stop() }
        done.merge(known) { old, _ in old }
        if !background { BackupNotice.shared.ask() }
        guard task == nil else { return }
        task = Task {
            running = true
            await run(client, background: background)
            running = false
            task = nil
        }
    }

    func stop() {
        task?.cancel()
        waitingForWifi = false
        problem = nil
        remaining = 0
    }

    /// For signing out: the next account must choose for itself.
    func forget() {
        stop()
        done = [:]
        for key in [Key.done, Key.enabled, Key.syncAlbums, Key.albums] { defaults.removeObject(forKey: key) }
    }

    func finished() async {
        await task?.value
        await BackupNotice.shared.finished()
    }

    private func wanted() -> [PHAsset] {
        var assets: [PHAsset] = []
        var seen = Set<String>()
        let add = { (result: PHFetchResult<PHAsset>) in
            result.enumerateObjects { asset, _, _ in
                if seen.insert(asset.localIdentifier).inserted { assets.append(asset) }
            }
        }
        if everything {
            add(PHAsset.fetchAssets(with: nil))
        } else {
            let chosen = albums
            for album in Self.userAlbums() where chosen.contains(album.localIdentifier) {
                add(PHAsset.fetchAssets(in: album, options: nil))
            }
        }
        // Newest first: those matter most if it gets interrupted.
        return assets.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }

    private func run(_ client: ImmichClient, background: Bool) async {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
                || PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited else { return }
        problem = nil
        waitingForWifi = false
        let pending = wanted().filter { done[$0.localIdentifier] == nil }
        remaining = pending.count
        var failures = 0
        var handled = 0
        var sent = 0
        var announced = false
        // Said only once something really has to be uploaded.
        let announce = {
            guard !announced else { return }
            announced = true
            BackupNotice.shared.show("Backing up \(Self.items(pending.count - handled))…")
        }
        for asset in pending {
            guard !Task.isCancelled, isEnabled else { break }
            let video = asset.mediaType == .video
            var cellular = defaults.bool(forKey: video ? Key.cellularVideos : Key.cellularPhotos)
            // In the background, mobile data is only for those who allowed unlimited updates.
            if background && !defaults.bool(forKey: Key.unlimited) { cellular = false }
            // Not worth reading and hashing a file that may not be sent now.
            if !cellular, await Self.onMobileData() {
                waitingForWifi = true
                continue
            }
            do {
                let before = uploads
                done[asset.localIdentifier] = try await send(asset, client, cellular: cellular, uploading: announce)
                defaults.set(done, forKey: Key.done)
                handled += 1
                sent += uploads - before
                remaining -= 1
                failures = 0
            } catch let error as URLError where !cellular && error.networkUnavailableReason != nil {
                // Photos may still go while videos wait, and the other way round.
                waitingForWifi = true
            } catch {
                if Task.isCancelled { break }
                problem = error.localizedDescription
                failures += 1
                if failures == 3 { break }
            }
        }
        if !Task.isCancelled, defaults.bool(forKey: Key.syncAlbums) {
            do { try await organize(client) } catch { problem = error.localizedDescription }
        }
        guard announced else { return }
        let left = pending.count - handled
        if !isEnabled {
            BackupNotice.shared.clear()
        } else if Task.isCancelled {
            // In the background iOS ran out of time. Otherwise it's only a restart, after a setting changed.
            if background {
                BackupNotice.shared.show("Backup paused. \(Self.items(left)) still to go.")
            } else {
                BackupNotice.shared.clear()
            }
        } else if let problem {
            BackupNotice.shared.show("Backup stopped. \(problem)")
        } else if waitingForWifi {
            BackupNotice.shared.show("Waiting for Wi-Fi to back up \(Self.items(left)).")
        } else {
            BackupNotice.shared.show("\(Self.items(sent)) backed up.")
        }
    }

    private static func onMobileData() async -> Bool {
        for await path in NWPathMonitor() { return path.usesInterfaceType(.cellular) }
        return false
    }

    private static func items(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }

    /// Uploads one photo, unless Immich already has that very file. Returns its Immich id.
    private func send(_ asset: PHAsset, _ client: ImmichClient, cellular: Bool,
                      uploading: () -> Void) async throws -> String {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let main = resources.first(where: { $0.type == (asset.mediaType == .video ? .video : .photo) })
                ?? resources.first else { throw ImmichError(errorDescription: "A photo has no file to upload.") }
        let file = try await Self.export(main)
        defer { try? FileManager.default.removeItem(at: file) }
        let checksum = try await Self.checksum(file)
        if let there = try await client.existing(checksum: checksum, cellular: cellular) { return there }

        uploading()

        // A Live Photo's moving half goes first, so the still can point to it.
        var motion: String?
        if let paired = resources.first(where: { $0.type == .pairedVideo }) {
            let clip = try await Self.export(paired)
            defer { try? FileManager.default.removeItem(at: clip) }
            motion = try await client.upload(file: clip, named: paired.filename ?? "motion.mov", asset: asset,
                                             motion: nil, cellular: cellular)
        }
        let id = try await client.upload(file: file, named: main.filename ?? "photo", asset: asset,
                                         motion: motion, cellular: cellular)
        uploads += 1
        return id
    }

    /// Puts what has been backed up into Immich albums named after the iPhone's.
    func organize(_ client: ImmichClient) async throws {
        var there = try await client.albums()
        let chosen = albums
        for album in Self.userAlbums() where everything || chosen.contains(album.localIdentifier) {
            guard let name = album.localizedTitle else { continue }
            var ids: [String] = []
            PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
                if let id = self.done[asset.localIdentifier] { ids.append(id) }
            }
            guard !ids.isEmpty else { continue }
            if let match = there.first(where: { $0.albumName == name }) {
                try await client.add(ids: ids, toAlbum: match.id)
            } else {
                try await client.createAlbum(named: name, ids: ids)
                there = try await client.albums()
            }
        }
    }

    /// The button in the settings, for photos that were backed up before albums were switched on.
    func organizeNow(_ client: ImmichClient, known: [String: String]) async {
        done.merge(known) { old, _ in old }
        defaults.set(done, forKey: Key.done)
        problem = nil
        do { try await organize(client) } catch { problem = error.localizedDescription }
    }

    private nonisolated static func export(_ resource: PHAssetResource) async throws -> URL {
        let file = URL.temporaryDirectory.appending(path: "backup-\(UUID().uuidString)")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options)
        return file
    }

    private nonisolated static func checksum(_ file: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = Insecure.SHA1()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return Data(hash.finalize()).base64EncodedString()
    }

    // MARK: While the app is closed

    private static let taskID = "com.arditsejdiu.ImmichPhotos.backup"

    /// Must happen before the app has finished launching.
    static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: .main) { task in
            MainActor.assumeIsolated {
                guard let client = Session().client else { return task.setTaskCompleted(success: true) }
                shared.schedule()
                task.expirationHandler = { Task { @MainActor in shared.stop() } }
                shared.start(client, background: true)
                Task {
                    await shared.finished()
                    task.setTaskCompleted(success: shared.problem == nil)
                }
            }
        }
    }

    /// iOS decides when, and may wait hours.
    func schedule() {
        guard isEnabled else { return BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskID) }
        let request = BGProcessingTaskRequest(identifier: Self.taskID)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = .now + 15 * 60
        try? BGTaskScheduler.shared.submit(request)
    }
}
