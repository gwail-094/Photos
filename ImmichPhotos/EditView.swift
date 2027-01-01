import AVFoundation
import CoreImage
import PaperKit
import SwiftUI

/// Adjusting, filtering and cropping, laid out as in Photos.
struct EditView: View {
    let item: LibraryItem
    let store: LibraryStore
    let client: ImmichClient
    let close: () -> Void

    enum Dial: CaseIterable { case straighten, vertical, horizontal }
    private enum Tool { case video, adjust, filters, crop }

    private enum Ratio: CaseIterable {
        case original, freeform, square, wallpaper, r16x9, r5x4, r7x5, r4x3, r5x3, r3x2

        /// The two numbers of the ratio, long side first.
        var sides: (Int, Int)? {
            switch self {
            case .original, .freeform, .square, .wallpaper: nil
            case .r16x9: (16, 9)
            case .r5x4: (5, 4)
            case .r7x5: (7, 5)
            case .r4x3: (4, 3)
            case .r5x3: (5, 3)
            case .r3x2: (3, 2)
            }
        }

        /// Whether it can be turned on its side.
        var turns: Bool { self == .original || sides != nil }

        func name(landscape: Bool) -> String {
            switch self {
            case .original: "ORIGINAL"
            case .freeform: "FREEFORM"
            case .square: "SQUARE"
            case .wallpaper: "WALLPAPER"
            default: sides.map { landscape ? "\($0.0):\($0.1)" : "\($0.1):\($0.0)" } ?? ""
            }
        }
    }

    @State private var source: EditSource?
    /// For a video: its player on the Video tab, the pictures of the trim strip and a finger on it.
    @State private var playback = Playback()
    @State private var player: AVPlayer?
    @State private var frames: [UIImage] = []
    @State private var trimming = false
    /// The shape of the edited video.
    @State private var videoShape = 1.0
    /// Set where the edits can't be played live, as in the Simulator. A still shows them instead.
    @State private var stillOnly = false
    /// A screen-sized copy, so that changes show at once.
    @State private var small: CIImage?
    @State private var recipe = EditRecipe()
    @State private var picture: UIImage?
    @State private var ratio = Ratio.freeform
    /// Whether the dials have made way for the aspect ratios.
    @State private var choosingRatio = false
    /// Which way round the chosen ratio goes.
    @State private var landscape = false
    @State private var notice: String?
    @State private var notices = 0
    @State private var tool = Tool.adjust
    /// The adjustment in the middle of the strip, by name, or "auto".
    @State private var adjusting: String? = "auto"
    /// What Auto sets at its usual strength, worked out when first needed.
    @State private var autoValues: [String: Double]?
    /// The filter in the middle of the strip, by name; "" is the original.
    @State private var centered: String? = ""
    @State private var previews: [String: UIImage] = [:]
    @State private var fading = false
    /// Every state since opening, for undo and redo.
    @State private var history: [EditRecipe] = []
    @State private var step = 0
    @State private var dial = Dial.straighten
    @State private var turning = false
    /// The crop when a drag began. The picture holds still until it ends.
    @State private var held: CGRect?
    /// What the crop was when a pinch began.
    @State private var pinched: CGRect?
    /// Where the current drag began, and a drag that a pinch has taken over from.
    @State private var dragging: CGPoint?
    @State private var voided: CGPoint?
    @State private var saving = false
    /// Cancel has turned into its question.
    @State private var confirmDiscard = false
    @Namespace private var glass
    @State private var error: String?
    @State private var confirmCopy = false
    /// The markup drawn at preview size, and the preview without red eyes.
    @State private var marks: CIImage?
    @State private var noRedEye: CIImage?
    /// Set while Markup is open.
    @State private var drawing: Drawing?
    @State private var cleaning = false
    /// Edits picked up with Copy Edits, for any photo until the app closes.
    private static var copied: EditRecipe?
    @AppStorage("editorAppearance") private var appearance = "system"
    @Environment(\.colorScheme) private var systemScheme

    private struct Drawing {
        let picture: UIImage
        let marks: PaperMarkup
        /// The part of the whole picture's canvas that is shown.
        let part: CGRect
        let canvas: CGSize
    }

    /// A finger is still changing something.
    private var busy: Bool { held != nil || pinched != nil || turning || fading || trimming }
    private var changed: Bool { source != nil && recipe != source?.recipe }
    /// Immich can't store this change on the photo itself.
    private var needsCopy: Bool { !item.isOnDevice && !item.isVideo && !recipe.fitsImmich }
    private var asksHow: Bool { item.isVideo && changed && recipe != EditRecipe() }
    private var kind: String { item.isVideo ? "video" : "photo" }

    var body: some View {
        VStack(spacing: 0) {
            header
            canvas
            controls
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .overlay(alignment: .topLeading) { discard }
        .overlay {
            if let drawing {
                MarkupView(picture: drawing.picture, marks: drawing.marks, caption: recipe.caption ?? "") {
                    withAnimation(.easeInOut(duration: 0.2)) { self.drawing = nil }
                } done: { marks, caption in
                    finishMarkup(marks, caption: caption, drawing)
                }
                .transition(.opacity)
            }
        }
        .overlay {
            if cleaning, let source {
                CleanUpView(source: source.image, recipe: recipe) {
                    withAnimation(.easeInOut(duration: 0.2)) { cleaning = false }
                } done: { made in
                    if !made.isEmpty { recipe.cleanups = (recipe.cleanups ?? []) + made }
                    withAnimation(.easeInOut(duration: 0.2)) { cleaning = false }
                }
                .transition(.opacity)
            }
        }
        .environment(\.colorScheme, appearance == "light" ? .light : appearance == "dark" ? .dark : systemScheme)
        .task(id: [recipe.markup?.data.hashValue ?? 0, recipe.turns, recipe.mirrored ? 1 : 0, source == nil ? 0 : 1]) {
            guard let small else { return }
            let size = recipe.turns % 2 == 1
                ? CGSize(width: small.extent.height, height: small.extent.width) : small.extent.size
            let made = await recipe.markup?.overlay(size: size, turns: recipe.turns, mirrored: recipe.mirrored)
            guard !Task.isCancelled else { return }
            marks = made
            draw()
        }
        .accessibilityAddTraits(.isModal)
        .overlay { if saving || source == nil && error == nil { ProgressView().controlSize(.large) } }
        .task { await load() }
        .onChange(of: recipe) { old, new in
            var a = old, b = new
            // The vignette follows the crop, so then it does matter.
            if new[.vignette] == 0 {
                a.crop = .zero
                b.crop = .zero
            }
            if a != b { draw() }
            if !busy { record() }
        }
        .onChange(of: busy) { if !busy { record() } }
        .onDisappear { playback.detach() }
        // Undo and redo can change the trim, the sound or the look of the video.
        .onChange(of: [recipe.trimStart, recipe.trimEnd]) {
            guard !trimming, playback.duration > 0 else { return }
            playback.range = (recipe.trimStart ?? 0)...(recipe.trimEnd ?? playback.duration)
        }
        .onChange(of: recipe.silent) { playback.setMuted(recipe.silent == true) }
        .onChange(of: VideoEdit.look(of: recipe)) {
            if tool == .video && !busy { Task { await preparePlayer() } }
        }
        .alert("Immich can't store straighten, perspective, adjustments, filters, markup or clean up on a photo. The original stays as it is.",
                            isPresented: $confirmCopy) {
            Button("Cancel", role: .cancel) {}
            Button("Save as New \(kind.capitalized)", action: save)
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
            history = [loaded.recipe]
            centered = loaded.recipe.look?.rawValue ?? ""
            source = loaded
            if loaded.video != nil {
                tool = .video
                playback.setMuted(loaded.recipe.silent == true)
                await preparePlayer()
            }
            let turned = loaded.recipe.turns % 2 == 1
            let size = loaded.image.extent.size
            landscape = (turned ? size.height : size.width) > (turned ? size.width : size.height)
            draw()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// A player showing the video as it will be saved.
    private func preparePlayer() async {
        guard let video = source?.video else { return }
        let at = playback.time
        let item = AVPlayerItem(asset: video)
        do {
            item.videoComposition = try await VideoEdit.composition(for: video, recipe: recipe)
            let length = try await video.load(.duration).seconds
            if let size = item.videoComposition?.renderSize {
                videoShape = size.width / size.height
            } else if let extent = source?.image.extent {
                videoShape = extent.width / extent.height
            }
            let new = AVPlayer(playerItem: item)
            playback.attach(new, playing: false)
            player = new
            stillOnly = false
            if item.videoComposition != nil { Task { await watch(item, of: video) } }
            // The length is needed at once for the trim strip.
            while playback.duration == 0 && playback.player === new { try await Task.sleep(for: .milliseconds(20)) }
            playback.range = (recipe.trimStart ?? 0)...(recipe.trimEnd ?? length)
            playback.seek(to: min(max(at, recipe.trimStart ?? 0), recipe.trimEnd ?? length))
            if frames.isEmpty { frames = await VideoEdit.strip(of: video, length: length, count: 9) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Playing the edits can fail only once it is under way. Then a plain player keeps time.
    private func watch(_ item: AVPlayerItem, of video: AVAsset) async {
        for _ in 0..<60 where player?.currentItem === item {
            if item.status == .failed {
                let (at, range) = (playback.time, playback.range)
                let plain = AVPlayer(playerItem: AVPlayerItem(asset: video))
                playback.attach(plain, playing: false)
                player = plain
                stillOnly = true
                while playback.duration == 0 && playback.player === plain {
                    guard (try? await Task.sleep(for: .milliseconds(20))) != nil else { return }
                }
                playback.range = range
                playback.seek(to: at)
                return
            }
            guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
        }
    }

    /// The other tabs work on the frame the video is stopped at.
    private func takeFrame() async {
        guard let video = source?.video,
              let image = try? await VideoEdit.frame(of: video, at: playback.time) else { return }
        source?.image = image
        let shrink = min(1, 1600 / max(image.extent.width, image.extent.height))
        small = image.transformed(by: .init(scaleX: shrink, y: shrink))
        previews = [:]
        draw()
        if tool == .filters { makePreviews() }
    }

    private func saveFrame() {
        guard let source, let video = source.video else { return }
        saving = true
        Task {
            do {
                let frame = try await VideoEdit.frame(of: video, at: playback.time)
                try await source.addPhoto(VideoEdit.look(of: recipe).apply(to: frame), caption: nil,
                                          of: item, store: store, client: client)
                say("SAVED AS A PHOTO")
            } catch {
                if (error as NSError).code != 3072 { self.error = error.localizedDescription }
            }
            saving = false
        }
    }

    private func draw() {
        guard let base = base else { return }
        picture = EditSource.picture(recipe.straightened(base, marks: marks))
    }

    /// The preview to work from.
    private var base: CIImage? { recipe.redEye == true ? noRedEye ?? small : small }

    // MARK: Markup and the menu

    private func openMarkup() {
        guard let base, let whole = EditSource.picture(recipe.straightened(base)) else { return }
        let canvas = MarkupLayer.canvas(for: whole.size)
        let crop = recipe.crop
        let part = CGRect(x: crop.minX * canvas.width, y: crop.minY * canvas.height,
                          width: crop.width * canvas.width, height: crop.height * canvas.height)
        var shown = recipe.markup?.marks(on: canvas, turns: recipe.turns, mirrored: recipe.mirrored)
            ?? PaperMarkup(bounds: CGRect(origin: .zero, size: canvas))
        shown.transformContent(CGAffineTransform(translationX: -part.minX, y: -part.minY))
        shown.bounds = CGRect(origin: .zero, size: part.size)
        withAnimation(.easeInOut(duration: 0.2)) {
            drawing = Drawing(picture: cut(whole), marks: shown, part: part, canvas: canvas)
        }
    }

    private func finishMarkup(_ marked: PaperMarkup, caption: String, _ from: Drawing) {
        var whole = marked
        whole.transformContent(CGAffineTransform(translationX: from.part.minX, y: from.part.minY))
        whole.bounds = CGRect(origin: .zero, size: from.canvas)
        let empty = whole.subelements.count == 0
        Task {
            let data = empty ? nil : try? await whole.dataRepresentation()
            var next = recipe
            next.markup = data.map { MarkupLayer(data: $0, turns: recipe.turns, mirrored: recipe.mirrored) }
            next.caption = caption.isEmpty ? nil : caption
            recipe = next
            withAnimation(.easeInOut(duration: 0.2)) { drawing = nil }
        }
    }

    private func copyEdits() { Self.copied = recipe }

    /// Brings over the looks, not the crop or the markup.
    private func pasteEdits() {
        guard let copied = Self.copied else { return }
        var next = recipe
        (next.look, next.amount) = (copied.look, copied.amount)
        (next.adjustments, next.auto) = (copied.adjustments, copied.auto)
        recipe = next
        withAnimation { centered = next.look?.rawValue ?? "" }
    }

    private func duplicate() {
        guard let source else { return }
        saving = true
        Task {
            do {
                try await source.duplicate(recipe, of: item, store: store, client: client)
                say("SAVED AS A NEW \(kind.uppercased())")
            } catch {
                if (error as NSError).code != 3072 { self.error = error.localizedDescription }
            }
            saving = false
        }
    }

    private func saveClip() {
        guard let source else { return }
        saving = true
        Task {
            do {
                try await source.duplicate(recipe, of: item, store: store, client: client)
                close()
            } catch {
                if (error as NSError).code != 3072 { self.error = error.localizedDescription }
            }
            saving = false
        }
    }

    private func toggleRedEye() {
        guard recipe.redEye != true else { recipe.redEye = nil; return }
        guard let small else { return }
        if small.autoAdjustmentFilters(options: [.enhance: false, .redEye: true]).isEmpty {
            say("NO RED EYE FOUND")
        } else {
            noRedEye = EditSource.withoutRedEye(small)
            recipe.redEye = true
        }
    }

    private func say(_ text: String) {
        withAnimation { notice = text }
        notices += 1
    }

    private var moreMenu: some View {
        Menu("More", systemImage: "ellipsis") {
            Section {
                Button("Copy Edits", systemImage: "doc.on.doc", action: copyEdits)
                    .disabled(recipe.look == nil && recipe.adjustments == nil)
                Button("Paste Edits", systemImage: "doc.on.clipboard", action: pasteEdits)
                    .disabled(Self.copied == nil)
            }
            Section {
                Button("Save as Duplicate", systemImage: "plus.square.on.square", action: duplicate)
                    .disabled(recipe == EditRecipe() || saving)
                Button("Revert to Original", systemImage: "arrow.counterclockwise") {
                    recipe = EditRecipe()
                    ratio = .freeform
                    withAnimation { centered = "" }
                }
                .disabled(recipe == EditRecipe())
            }
            Section {
                Picker(selection: $appearance) {
                    Text("System").tag("system")
                    Text("Dark").tag("dark")
                    Text("Light").tag("light")
                } label: {
                    Label("Appearance", systemImage: "circle.lefthalf.filled")
                }
                .pickerStyle(.menu)
            }
            Section {
                Button("Undo", systemImage: "arrow.uturn.backward") { go(to: step - 1) }
                    .disabled(step == 0)
                Button("Redo", systemImage: "arrow.uturn.forward") { go(to: step + 1) }
                    .disabled(step + 1 >= history.count)
            }
            Section {
                if item.isVideo {
                    Button("Save Video Frame as Photo", systemImage: "photo.badge.plus", action: saveFrame)
                        .disabled(saving)
                } else {
                    Button("Red Eye", systemImage: recipe.redEye == true ? "eye" : "eye.slash", action: toggleRedEye)
                }
            }
        }
    }

    private func record() {
        guard source != nil, history.indices.contains(step), recipe != history[step] else { return }
        history = Array(history[...step]) + [recipe]
        step += 1
    }

    private func go(to index: Int) {
        step = index
        recipe = history[index]
        withAnimation { centered = recipe.look?.rawValue ?? "" }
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

    private var cancelLabel: some View {
        Text("Cancel").padding(.horizontal, 14).frame(height: 36)
    }

    /// Cancel grows into a question when there is something to lose.
    private var discard: some View {
        ZStack(alignment: .topLeading) {
            if confirmDiscard {
                // Tapping anywhere else puts the button back.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { askToDiscard(false) }
            }
            GlassEffectContainer {
                if confirmDiscard {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Discard your changes to this \(kind)?")
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                        Button(action: close) {
                            Text("Discard Changes")
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(.primary.opacity(0.14), in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding([.horizontal, .bottom], 14)
                    .padding(.top, 22)
                    .frame(width: 270)
                    .glassEffect(.regular, in: .rect(cornerRadius: 36))
                    .glassEffectID("cancel", in: glass)
                } else {
                    Button { if changed { askToDiscard(true) } else { close() } } label: {
                        cancelLabel.contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("cancel", in: glass)
                }
            }
            .padding(.horizontal)
        }
        .opacity(fading || drawing != nil || cleaning ? 0 : 1)
        .allowsHitTesting(drawing == nil && !cleaning)
    }

    private func askToDiscard(_ asking: Bool) {
        withAnimation(.bouncy(duration: 0.35)) { confirmDiscard = asking }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                // Keeps the place of the real button, which is drawn above everything.
                cancelLabel.hidden()
                Spacer()
                Group {
                    if asksHow {
                        Menu("Done") {
                            Button("Save Video", systemImage: "video.badge.checkmark", action: save)
                                .tint(.primary)
                            Button("Save Video as New Clip", systemImage: "video.badge.plus", action: saveClip)
                                .tint(.primary)
                        }
                        .menuOrder(.fixed)
                    } else {
                        Button("Done", action: done)
                    }
                }
                    .buttonStyle(.glassProminent)
                    .tint(.yellow)
                    .foregroundStyle(changed ? .black : .secondary)
                    .disabled(!changed || saving)
            }
            Group {
                switch tool {
                case .video: videoButtons
                case .crop: cropButtons
                default: toneButtons
                }
            }
            .disabled(source == nil)
        }
        .padding(.horizontal)
        .opacity(fading ? 0 : 1)
    }

    private var videoButtons: some View {
        HStack {
            Button(recipe.silent == true ? "Unmute" : "Mute",
                   systemImage: recipe.silent == true ? "speaker.slash.fill" : "speaker.wave.2.fill") {
                recipe.silent = recipe.silent == true ? nil : true
            }
            .modifier(Pill())
            Spacer()
            Text("VIDEO").font(.footnote).foregroundStyle(.secondary)
            Spacer()
            moreMenu.modifier(Pill())
        }
    }

    private var cropButtons: some View {
        HStack {
            HStack(spacing: 22) {
                Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                    recipe.flip()
                }
                Button("Rotate", systemImage: "rotate.left") {
                    recipe.rotateLeft()
                    ratio = .freeform
                    landscape.toggle()
                }
            }
            .modifier(Pill())
            Spacer()
            if source != nil && !sameShape(recipe, EditRecipe()) {
                Button("RESET") {
                    var fresh = EditRecipe()
                    (fresh.look, fresh.amount) = (recipe.look, recipe.amount)
                    (fresh.adjustments, fresh.auto) = (recipe.adjustments, recipe.auto)
                    (fresh.markup, fresh.redEye, fresh.caption) = (recipe.markup, recipe.redEye, recipe.caption)
                    fresh.cleanups = recipe.cleanups
                    recipe = fresh
                    ratio = .freeform
                    if let size = source?.image.extent.size { landscape = size.width > size.height }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.yellow, in: .rect(cornerRadius: 4))
                Spacer()
            }
            HStack(spacing: 22) {
                Button("Aspect Ratio", systemImage: choosingRatio ? "aspectratio.fill" : "aspectratio") {
                    withAnimation(.easeInOut(duration: 0.2)) { choosingRatio.toggle() }
                }
                if !item.isVideo {
                    Button("Markup", systemImage: "pencil.tip.crop.circle", action: openMarkup)
                }
                moreMenu
            }
            .modifier(Pill())
        }
    }

    private var toneButtons: some View {
        HStack {
            HStack(spacing: 22) {
                Button("Undo", systemImage: "arrow.uturn.backward") { go(to: step - 1) }
                    .disabled(step == 0)
                    .opacity(step == 0 ? 0.35 : 1)
                Button("Redo", systemImage: "arrow.uturn.forward") { go(to: step + 1) }
                    .disabled(step + 1 >= history.count)
                    .opacity(step + 1 >= history.count ? 0.35 : 1)
            }
            .modifier(Pill())
            Spacer()
            Text(tool == .adjust ? "ADJUST" : "FILTERS").font(.footnote).foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 22) {
                if !item.isVideo {
                    Button("Markup", systemImage: "pencil.tip.crop.circle", action: openMarkup)
                }
                moreMenu
            }
            .modifier(Pill())
        }
    }

    private func sameShape(_ a: EditRecipe, _ b: EditRecipe) -> Bool {
        a.mirrored == b.mirrored && a.turns == b.turns && a.straighten == b.straighten
            && a.vertical == b.vertical && a.horizontal == b.horizontal && a.crop == b.crop
    }

    // MARK: The picture and its frame

    /// Width over height of the turned picture.
    private var shape: Double {
        guard let picture, picture.size.height > 0 else { return 1 }
        return picture.size.width / picture.size.height
    }

    /// The kept part of the picture, as it will be saved.
    private func cut(_ image: UIImage) -> UIImage {
        guard let whole = image.cgImage else { return image }
        let part = CGRect(x: recipe.crop.minX * Double(whole.width), y: recipe.crop.minY * Double(whole.height),
                          width: recipe.crop.width * Double(whole.width), height: recipe.crop.height * Double(whole.height))
        return whole.cropping(to: part).map { UIImage(cgImage: $0) } ?? image
    }

    @ViewBuilder private var canvas: some View {
        Group {
            switch tool {
            case .video: videoCanvas
            case .crop: cropCanvas
            default: toneCanvas
            }
        }
        .overlay(alignment: .top) {
            if let notice {
                Text(notice)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(.secondarySystemBackground).opacity(0.9), in: .rect(cornerRadius: 6))
                    .padding(.top, 44)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .task(id: notices) {
            guard notice != nil, (try? await Task.sleep(for: .seconds(1.8))) != nil else { return }
            withAnimation { notice = nil }
        }
    }

    private var videoCanvas: some View {
        GeometryReader { _ in
            if stillOnly, let picture {
                Image(uiImage: cut(picture))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: Int(playback.time * 2)) { await takeFrame() }
            } else if let player {
                PlayerSurface(player: player)
                    .aspectRatio(videoShape, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
                    .onTapGesture { playback.toggle() }
            }
        }
        .padding(.vertical, 12)
    }

    private var toneCanvas: some View {
        GeometryReader { _ in
            if let picture {
                Image(uiImage: cut(picture))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        Text(badge)
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(.secondarySystemBackground).opacity(0.75), in: .rect(cornerRadius: 5))
                            .padding(.bottom, 10)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.vertical, 12)
    }

    /// What the dial underneath is changing.
    private var badge: String {
        if tool == .filters { return recipe.look?.name ?? "ORIGINAL" }
        return Adjustment(rawValue: adjusting ?? "")?.name ?? "AUTO"
    }

    private var cropCanvas: some View {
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
                    .fill(Color(.systemBackground).opacity(0.65), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    CropFrame(frame: frame, lines: turning ? 8 : held == nil && pinched == nil ? 0 : 2)
                        .allowsHitTesting(false)
                    handles(frame, fitted: fitted)
                    if ratio != .freeform {
                        Button("Unlock Aspect Ratio", systemImage: "lock.fill") { use(.freeform) }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.white)
                            .shadow(radius: 3)
                            .frame(width: 36, height: 36)
                            .contentShape(.rect)
                            .position(x: frame.maxX - 34, y: frame.minY + 34)
                            .transition(.opacity)
                    }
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
                dragging = value.startLocation
                if pinched != nil { voided = value.startLocation }
                guard value.startLocation != voided else { return }
                let start = held ?? recipe.crop
                held = start
                var crop = start
                crop.origin.x = min(max(start.minX - value.translation.width / fitted.width, 0), 1 - start.width)
                crop.origin.y = min(max(start.minY - value.translation.height / fitted.height, 0), 1 - start.height)
                recipe.crop = crop
                // The frame stays put on screen while the picture moves.
                held = crop
            }
            .onEnded { _ in
                held = nil
                dragging = nil
                voided = nil
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                // Without `held`, the layout follows the crop: the frame stays
                // where it is and the picture zooms under it.
                let start = pinched ?? recipe.crop
                pinched = start
                held = nil
                voided = dragging
                let grow = min(max(1 / value.magnification, 0.1 / min(start.width, start.height)),
                               min(1 / start.width, 1 / start.height))
                let size = CGSize(width: start.width * grow, height: start.height * grow)
                recipe.crop = CGRect(x: min(max(start.midX - size.width / 2, 0), 1 - size.width),
                                     y: min(max(start.midY - size.height / 2, 0), 1 - size.height),
                                     width: size.width, height: size.height)
            }
            .onEnded { _ in pinched = nil }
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
                            guard pinched == nil else { return }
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
        guard let wanted = fixedShape else { return crop }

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

    /// The width over height the crop has to keep, if any.
    private var fixedShape: Double? {
        switch ratio {
        case .freeform: return nil
        case .square: return 1
        case .wallpaper:
            let screen = UIScreen.main.bounds.size
            return min(screen.width, screen.height) / max(screen.width, screen.height)
        case .original: return (shape > 1) == landscape ? shape : 1 / shape
        default:
            guard let sides = ratio.sides else { return nil }
            let long = Double(sides.0) / Double(sides.1)
            return landscape ? long : 1 / long
        }
    }

    /// Locks the frame to a shape, or lets it go.
    private func use(_ choice: Ratio) {
        let wasLocked = ratio != .freeform
        withAnimation(.easeInOut(duration: 0.25)) {
            ratio = choice
            if let wanted = fixedShape {
                let width = min(1, wanted / shape), height = min(1, shape / wanted)
                recipe.crop = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
            }
            if choice != .freeform || wasLocked {
                notice = choice == .freeform ? "ASPECT RATIO UNLOCKED" : "ASPECT RATIO LOCKED"
                notices += 1
            }
        }
    }

    // MARK: Bottom

    private var controls: some View {
        VStack(spacing: 14) {
            Group {
                switch tool {
                case .video:
                    TrimStrip(playback: playback, frames: frames, start: $recipe.trimStart, end: $recipe.trimEnd,
                              active: $trimming)
                case .adjust: adjustments
                case .filters: filters
                case .crop: if choosingRatio { ratios } else { dials }
                }
            }
            .frame(height: 118)
            .transition(.opacity)
            if needsCopy {
                Text("This will be saved as a new \(kind) in Immich.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 30) {
                if item.isVideo { tab("Video", "video.fill", .video) }
                tab("Adjust", "dial.min", .adjust)
                tab("Filters", "camera.filters", .filters)
                tab("Crop", "crop.rotate", .crop)
                // Not a tab to stay on: it opens straight into cleaning up.
                if !item.isVideo {
                    tab("Clean Up", "eraser", nil) {
                        withAnimation(.easeInOut(duration: 0.2)) { cleaning = true }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .glassEffect()
            .opacity(fading ? 0 : 1)
        }
        .disabled(source == nil)
    }

    private var dials: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ForEach(Dial.allCases, id: \.self) { kind in
                    let amount = self[kind]
                    Button { dial = kind } label: {
                        Group {
                            if dial == kind && (turning || amount != 0) {
                                Text("\(Int(amount.rounded()))").font(.subheadline.monospacedDigit())
                                    .foregroundStyle(amount > 0 ? Color.yellow : .primary)
                            } else {
                                Image(systemName: symbol(kind))
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background {
                            Circle().stroke(.primary.opacity(dial == kind ? 0.9 : 0.3), lineWidth: 1.5)
                        }
                        .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label(kind))
                }
            }
            RulerDial(value: Binding(get: { self[dial] }, set: { self[dial] = $0 }),
                      range: dial == .straighten ? -45...45 : -30...30, active: $turning)
        }
    }

    private var ratios: some View {
        VStack(spacing: 24) {
            HStack(spacing: 14) {
                orientation(landscape: false)
                orientation(landscape: true)
            }
            ScrollViewReader { strip in
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Ratio.allCases, id: \.self) { choice in
                            Button(choice.name(landscape: landscape)) {
                                use(choice)
                                withAnimation { strip.scrollTo(choice, anchor: .center) }
                            }
                            .buttonStyle(.plain)
                            .font(.footnote)
                            .foregroundStyle(choice == ratio ? .primary : .secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(.primary.opacity(choice == ratio ? 0.18 : 0), in: .capsule)
                            .contentShape(.rect)
                            .accessibilityAddTraits(choice == ratio ? .isSelected : [])
                            .id(choice)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, 150, for: .scrollContent)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                           .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
                .onAppear { strip.scrollTo(ratio, anchor: .center) }
            }
        }
    }

    /// The small upright or sideways box that turns the ratio.
    private func orientation(landscape sideways: Bool) -> some View {
        let on = ratio.turns && landscape == sideways
        return Button {
            guard landscape != sideways else { return }
            landscape = sideways
            use(ratio)
        } label: {
            RoundedRectangle(cornerRadius: 3)
                .fill(.primary.opacity(ratio.turns ? 0.45 : 0))
                .strokeBorder(.primary.opacity(ratio.turns ? 0.8 : 0.3), lineWidth: 1.5)
                .frame(width: sideways ? 28 : 20, height: sideways ? 20 : 28)
                .overlay { if on { Image(systemName: "checkmark").font(.caption2.bold()) } }
                .frame(width: 36, height: 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!ratio.turns)
        .accessibilityLabel(sideways ? "Landscape" : "Portrait")
        .accessibilityAddTraits(on ? .isSelected : [])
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

    /// Tools isn't built yet, so it opens nothing.
    private func tab(_ name: String, _ symbol: String, _ opens: Tool?, action: (() -> Void)? = nil) -> some View {
        let on = opens == tool
        return Button {
            if let action { action() }
            guard let opens, opens != tool else { return }
            let from = tool
            tool = opens
            if from == .video {
                playback.pause()
                Task { await takeFrame() }
            } else if opens == .video {
                Task { await preparePlayer() }
            } else if opens == .filters {
                makePreviews()
            }
        } label: {
            VStack(spacing: 2) {
                Circle().fill(on ? .yellow : .clear).frame(width: 4, height: 4)
                Image(systemName: symbol).font(.title3).frame(height: 24)
                Text(name).font(.caption2.weight(.medium))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(opens == nil && action == nil)
        .opacity(on ? 1 : 0.6)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Adjust

    private var adjustments: some View {
        let kind = Adjustment(rawValue: adjusting ?? "")
        return VStack(spacing: 14) {
            GeometryReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 18) {
                        autoButton
                        ForEach(Adjustment.allCases, id: \.self) { adjustmentButton($0) }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 3)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $adjusting, anchor: .center)
                .contentMargins(.horizontal, (proxy.size.width - 52) / 2, for: .scrollContent)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                                           .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
            .frame(height: 58)
            .sensoryFeedback(.selection, trigger: adjusting)

            RulerDial(value: Binding(get: { kind.map { recipe[$0] } ?? recipe.auto ?? 0 },
                                     set: { if let kind { recipe[kind] = $0 } else { strengthenAuto($0) } }),
                      range: kind?.range ?? -100...100, spacing: 2.4, every: 4, active: $fading)
                .opacity(kind == nil && recipe.auto == nil ? 0.35 : 1)
                .disabled(kind == nil && recipe.auto == nil)
        }
    }

    private var autoButton: some View {
        let on = recipe.auto != nil
        return Button {
            if adjusting == "auto" { toggleAuto() } else { withAnimation { adjusting = "auto" } }
        } label: {
            Image(systemName: "wand.and.stars")
                .font(.title2)
                .foregroundStyle(on ? Color(.systemBackground) : .primary)
                .frame(width: 52, height: 52)
                .background(.primary.opacity(on ? 0.65 : adjusting == "auto" ? 0.18 : 0), in: .circle)
                .overlay { Circle().stroke(.primary.opacity(on ? 0 : 0.3), lineWidth: 1.5) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(fading && adjusting != "auto" ? 0 : 1)
        .accessibilityLabel("Auto")
        .accessibilityAddTraits(on ? .isSelected : [])
        .id("auto")
    }

    private func adjustmentButton(_ kind: Adjustment) -> some View {
        let selected = adjusting == kind.rawValue
        let value = recipe[kind]
        let color: Color = value > 0 ? .yellow : .primary
        return Button {
            withAnimation { adjusting = kind.rawValue }
        } label: {
            Group {
                if selected && (fading || value != 0) {
                    Text("\(Int(value))").font(.subheadline.monospacedDigit()).foregroundStyle(color)
                } else {
                    Image(systemName: kind.symbol).font(.title2)
                }
            }
            .frame(width: 52, height: 52)
            .overlay {
                Circle().stroke(.primary.opacity(0.3), lineWidth: 1.5)
                // How far the dial is turned, clockwise from the top, backwards below zero.
                Circle()
                    .trim(from: 0, to: abs(value) / 100)
                    .stroke(color.opacity(selected ? 1 : 0.55), lineWidth: 1.5)
                    .rotationEffect(.degrees(-90))
                    .scaleEffect(x: value < 0 ? -1 : 1)
            }
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .opacity(fading && !selected ? 0 : 1)
        .accessibilityLabel(kind.name)
        .accessibilityValue("\(Int(value))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(kind.rawValue)
    }

    private func autoBase() -> [String: Double] {
        if let autoValues { return autoValues }
        guard let small else { return [:] }
        let values = EditRecipe.automatic(for: small)
        autoValues = values
        return values
    }

    private func toggleAuto() {
        var next = recipe
        for (name, value) in autoBase() {
            if let kind = Adjustment(rawValue: name) { next[kind] = recipe.auto == nil ? value : 0 }
        }
        next.auto = recipe.auto == nil ? 0 : nil
        recipe = next
    }

    private func strengthenAuto(_ strength: Double) {
        var next = recipe
        for (name, value) in autoBase() {
            guard let kind = Adjustment(rawValue: name) else { continue }
            next[kind] = min(max((value * (1 + strength / 100)).rounded(), kind.range.lowerBound), kind.range.upperBound)
        }
        next.auto = strength
        recipe = next
    }

    // MARK: Filters

    /// A small sample of the photo in every look.
    private func makePreviews() {
        guard let small else { return }
        let shrink = 200 / max(small.extent.width, small.extent.height)
        let tiny = small.transformed(by: .init(scaleX: shrink, y: shrink))
        var plain = recipe
        plain.amount = nil
        for look in [nil] + EditRecipe.Look.allCases.map(Optional.some) {
            plain.look = look
            previews[look?.rawValue ?? ""] = EditSource.picture(plain.apply(to: tiny))
        }
    }

    private var filters: some View {
        VStack(spacing: 14) {
            GeometryReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach([""] + EditRecipe.Look.allCases.map(\.rawValue), id: \.self) { id in
                            preview(id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $centered, anchor: .center)
                .contentMargins(.horizontal, (proxy.size.width - 46) / 2, for: .scrollContent)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                                           .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
            .frame(height: 56)
            .onChange(of: centered) {
                let look = centered.flatMap(EditRecipe.Look.init)
                guard look != recipe.look else { return }
                recipe.look = look
                recipe.amount = nil
            }
            .sensoryFeedback(.selection, trigger: centered)

            RulerDial(value: Binding(get: { recipe.amount ?? 100 },
                                     set: { recipe.amount = $0 == 100 ? nil : $0 }),
                      range: 0...100, spacing: 2.4, every: 4, active: $fading)
                .opacity(recipe.look == nil ? 0 : 1)
                .disabled(recipe.look == nil)
        }
    }

    private func preview(_ id: String) -> some View {
        let on = id == (centered ?? "")
        return Button {
            withAnimation { centered = id }
        } label: {
            Color.clear
                .frame(width: 46, height: 46)
                .overlay {
                    if let image = previews[id] {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                    }
                }
                .clipShape(.rect(cornerRadius: on ? 8 : 2))
                .overlay {
                    if on && fading {
                        Color.black.opacity(0.45).clipShape(.rect(cornerRadius: 8))
                        Text("\(Int(recipe.amount ?? 100))").font(.caption.monospacedDigit()).foregroundStyle(.white)
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary, lineWidth: on ? 2.5 : 0) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(EditRecipe.Look(rawValue: id)?.name ?? "ORIGINAL")
        .accessibilityAddTraits(on ? .isSelected : [])
        .id(id)
    }
}

/// The capsule around a pair of top buttons.
private struct Pill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .font(.title3)
            .tint(.primary)
            .foregroundStyle(.primary)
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
            context.stroke(grid, with: .color(.primary.opacity(0.45)), lineWidth: 0.5)
            context.stroke(Path(frame), with: .color(.primary.opacity(0.8)), lineWidth: 1)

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
            context.stroke(grips, with: .color(.primary), lineWidth: 3)
        }
    }
}

/// The ruler dragged under a fixed yellow mark.
private struct RulerDial: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Points between one value and the next.
    var spacing = 8.0
    /// How many values apart the ticks are.
    var every = 1.0
    @Binding var active: Bool
    @State private var start: Double?

    var body: some View {
        Canvas { context, size in
            let middle = size.width / 2
            for tick in stride(from: range.lowerBound, through: range.upperBound, by: every) {
                let x = middle + (tick - value) * spacing
                guard x > 0, x < size.width else { continue }
                let major = Int(tick) % (every == 1 ? 10 : 20) == 0
                // While dragging, the way back to zero lights up.
                let passed = active && tick >= min(0, value) && tick <= max(0, value)
                let fade = 1 - abs(x - middle) / middle
                context.fill(Path(CGRect(x: x - 0.75, y: major || passed ? 8 : 12, width: passed ? 1.5 : 1,
                                         height: major || passed ? 18 : 14)),
                             with: .color(.primary.opacity((major || passed ? 1 : 0.55) * fade)))
            }
            let zero = middle - value * spacing
            if abs(value) * spacing > 8 && zero > 0 && zero < size.width {
                context.fill(Path(ellipseIn: CGRect(x: zero - 2, y: 0, width: 4, height: 4)),
                             with: .color(.primary.opacity(0.5)))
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
                    let next = min(max(from - drag.translation.width / spacing, range.lowerBound), range.upperBound)
                    // Catch on zero.
                    value = abs(next) * spacing < 5 ? 0 : next.rounded()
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
            value = min(max(value + (direction == .increment ? 1 : -1), range.lowerBound), range.upperBound)
        }
    }
}
