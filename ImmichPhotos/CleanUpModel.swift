import CoreML
import CryptoKit
import Observation

/// The model behind Clean Up: LaMa (Apache 2.0, github.com/advimman/lama) in john-rocky's
/// Core ML conversion. It is too large for the repository and the app, so it is fetched once,
/// from a fixed revision on Hugging Face, when first wanted.
@MainActor @Observable
final class CleanUpModel {
    enum State: Equatable {
        case missing, preparing, ready
        case downloading(Double)
        case failed(String)
    }

    static let shared = CleanUpModel()

    private static let revision = "418f306092118b5d886d12d93a7f424823dd12b1"
    private static let source = "https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/\(revision)/LaMa.mlpackage/"
    /// Path, size and checksum of each file.
    private static let files: [(path: String, size: Int, hash: String)] = [
        ("Manifest.json", 617, "c814fff3cedf827c044094545ef80b0280b6cb8dd0e5c0bcf69fd31921191e58"),
        ("Data/com.apple.CoreML/model.mlmodel", 1101809, "06a100ef99e0fd16326a3a8c4a687d13f7b26f544ea906a75338932d8554f953"),
        ("Data/com.apple.CoreML/weights/weight.bin", 215544960, "d0541f6044a94cd4982bfdac074fc1ccfe11d8f1f590c299d6b5071b501fc184")
    ]
    static var size: String {
        ByteCountFormatter.string(fromByteCount: Int64(files.reduce(0) { $0 + $1.size }), countStyle: .file)
    }

    private(set) var state: State
    @ObservationIgnored private var loaded: MLModel?

    private static var folder: URL { URL.applicationSupportDirectory.appending(path: "CleanUp") }
    private static var compiled: URL { folder.appending(path: "LaMa-\(revision.prefix(8)).mlmodelc") }

    private init() {
        state = FileManager.default.fileExists(atPath: Self.compiled.path) ? .ready : .missing
    }

    func download() async {
        let package = URL.temporaryDirectory.appending(path: "LaMa.mlpackage")
        do {
            try? FileManager.default.removeItem(at: package)
            let total = Double(Self.files.reduce(0) { $0 + $1.size })
            var done = 0
            state = .downloading(0)
            for file in Self.files {
                let target = package.appending(path: file.path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                let before = done
                try await Self.fetch(URL(string: Self.source + file.path)!, to: target) { [weak self] part in
                    Task { @MainActor in
                        guard let self, case .downloading = self.state else { return }
                        self.state = .downloading((Double(before) + part * Double(file.size)) / total)
                    }
                }
                guard try await Self.hash(of: target) == file.hash else {
                    throw ImmichError(errorDescription: "The downloaded file didn't match. Try again.")
                }
                done += file.size
            }
            state = .preparing
            let made = try await MLModel.compileModel(at: package)
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: Self.compiled)
            try FileManager.default.moveItem(at: made, to: Self.compiled)
            // It can be fetched again, so it stays out of backups.
            var folder = Self.folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: package)
    }

    func model() async throws -> MLModel {
        if let loaded { return loaded }
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .all
        #endif
        let model = try await MLModel.load(contentsOf: Self.compiled, configuration: configuration)
        loaded = model
        return model
    }

    /// Lets go of its memory.
    func unload() { loaded = nil }

    private nonisolated static func fetch(_ url: URL, to target: URL,
                                          progress: @escaping @Sendable (Double) -> Void) async throws {
        var watch: NSKeyValueObservation?
        defer { watch?.invalidate() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: url) { file, response, error in
                do {
                    if let error { throw error }
                    guard let file, (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw ImmichError(errorDescription: "The model couldn't be downloaded.")
                    }
                    try FileManager.default.moveItem(at: file, to: target)
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
            watch = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
            task.resume()
        }
    }

    @concurrent private nonisolated static func hash(of file: URL) async throws -> String {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
