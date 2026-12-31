import SwiftUI

/// Draw over something, or tap it, and it is painted away.
struct CleanUpView: View {
    /// The unedited picture at full size.
    let source: CIImage
    /// The edits so far, for showing it the same way up and in the same colors.
    let recipe: EditRecipe
    let cancel: () -> Void
    let done: ([Cleanup]) -> Void

    @State private var model = CleanUpModel.shared
    @State private var made: [Cleanup] = []
    @State private var picture: UIImage?
    @State private var stroke: [CGPoint] = []
    @State private var working = false
    @State private var error: String?

    private let brush = 30.0

    var body: some View {
        VStack(spacing: 0) {
            header
            canvas
            footer.frame(height: 130)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .task { draw() }
        .onDisappear { model.unload() }
        .alert("Couldn't clean up", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button("Cancel", systemImage: "xmark", action: cancel)
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive())
            Button("Undo", systemImage: "arrow.uturn.backward") {
                made.removeLast()
                draw()
            }
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .glassEffect(.regular.interactive())
            .disabled(made.isEmpty || working)
            Text("Clean Up").font(.headline)
            Spacer()
            Button("Done", systemImage: "checkmark") { done(made) }
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.tint(.blue).interactive())
                .disabled(working)
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }

    private var canvas: some View {
        GeometryReader { proxy in
            if let picture {
                let scale = min(proxy.size.width / picture.size.width, proxy.size.height / picture.size.height)
                let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
                Image(uiImage: picture)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .overlay {
                        Path { path in
                            let points = stroke.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                            guard let first = points.first else { return }
                            path.move(to: first)
                            for point in points { path.addLine(to: point) }
                        }
                        .stroke(.white.opacity(0.55), style: StrokeStyle(lineWidth: brush, lineCap: .round, lineJoin: .round))
                    }
                    .overlay { if working { ProgressView().controlSize(.large).tint(.white) } }
                    .clipped()
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard model.state == .ready, !working else { return }
                                stroke.append(CGPoint(x: min(max(value.location.x / size.width, 0), 1),
                                                      y: min(max(value.location.y / size.height, 0), 1)))
                            }
                            .onEnded { value in
                                guard !stroke.isEmpty, !working else { return }
                                let moved = hypot(value.translation.width, value.translation.height)
                                remove(stroke, tapped: moved < 8, width: brush / max(size.width, size.height))
                            }
                    )
                    .accessibilityLabel("Photo to clean up")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.vertical, 12)
    }

    private var footer: some View {
        ModelStatus(model: model, tool: "Clean Up",
                    ready: working ? "Removing…" : "Draw over something, or tap it, to remove it.")
    }

    /// Where the fraction of the shown picture lies in the uploaded one.
    private func original(_ point: CGPoint) -> CGPoint { recipe.unturned(point) }

    private func draw() {
        var shown = recipe
        // Only turning and flipping move things; the rest would make the finger's place hard to trace back.
        (shown.straighten, shown.vertical, shown.horizontal, shown.markup) = (0, 0, 0, nil)
        shown.cleanups = (recipe.cleanups ?? []) + made
        let whole = shown.straightened(source)
        let shrink = min(1, 1600 / max(whole.extent.width, whole.extent.height))
        picture = EditSource.picture(whole.transformed(by: .init(scaleX: shrink, y: shrink)))
    }

    private func remove(_ points: [CGPoint], tapped: Bool, width: Double) {
        working = true
        let path = Remover.Stroke(points: points.map(original), width: width)
        let image = Cleanup.apply((recipe.cleanups ?? []) + made, to: source)
        Task {
            do {
                let loaded = try await model.model()
                let patch = try await Task.detached { () -> Cleanup? in
                    let found = tapped ? Remover.subject(at: path.points[0], in: image) : nil
                    guard let mask = found ?? Remover.mask(of: path, size: image.extent.size) else { return nil }
                    return try Remover.remove(mask, from: image, with: loaded)
                }.value
                if let patch {
                    made.append(patch)
                    draw()
                }
            } catch {
                self.error = error.localizedDescription
            }
            stroke = []
            working = false
        }
    }
}

/// What to do next, or the way to get the model first.
struct ModelStatus: View {
    let model: CleanUpModel
    let tool: String
    let ready: String

    var body: some View {
        VStack(spacing: 10) {
            switch model.state {
            case .ready:
                Text(ready)
            case .downloading(let part):
                ProgressView(value: part).padding(.horizontal, 40)
                Text("Downloading… \(Int(part * 100)) %")
            case .preparing:
                ProgressView()
                Text("Preparing…")
            case .missing:
                Text("\(tool) needs a one-time \(CleanUpModel.size) download from Hugging Face. It then works on this iPhone alone.")
                download
            case .failed(let why):
                Text(why)
                download
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
    }

    private var download: some View {
        Button("Download") { Task { await model.download() } }
            .buttonStyle(.glassProminent)
    }
}
