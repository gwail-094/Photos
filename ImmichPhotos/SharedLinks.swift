import SwiftUI

/// What a new link should show.
struct LinkTarget: Equatable {
    var album: String?
    var assets: [String] = []
}

extension View {
    /// Asks first, as the link opens without signing in, then offers it for sharing.
    func sharedLink(_ target: Binding<LinkTarget?>, client: ImmichClient) -> some View {
        modifier(LinkMaker(target: target, client: client))
    }
}

private struct LinkMaker: ViewModifier {
    @Binding var target: LinkTarget?
    let client: ImmichClient

    @State private var made: SharedFile?
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .alert("Create a Link?", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
                   presenting: target) { wanted in
                Button("Cancel", role: .cancel) {}
                Button("Create Link") { make(wanted) }
            } message: { wanted in
                Text("Anyone with the link can see and download \(wanted.album == nil ? "this" : "this album"), including details such as location. You can delete links under your account, in Sharing.")
            }
            .sheet(item: $made) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
            .alert("The link wasn't made", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            } message: {
                Text(problem ?? "")
            }
    }

    private func make(_ wanted: LinkTarget) {
        Task {
            do {
                made = SharedFile(url: try await client.createLink(album: wanted.album, assets: wanted.assets))
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// Every link on the server, to share again or to delete.
struct SharedLinksPage: View {
    let client: ImmichClient

    @State private var links: [ImmichLink]?
    @State private var problem: String?

    var body: some View {
        List {
            ForEach(links ?? []) { link in
                ShareLink(item: client.page(forLink: link.key)) {
                    VStack(alignment: .leading) {
                        Text(link.album?.albumName ?? "\(link.assets.count) Item\(link.assets.count == 1 ? "" : "s")")
                            .foregroundStyle(Color.primary)
                        Text(link.createdAt.prefix(10)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                let gone = offsets.compactMap { links?[$0] }
                act { for link in gone { try await client.delete(link: link.id) } }
            }
        }
        .overlay {
            if let problem {
                ContentUnavailableView("Links Unavailable", systemImage: "link", description: Text(problem))
            } else if links?.isEmpty == true {
                ContentUnavailableView("No Shared Links", systemImage: "link")
            } else if links == nil {
                ProgressView()
            }
        }
        .navigationTitle("Shared Links")
        .navigationBarTitleDisplayMode(.inline)
        .task { act {} }
    }

    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                links = try await client.sharedLinks()
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
