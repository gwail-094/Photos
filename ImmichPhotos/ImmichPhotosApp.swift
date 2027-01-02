import SwiftUI

@main
struct ImmichPhotosApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var session = Session()

    init() {
        // Copies made for sharing and editing last time. Nothing uses them any more.
        let files = FileManager.default
        for file in (try? files.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] {
            try? files.removeItem(at: file)
        }
        Backup.registerBackgroundTask()
        BackupNotice.shared.register()
        Uploads.shared.resume()
    }

    var body: some Scene {
        WindowGroup {
            if let client = session.client {
                RootView(client: client)
            } else {
                LoginView()
            }
        }
        .environment(session)
    }
}
