import SwiftUI

/// Pinch the photo smaller, and the room around it is painted in.
struct ExtendView: View {
    /// The unedited picture at full size.
    let source: CIImage
    /// The edits so far, for showing it the same way up and in the same colors.
    let recipe: EditRecipe
    let cancel: () -> Void
    let done: (Extension) -> Void

    @State private var model = CleanUpModel.shared
    @State private var amount = 0.15
    @State private var pinched: Double?
    @State private var made: Extension?
    @State private var picture: UIImage?
    @State private var working = false
    @State private var error: String?

    private let limit = 0.3

    var body: some View {
        VStack(spacing: 0) {
            header
            canvas
            footer.frame(height: 160)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .task { draw() }
        .onDisappear { model.unload() }
        .alert("Couldn't extend", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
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
            Text("Extend").font(.headline)
            Spacer()
            Button("Done", systemImage: "checkmark") { if let made { done(made) } }
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.tint(.blue).interactive())
                .disabled(made == nil || working)
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }

    private var canvas: some View {
        GeometryReader { proxy in
            if let picture {
                // Once painted, the picture itself includes the border.
                let around = made == nil ? 1 + 2 * amount : 1
                let fit = min(proxy.size.width / (picture.size.width * around),
                              proxy.size.height / (picture.size.height * around))
                let size = CGSize(width: picture.size.width * fit, height: picture.size.height * fit)
                Image(uiImage: picture)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .overlay {
                        if made == nil {
                            Rectangle()
                                .strokeBorder(.primary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                                .frame(width: size.width * around, height: size.height * around)
                        }
                    }
                    .overlay { if working { ProgressView().controlSize(.large).tint(.white) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Photo to extend")
            }
        }
        .contentShape(.rect)
        .gesture(
            MagnifyGesture()
                .onChanged { value in
                    guard !working, made == nil else { return }
                    let start = pinched ?? amount
                    pinched = start
                    // Pinching in makes the photo smaller, leaving more room around it.
                    amount = min(max(((1 + 2 * start) / value.magnification - 1) / 2, 0.03), limit)
                }
                .onEnded { _ in pinched = nil }
        )
        .padding(12)
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 12) {
            ModelStatus(model: model, tool: "Extend",
                        ready: working ? "Filling in…" : made != nil ? "Keep it with the checkmark, or try another size."
                            : "Pinch or slide to choose how much room to add.")
            if model.state == .ready {
                if made == nil {
                    Slider(value: $amount, in: 0.03...limit) { Text("Room to add") }
                        .padding(.horizontal, 40)
                    Button("Extend", action: extend)
                        .buttonStyle(.glassProminent)
                } else {
                    Button("Change Size") {
                        made = nil
                        draw()
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .disabled(working)
    }

    private func draw() {
        var shown = recipe
        (shown.straighten, shown.vertical, shown.horizontal, shown.markup) = (0, 0, 0, nil)
        shown.extended = made
        let whole = shown.straightened(source)
        let shrink = min(1, 1600 / max(whole.extent.width, whole.extent.height))
        picture = EditSource.picture(whole.transformed(by: .init(scaleX: shrink, y: shrink)))
    }

    private func extend() {
        working = true
        let image = Cleanup.apply(recipe.cleanups, to: source)
        let room = amount
        Task {
            do {
                let loaded = try await model.model()
                made = try await Task.detached { try Remover.extend(image, by: room, with: loaded) }.value
                draw()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}
