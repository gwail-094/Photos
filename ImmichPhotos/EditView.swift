import CoreImage
import SwiftUI

/// Cropping, turning and straightening, laid out as in Photos.
struct EditView: View {
    let item: LibraryItem
    let store: LibraryStore
    let client: ImmichClient
    let close: () -> Void

    enum Dial: CaseIterable { case straighten, vertical, horizontal }

    private enum Ratio: String, CaseIterable {
        case original = "Original", freeform = "Freeform", square = "Square"
        case r16 = "9:16", r10 = "8:10", r7 = "5:7", r4 = "3:4", r5 = "3:5", r3 = "2:3"

        /// Short side over long side.
        var value: Double? {
            switch self {
            case .original, .freeform: nil
            case .square: 1
            case .r16: 9.0 / 16
            case .r10: 0.8
            case .r7: 5.0 / 7
            case .r4: 0.75
            case .r5: 0.6
            case .r3: 2.0 / 3
            }
        }
    }

    @State private var source: EditSource?
    /// A screen-sized copy, so that changes show at once.
    @State private var small: CIImage?
    @State private var recipe = EditRecipe()
    @State private var picture: UIImage?
    @State private var ratio = Ratio.freeform
    @State private var dial = Dial.straighten
    @State private var turning = false
    /// The crop when a drag began. The picture holds still until it ends.
    @State private var held: CGRect?
    @State private var saving = false
    @State private var error: String?
    @State private var confirmCopy = false

    private var changed: Bool { source != nil && recipe != source?.recipe }
    /// Immich can't store this change on the photo itself.
    private var needsCopy: Bool { !item.isOnDevice && !recipe.fitsImmich }

    var body: some View {
        VStack(spacing: 0) {
            header
            canvas
            controls
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .overlay { if saving || source == nil && error == nil { ProgressView().controlSize(.large) } }
        .task { await load() }
        .onChange(of: recipe) { old, new in
            var a = old, b = new
            a.crop = .zero
            b.crop = .zero
            if a != b { draw() }
        }
        .confirmationDialog("Immich can't store straighten or perspective on a photo. The original stays as it is.",
                            isPresented: $confirmCopy, titleVisibility: .visible) {
            Button("Save as New Photo", action: save)
        }
        .alert("Couldn't edit", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { if source == nil { close() } }
        } message: {
            Text(error ?? "")
        }
    }

    private func load() async {
        do {
            let loaded = try await EditSource.load(item, client: client)
            let shrink = min(1, 1600 / max(loaded.image.extent.width, loaded.image.extent.height))
            small = loaded.image.transformed(by: .init(scaleX: shrink, y: shrink))
            recipe = loaded.recipe
            source = loaded
            draw()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func draw() {
        guard let small else { return }
        picture = EditSource.picture(recipe.straightened(small))
    }

    private func done() {
        if needsCopy { confirmCopy = true } else { save() }
    }

    private func save() {
        guard let source, changed else { return }
        saving = true
        Task {
            do {
                try await source.save(recipe, of: item, store: store, client: client)
                close()
            } catch {
                // Tapping "Don't Allow" on the system sheet isn't a failure.
                if (error as NSError).code != 3072 { self.error = error.localizedDescription }
            }
            saving = false
        }
    }

    // MARK: Top

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                Button("Cancel", action: close).buttonStyle(.glass)
                Spacer()
                Button("Done", action: done)
                    .buttonStyle(.glassProminent)
                    .tint(.yellow)
                    .foregroundStyle(changed ? .black : .secondary)
                    .disabled(!changed || saving)
            }
            HStack {
                HStack(spacing: 22) {
                    Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        recipe.flip()
                    }
                    Button("Rotate", systemImage: "rotate.left") {
                        recipe.rotateLeft()
                        ratio = .freeform
                    }
                }
                .modifier(Pill())
                Spacer()
                if source != nil && recipe != EditRecipe() {
                    Button("RESET") {
                        recipe = EditRecipe()
                        ratio = .freeform
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.yellow, in: .rect(cornerRadius: 4))
                    Spacer()
                }
                HStack(spacing: 22) {
                    Menu("Aspect Ratio", systemImage: "aspectratio") {
                        ForEach(Ratio.allCases, id: \.self) { choice in
                            Button {
                                use(choice)
                            } label: {
                                if choice == ratio { Label(choice.rawValue, systemImage: "checkmark") } else { Text(choice.rawValue) }
                            }
                        }
                    }
                    Menu("More", systemImage: "ellipsis") {
                        // Markup isn't built yet.
                        Button("Markup", systemImage: "pencil.tip.crop.circle") {}.disabled(true)
                    }
                }
                .modifier(Pill())
            }
            .disabled(source == nil)
        }
        .padding(.horizontal)
    }

    // MARK: The picture and its frame

    /// Width over height of the turned picture.
    private var shape: Double {
        guard let picture, picture.size.height > 0 else { return 1 }
        return picture.size.width / picture.size.height
    }

    private var canvas: some View {
        GeometryReader { proxy in
            if let picture {
                let area = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 36, dy: 20)
                // Fit the kept part into the space; while dragging, keep the scale it had.
                let fitted = fit(held ?? recipe.crop, in: area)
                let frame = CGRect(x: fitted.minX + recipe.crop.minX * fitted.width,
                                   y: fitted.minY + recipe.crop.minY * fitted.height,
                                   width: recipe.crop.width * fitted.width, height: recipe.crop.height * fitted.height)
                ZStack {
                    Image(uiImage: picture)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)
                    // Dim what will be cut away.
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: proxy.size).insetBy(dx: -50, dy: -50))
                        path.addRect(frame)
                    }
                    .fill(.black.opacity(0.65), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    CropFrame(frame: frame, lines: turning ? 8 : held == nil ? 0 : 2)
                        .allowsHitTesting(false)
                    handles(frame, fitted: fitted)
                }
                .contentShape(.rect)
                .gesture(move(fitted))
                .simultaneousGesture(pinch)
                .animation(.easeInOut(duration: 0.25), value: held == nil)
            }
        }
        .clipped()
    }

    /// Where the whole picture goes so that the kept part fills the space.
    private func fit(_ crop: CGRect, in area: CGRect) -> CGRect {
        let kept = CGSize(width: crop.width * shape, height: crop.height)
        let scale = min(area.width / kept.width, area.height / kept.height)
        let size = CGSize(width: shape * scale, height: scale)
        return CGRect(x: area.midX - (crop.midX * size.width), y: area.midY - (crop.midY * size.height),
                      width: size.width, height: size.height)
    }

    /// Dragging the picture slides it under the frame.
    private func move(_ fitted: CGRect) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let start = held ?? recipe.crop
                held = start
                var crop = start
                crop.origin.x = min(max(start.minX - value.translation.width / fitted.width, 0), 1 - start.width)
                crop.origin.y = min(max(start.minY - value.translation.height / fitted.height, 0), 1 - start.height)
                recipe.crop = crop
                // The frame stays put on screen while the picture moves.
                held = crop
            }
            .onEnded { _ in held = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = held ?? recipe.crop
                held = start
                let grow = min(max(1 / value.magnification, 0.1 / min(start.width, start.height)),
                               min(1 / start.width, 1 / start.height))
                let size = CGSize(width: start.width * grow, height: start.height * grow)
                recipe.crop = CGRect(x: min(max(start.midX - size.width / 2, 0), 1 - size.width),
                                     y: min(max(start.midY - size.height / 2, 0), 1 - size.height),
                                     width: size.width, height: size.height)
            }
            .onEnded { _ in held = nil }
    }

    /// Invisible grips on the corners and edges, each given as -1, 0 or 1 across and down.
    private func handles(_ frame: CGRect, fitted: CGRect) -> some View {
        ForEach([[-1, -1], [1, -1], [-1, 1], [1, 1], [0, -1], [0, 1], [-1, 0], [1, 0]], id: \.self) { side in
            let across = Double(side[0]), down = Double(side[1])
            Color.clear
                .frame(width: across == 0 ? max(frame.width - 44, 1) : 44,
                       height: down == 0 ? max(frame.height - 44, 1) : 44)
                .contentShape(.rect)
                .gesture(
                    DragGesture(coordinateSpace: .global)
                        .onChanged { value in
                            let start = held ?? recipe.crop
                            held = start
                            recipe.crop = resized(start, across: across, down: down,
                                                  by: CGSize(width: value.translation.width / fitted.width,
                                                             height: value.translation.height / fitted.height))
                        }
                        .onEnded { _ in held = nil }
                )
                .position(x: frame.midX + across * frame.width / 2, y: frame.midY + down * frame.height / 2)
                .accessibilityHidden(true)
        }
    }

    private func resized(_ start: CGRect, across: Double, down: Double, by move: CGSize) -> CGRect {
        let smallest = 0.08
        var left = start.minX, right = start.maxX, top = start.minY, bottom = start.maxY
        if across < 0 { left = min(max(left + move.width, 0), right - smallest) }
        if across > 0 { right = max(min(right + move.width, 1), left + smallest) }
        if down < 0 { top = min(max(top + move.height, 0), bottom - smallest) }
        if down > 0 { bottom = max(min(bottom + move.height, 1), top + smallest) }
        var crop = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        guard let wanted = fixedShape(for: start) else { return crop }

        // Keep the chosen shape: the dragged side leads, the other follows.
        let perHeight = wanted / shape
        if across != 0 { crop.size.height = crop.width / perHeight } else { crop.size.width = crop.height * perHeight }
        let room = CGSize(width: across < 0 ? start.maxX : across > 0 ? 1 - start.minX : 2 * min(start.midX, 1 - start.midX),
                          height: down < 0 ? start.maxY : down > 0 ? 1 - start.minY : 2 * min(start.midY, 1 - start.midY))
        let shrink = min(1, room.width / crop.width, room.height / crop.height)
        crop.size.width *= shrink
        crop.size.height *= shrink
        crop.origin.x = across < 0 ? start.maxX - crop.width : across > 0 ? start.minX : start.midX - crop.width / 2
        crop.origin.y = down < 0 ? start.maxY - crop.height : down > 0 ? start.minY : start.midY - crop.height / 2
        return crop
    }

    /// The width over height a crop has to keep, if any.
    private func fixedShape(for crop: CGRect) -> Double? {
        if ratio == .original { return shape }
        guard let value = ratio.value else { return nil }
        // The long side of the ratio goes along the long side of the frame.
        return crop.width * shape >= crop.height ? 1 / value : value
    }

    private func use(_ choice: Ratio) {
        ratio = choice
        guard choice != .freeform else { return }
        let wanted = fixedShape(for: CGRect(x: 0, y: 0, width: 1, height: 1)) ?? shape
        let width = min(1, wanted / shape), height = min(1, shape / wanted)
        withAnimation(.easeInOut(duration: 0.25)) {
            recipe.crop = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
        }
    }

    // MARK: Bottom

    private var controls: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ForEach(Dial.allCases, id: \.self) { kind in
                    let amount = self[kind]
                    Button { dial = kind } label: {
                        Group {
                            if dial == kind && (turning || amount != 0) {
                                Text("\(Int(amount.rounded()))").font(.subheadline.monospacedDigit())
                                    .foregroundStyle(amount > 0 ? .yellow : .white)
                            } else {
                                Image(systemName: symbol(kind))
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background {
                            Circle().stroke(.white.opacity(dial == kind ? 0.9 : 0.3), lineWidth: 1.5)
                        }
                        .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(kind))
                }
            }
            RulerDial(value: Binding(get: { self[dial] }, set: { self[dial] = $0 }),
                      limit: dial == .straighten ? 45 : 30, active: $turning)
            if needsCopy {
                Text("This will be saved as a new photo in Immich.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 30) {
                tool("Adjust", "dial.min", on: false)
                tool("Filters", "camera.filters", on: false)
                tool("Crop", "crop.rotate", on: true)
                tool("Tools", "circle.hexagongrid", on: false)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .glassEffect()
        }
        .disabled(source == nil)
    }

    private subscript(_ kind: Dial) -> Double {
        get {
            switch kind {
            case .straighten: recipe.straighten
            case .vertical: recipe.vertical
            case .horizontal: recipe.horizontal
            }
        }
        nonmutating set {
            switch kind {
            case .straighten: recipe.straighten = newValue
            case .vertical: recipe.vertical = newValue
            case .horizontal: recipe.horizontal = newValue
            }
        }
    }

    private func symbol(_ kind: Dial) -> String {
        switch kind {
        case .straighten: "circle.lefthalf.filled.righthalf.striped.horizontal"
        case .vertical: "trapezoid.and.line.vertical"
        case .horizontal: "trapezoid.and.line.horizontal"
        }
    }

    private func label(_ kind: Dial) -> String {
        switch kind {
        case .straighten: "Straighten"
        case .vertical: "Vertical"
        case .horizontal: "Horizontal"
        }
    }

    /// Only Crop is built so far.
    private func tool(_ name: String, _ symbol: String, on: Bool) -> some View {
        VStack(spacing: 2) {
            Circle().fill(on ? .yellow : .clear).frame(width: 4, height: 4)
            Image(systemName: symbol).font(.title3).frame(height: 24)
            Text(name).font(.caption2.weight(.medium))
        }
        .opacity(on ? 1 : 0.35)
    }
}

/// The capsule around a pair of top buttons.
private struct Pill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .font(.title3)
            .tint(.white)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: 44)
            .glassEffect()
    }
}

/// The white frame with its grips, and a grid while something moves.
private struct CropFrame: View {
    let frame: CGRect
    /// Grid lines in each direction.
    let lines: Int

    var body: some View {
        Canvas { context, _ in
            var grid = Path()
            for step in 0..<lines {
                let part = Double(step + 1) / Double(lines + 1)
                grid.move(to: CGPoint(x: frame.minX + frame.width * part, y: frame.minY))
                grid.addLine(to: CGPoint(x: frame.minX + frame.width * part, y: frame.maxY))
                grid.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * part))
                grid.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * part))
            }
            context.stroke(grid, with: .color(.white.opacity(0.45)), lineWidth: 0.5)
            context.stroke(Path(frame), with: .color(.white.opacity(0.8)), lineWidth: 1)

            var grips = Path()
            let length = 20.0, outer = frame.insetBy(dx: -1.5, dy: -1.5)
            for x in [outer.minX, outer.maxX] {
                for y in [outer.minY, outer.maxY] {
                    grips.move(to: CGPoint(x: x + (x < frame.midX ? length : -length), y: y))
                    grips.addLine(to: CGPoint(x: x, y: y))
                    grips.addLine(to: CGPoint(x: x, y: y + (y < frame.midY ? length : -length)))
                }
                grips.move(to: CGPoint(x: x, y: frame.midY - length / 2))
                grips.addLine(to: CGPoint(x: x, y: frame.midY + length / 2))
            }
            for y in [outer.minY, outer.maxY] {
                grips.move(to: CGPoint(x: frame.midX - length / 2, y: y))
                grips.addLine(to: CGPoint(x: frame.midX + length / 2, y: y))
            }
            context.stroke(grips, with: .color(.white), lineWidth: 3)
        }
    }
}

/// The ruler dragged under a fixed yellow mark.
private struct RulerDial: View {
    @Binding var value: Double
    let limit: Double
    @Binding var active: Bool
    @State private var start: Double?

    private static let spacing = 8.0

    var body: some View {
        Canvas { context, size in
            let middle = size.width / 2
            for tick in stride(from: -limit, through: limit, by: 1) {
                let x = middle + (tick - value) * Self.spacing
                guard x > 0, x < size.width else { continue }
                let major = Int(tick) % 10 == 0
                let fade = 1 - abs(x - middle) / middle
                context.fill(Path(CGRect(x: x - 0.5, y: major ? 8 : 12, width: 1, height: major ? 18 : 14)),
                             with: .color(.white.opacity((major ? 1 : 0.55) * fade)))
            }
            context.fill(Path(CGRect(x: middle - 1, y: 2, width: 2, height: 28)), with: .color(.yellow))
        }
        .frame(height: 32)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let from = start ?? value
                    start = from
                    active = true
                    let next = min(max(from - drag.translation.width / Self.spacing, -limit), limit)
                    // Catch on zero.
                    value = abs(next) < 0.6 ? 0 : next.rounded()
                }
                .onEnded { _ in
                    start = nil
                    active = false
                }
        )
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityElement()
        .accessibilityLabel("Dial")
        .accessibilityValue("\(Int(value))")
        .accessibilityAdjustableAction { direction in
            value = min(max(value + (direction == .increment ? 1 : -1), -limit), limit)
        }
    }
}
