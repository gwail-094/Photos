import SwiftUI

@main
struct ImmichPhotosApp: App {
    @State private var session = Session()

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
