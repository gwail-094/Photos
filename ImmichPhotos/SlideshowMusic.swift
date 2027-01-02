import AVFoundation
import MediaPlayer
import SwiftUI

/// The song that plays along with a slideshow, out of the iPhone's music library.
/// MusicKit's catalog needs a paid developer account, so this uses the system's own picker and player.
@MainActor @Observable
final class SlideshowMusic {
    private(set) var song: MPMediaItem?
    var picking = false
    var refused = false

    @ObservationIgnored private var loaded = false
    private static let key = "slideshowSong"

    /// Brings back the song chosen last time, if it is still in the library.
    func restore() {
        guard song == nil, MPMediaLibrary.authorizationStatus() == .authorized,
              let saved = UserDefaults.standard.string(forKey: Self.key).flatMap(UInt64.init) else { return }
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: saved),
                                                          forProperty: MPMediaItemPropertyPersistentID))
        song = query.items?.first
    }

    func choose() {
        Task {
            if await MPMediaLibrary.requestAuthorization() == .authorized { picking = true } else { refused = true }
        }
    }

    func use(_ new: MPMediaItem?) {
        stop()
        song = new
        UserDefaults.standard.set(new.map { String($0.persistentID) }, forKey: Self.key)
    }

    /// Plays or pauses to match the show.
    func run(_ playing: Bool) {
        guard let song else { return }
        let player = MPMusicPlayerController.applicationMusicPlayer
        guard playing else {
            if loaded { player.pause() }
            return
        }
        if !loaded {
            // So that the videos in the show don't cut the music off.
            try? AVAudioSession.sharedInstance().setCategory(.ambient)
            player.setQueue(with: MPMediaItemCollection(items: [song]))
            player.repeatMode = .one
            loaded = true
        }
        player.play()
    }

    func stop() {
        if loaded { MPMusicPlayerController.applicationMusicPlayer.stop() }
        loaded = false
    }
}

struct SongPicker: UIViewControllerRepresentable {
    let picked: (MPMediaItem) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> MPMediaPickerController {
        let picker = MPMediaPickerController(mediaTypes: .music)
        picker.showsCloudItems = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: MPMediaPickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, MPMediaPickerControllerDelegate {
        let parent: SongPicker
        init(_ parent: SongPicker) { self.parent = parent }

        func mediaPicker(_ picker: MPMediaPickerController, didPickMediaItems items: MPMediaItemCollection) {
            if let song = items.items.first { parent.picked(song) }
            parent.dismiss()
        }

        func mediaPickerDidCancel(_ picker: MPMediaPickerController) { parent.dismiss() }
    }
}
