import UIKit

/// What Immich is told about a file being uploaded.
struct UploadFile: Codable {
    var name: String
    var created: Date
    var modified: Date
    var favorite: Bool
}

/// Uploads handed to iOS, which sends them on while the app is suspended or the iPhone is locked.
@MainActor
final class Uploads: NSObject, URLSessionDataDelegate {
    static let shared = Uploads()
    static let sessionID = "com.arditsejdiu.ImmichPhotos.uploads"

    /// Travels with each task, so it still makes sense after the app has been relaunched.
    private struct Job: Codable {
        var asset: String
        var body: String
        var cellular: Bool
        /// The still of a Live Photo, which goes once its moving half has an id.
        var still: UploadFile?
        var stillFile: String?
    }

    /// Given by iOS when it wakes the app for finished uploads.
    var finishedEvents: (() -> Void)?
    private var answers: [Int: Data] = [:]

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    /// Not the temporary folder, which is emptied at launch.
    private let folder: URL = {
        var folder = URL.applicationSupportDirectory.appending(path: "uploads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }()

    /// Joins the session again, so that what finished meanwhile is reported.
    func resume() { _ = session }

    /// The iPhone photos that are on their way. Also clears out files nothing is waiting for.
    func assets() async -> Set<String> {
        let tasks = await session.allTasks
        // A task that has only just finished may not have been reported yet, so its files stay.
        let wanted = Set(tasks.compactMap(Self.job).flatMap { [$0.body, $0.stillFile].compactMap { $0 } })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !wanted.contains(name) {
            remove(name)
        }
        let going = tasks.filter { $0.state != .canceling && $0.state != .completed }
        return Set(going.compactMap(Self.job).map(\.asset))
    }

    /// How much room the waiting copies take.
    var bytes: Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Hands a photo or video to iOS. For a Live Photo, `motion` is the moving half and goes first.
    func send(asset: String, file: URL, as info: UploadFile, motion: (file: URL, info: UploadFile)?,
              client: ImmichClient, cellular: Bool) throws {
        guard let motion else {
            return try enqueue(Job(asset: asset, body: "", cellular: cellular), file: file, as: info, motion: nil, client: client)
        }
        let kept = UUID().uuidString
        try FileManager.default.moveItem(at: file, to: folder.appending(path: kept))
        try enqueue(Job(asset: asset, body: "", cellular: cellular, still: info, stillFile: kept),
                    file: motion.file, as: motion.info, motion: nil, client: client)
    }

    private func enqueue(_ job: Job, file: URL, as info: UploadFile, motion: String?, client: ImmichClient) throws {
        var job = job
        job.body = UUID().uuidString
        let body = folder.appending(path: job.body)
        let request = try client.uploadRequest(file: file, as: info, motion: motion, cellular: job.cellular, into: body)
        let task = session.uploadTask(with: request, fromFile: body)
        task.taskDescription = String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
        task.resume()
    }

    func cancel() async {
        for task in await session.allTasks { task.cancel() }
    }

    private func remove(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appending(path: name))
    }

    private nonisolated static func job(_ task: URLSessionTask) -> Job? {
        task.taskDescription.flatMap { try? JSONDecoder().decode(Job.self, from: Data($0.utf8)) }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        MainActor.assumeIsolated { answers[dataTask.taskIdentifier, default: Data()] += data }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        MainActor.assumeIsolated { finished(task, error) }
    }

    private func finished(_ task: URLSessionTask, _ error: (any Error)?) {
        let answer = answers.removeValue(forKey: task.taskIdentifier) ?? Data()
        guard let job = Self.job(task) else { return }
        remove(job.body)
        defer { if let still = job.stillFile { remove(still) } }
        // Cancelled on purpose: switched off, signed out or started over.
        if (error as? URLError)?.code == .cancelled { return }
        do {
            if let error { throw error }
            let id = try ImmichClient.uploaded(answer, task.response)
            if let info = job.still, let file = job.stillFile, let client = Session().client {
                var next = job
                next.still = nil
                next.stillFile = nil
                try enqueue(next, file: folder.appending(path: file), as: info, motion: id, client: client)
            } else {
                Backup.shared.uploaded(job.asset, as: id)
            }
        } catch {
            Backup.shared.failed(job.asset, error)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            let done = finishedEvents
            finishedEvents = nil
            Task {
                await Backup.shared.carryOn()
                done?()
            }
        }
    }
}

/// Only here to hear from iOS about uploads that finished while the app was away.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == Uploads.sessionID else { return completionHandler() }
        Uploads.shared.finishedEvents = completionHandler
        Uploads.shared.resume()
    }
}
