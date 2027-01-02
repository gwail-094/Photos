import BackgroundTasks
import CryptoKit
import Network
import Photos
import SwiftUI

/// Copies the iPhone's photos to Immich. Off until switched on.
/// The app prepares them one at a time and `Uploads` has iOS send them.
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
        /// Uploaded since the last word about it.
        static let sent = "backupSent"
        /// A backup has been announced and its end not yet.
        static let announced = "backupAnnounced"
    }

    var running: Bool { task != nil || !queued.isEmpty }
    var remaining: Int { unprepared + queued.count }
    private var unprepared = 0
    /// Handed to iOS and not yet through.
    private var queued: Set<String> = []
    private var cancelling: Task<Void, Never>?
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
            await cancelling?.value
            await run(client, background: background)
            task = nil
            await conclude()
        }
    }

    /// Stops preparing. What iOS already has goes on.
    func pause() {
        task?.cancel()
    }

    /// Stops altogether, uploads on their way included.
    func stop() {
        task?.cancel()
        queued = []
        unprepared = 0
        waitingForWifi = false
        problem = nil
        defaults.removeObject(forKey: Key.sent)
        defaults.removeObject(forKey: Key.announced)
        cancelling = Task { await Uploads.shared.cancel() }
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

    func uploaded(_ asset: String, as id: String) {
        guard isEnabled else { return }
        queued.remove(asset)
        done[asset] = id
        defaults.set(done, forKey: Key.done)
        defaults.set(defaults.integer(forKey: Key.sent) + 1, forKey: Key.sent)
        uploads += 1
        if task == nil && queued.isEmpty { Task { await conclude() } }
    }

    /// Left out of `done`, so the next run tries it again.
    func failed(_ asset: String, _ error: any Error) {
        guard isEnabled else { return }
        queued.remove(asset)
        problem = error.localizedDescription
        if task == nil && queued.isEmpty { Task { await conclude() } }
    }

    /// iOS has woken the app because everything handed to it is through: hand it more.
    func carryOn() async {
        queued = await Uploads.shared.assets()
        if queued.isEmpty, problem == nil, let client = Session().client {
            start(client, background: true)
            await finished()
        }
        await conclude()
    }

    /// Gives preparing a little longer when the app is left.
    func holdOn() {
        guard task != nil else { return }
        var token = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard token != .invalid else { return }
            UIApplication.shared.endBackgroundTask(token)
            token = .invalid
        }
        token = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { end() } }
        Task {
            await task?.value
            end()
        }
    }

    /// Once nothing is being prepared or sent: says how it went and files what arrived into albums.
    private func conclude() async {
        guard task == nil, queued.isEmpty, isEnabled else { return }
        let sent = defaults.integer(forKey: Key.sent)
        guard defaults.bool(forKey: Key.announced), sent > 0 || problem != nil else { return }
        defaults.removeObject(forKey: Key.sent)
        defaults.removeObject(forKey: Key.announced)
        if sent > 0, defaults.bool(forKey: Key.syncAlbums), let client = Session().client {
            do { try await organize(client) } catch { problem = error.localizedDescription }
        }
        if let problem {
            BackupNotice.shared.show("Backup stopped. \(problem)")
        } else if waitingForWifi, unprepared > 0 {
            BackupNotice.shared.show("Waiting for Wi-Fi to back up \(Self.items(unprepared)).")
        } else {
            BackupNotice.shared.show("\(Self.items(sent)) backed up.")
        }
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
        queued = await Uploads.shared.assets()
        let pending = wanted().filter { done[$0.localIdentifier] == nil && !queued.contains($0.localIdentifier) }
        unprepared = pending.count
        var failures = 0
        var handled = 0
        var announced = false
        // Said only once something really has to be uploaded.
        let announce = {
            guard !announced else { return }
            announced = true
            self.defaults.set(true, forKey: Key.announced)
            BackupNotice.shared.show("Backing up \(Self.items(pending.count - handled + self.queued.count))…")
        }
        for asset in pending {
            // Every waiting upload is a copy on disk, so only so many at once.
            // In the background there's no waiting: iOS wakes the app for more once these are through.
            var full: Bool { queued.count >= 40 || Uploads.shared.bytes > 2_000_000_000 }
            if background && full { break }
            while !Task.isCancelled && full { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled, isEnabled else { break }
            let video = asset.mediaType == .video
            var cellular = defaults.bool(forKey: video ? Key.cellularVideos : Key.cellularPhotos)
            let unlimited = defaults.bool(forKey: Key.unlimited)
            // In the background, mobile data is only for those who allowed unlimited updates.
            if background && !unlimited { cellular = false }
            // Not worth reading and hashing a file that may not be sent now.
            let mobile = await Self.onMobileData()
            if !cellular, mobile {
                waitingForWifi = true
                continue
            }
            do {
                // Without unlimited updates, mobile data is only for while the app is open,
                // so iOS is given nothing it could send on mobile data later.
                let waitHere = mobile && !unlimited
                try await send(asset, client, cellular: cellular && (unlimited || waitHere),
                               waitHere: waitHere, uploading: announce)
                handled += 1
                unprepared -= 1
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
        let left = pending.count - handled
        guard isEnabled, left > 0, queued.isEmpty else { return }
        if background && Task.isCancelled {
            BackupNotice.shared.show("Backup paused. \(Self.items(left)) still to go.")
        } else if waitingForWifi {
            BackupNotice.shared.show("Waiting for Wi-Fi to back up \(Self.items(left)).")
        }
    }

    private static func onMobileData() async -> Bool {
        for await path in NWPathMonitor() { return path.usesInterfaceType(.cellular) }
        return false
    }

    private static func items(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }

    /// Sends one photo on its way, unless Immich already has that very file.
    private func send(_ asset: PHAsset, _ client: ImmichClient, cellular: Bool, waitHere: Bool,
                      uploading: () -> Void) async throws {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let main = resources.first(where: { $0.type == (asset.mediaType == .video ? .video : .photo) })
                ?? resources.first else { throw ImmichError(errorDescription: "A photo has no file to upload.") }
        let file = try await Self.export(main)
        defer { try? FileManager.default.removeItem(at: file) }
        let checksum = try await Self.checksum(file)
        if let there = try await client.existing(checksum: checksum, cellular: cellular) {
            done[asset.localIdentifier] = there
            defaults.set(done, forKey: Key.done)
            return
        }

        uploading()

        let created = asset.creationDate ?? .now
        let info = UploadFile(name: main.filename ?? "photo", created: created,
                              modified: asset.modificationDate ?? created, favorite: asset.isFavorite)
        // A Live Photo's moving half goes first, so the still can point to it.
        var motion: (file: URL, info: UploadFile)?
        if let paired = resources.first(where: { $0.type == .pairedVideo }) {
            var half = info
            half.name = paired.filename ?? "motion.mov"
            motion = (try await Self.export(paired), half)
        }
        defer { if let motion { try? FileManager.default.removeItem(at: motion.file) } }
        try Task.checkCancellation()

        if waitHere {
            var motionID: String?
            if let motion {
                motionID = try await client.upload(file: motion.file, as: motion.info, motion: nil, cellular: cellular)
            }
            let id = try await client.upload(file: file, as: info, motion: motionID, cellular: cellular)
            queued.insert(asset.localIdentifier)
            uploaded(asset.localIdentifier, as: id)
        } else {
            queued.insert(asset.localIdentifier)
            do {
                try Uploads.shared.send(asset: asset.localIdentifier, file: file, as: info, motion: motion,
                                        client: client, cellular: cellular)
            } catch {
                queued.remove(asset.localIdentifier)
                throw error
            }
        }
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
                task.expirationHandler = { Task { @MainActor in shared.pause() } }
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
