import PaperKit
import PencilKit
import SwiftUI

/// Apple's own Markup tools over the photo.
struct MarkupView: View {
    let cancel: () -> Void
    let done: (PaperMarkup, String) -> Void
    @State private var editor: MarkupEditor
    @State private var caption: String
    @Environment(\.colorScheme) private var colorScheme

    init(picture: UIImage, marks: PaperMarkup, caption: String,
         cancel: @escaping () -> Void, done: @escaping (PaperMarkup, String) -> Void) {
        self.cancel = cancel
        self.done = done
        _editor = State(initialValue: MarkupEditor(picture: picture, marks: marks))
        _caption = State(initialValue: caption)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("Cancel", systemImage: "xmark", action: cancel)
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive())
                HStack(spacing: 22) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { editor.undo() }
                        .disabled(!editor.canUndo)
                    Button("Redo", systemImage: "arrow.uturn.forward") { editor.redo() }
                        .disabled(!editor.canRedo)
                }
                .labelStyle(.iconOnly)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassEffect()
                Text("Markup").font(.headline)
                Spacer()
                Button("Done", systemImage: "checkmark") {
                    if let marks = editor.marks { done(marks, caption) } else { cancel() }
                }
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.tint(.blue).interactive())
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
            .padding(.bottom, 8)
            MarkupCanvas(editor: editor)
                .ignoresSafeArea(.keyboard)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .onChange(of: editor.signing || editor.describing) { _, covered in editor.showTools(!covered) }
        .sheet(isPresented: $editor.signing) {
            SignatureSheet { editor.insert($0) }.modifier(SheetLook(scheme: colorScheme))
        }
        .sheet(isPresented: $editor.describing) {
            DescriptionSheet(caption: $caption).modifier(SheetLook(scheme: colorScheme))
        }
        .onAppear { editor.picker.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light }
    }
}

/// Sheets don't pick up the editor's own Light or Dark by themselves. `preferredColorScheme`
/// would, but it sticks to the whole app afterwards.
private struct SheetLook: ViewModifier {
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, scheme)
            .presentationBackground(scheme == .dark ? Color.black : Color.white)
    }
}

private struct SignatureSheet: View {
    let done: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var drawing = PKDrawing()

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                SignaturePad(drawing: $drawing)
                HStack(spacing: 12) {
                    Image(systemName: "xmark")
                    Rectangle().frame(height: 1)
                }
                .foregroundStyle(.tertiary)
                Text("Sign your name using your finger").font(.footnote).foregroundStyle(.secondary)
                Button("Clear", systemImage: "arrow.counterclockwise") { drawing = PKDrawing() }
                    .disabled(drawing.strokes.isEmpty)
            }
            .padding()
            .navigationTitle("New Signature")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(colorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        // Black ink, whatever the appearance it was written in.
                        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                            done(drawing.image(from: drawing.bounds.insetBy(dx: -4, dy: -4), scale: 3))
                        }
                        dismiss()
                    }
                    .disabled(drawing.strokes.isEmpty)
                }
            }
        }
        // A downward stroke mustn't pull the sheet away.
        .interactiveDismissDisabled()
    }
}

private struct SignaturePad: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: .black, width: 4)
        canvas.backgroundColor = .clear
        canvas.delegate = context.coordinator
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.pad = self
        if drawing.strokes.isEmpty && !canvas.drawing.strokes.isEmpty { canvas.drawing = drawing }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var pad: SignaturePad
        init(_ pad: SignaturePad) { self.pad = pad }
        func canvasViewDrawingDidChange(_ canvas: PKCanvasView) { pad.drawing = canvas.drawing }
    }
}

private struct DescriptionSheet: View {
    @Binding var caption: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                TextEditor(text: $text).focused($focused).scrollContentBackground(.hidden)
                Text("Add a description to help people understand what's in your image. This description is intended for use by VoiceOver and other assistive technologies.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("Image Description")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(colorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        caption = text
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            text = caption
            focused = true
        }
    }
}

/// Holds the PaperKit controller and its tool picker.
@MainActor @Observable
private final class MarkupEditor: NSObject, PaperMarkupViewController.Delegate, UIPopoverPresentationControllerDelegate {
    var canUndo = false
    var canRedo = false
    var describing = false
    var signing = false
    @ObservationIgnored let paper: PaperMarkupViewController
    @ObservationIgnored let picker = PKToolPicker()
    @ObservationIgnored let size: CGSize

    var marks: PaperMarkup? { paper.markup }

    init(picture: UIImage, marks: PaperMarkup) {
        size = marks.bounds.size
        paper = PaperMarkupViewController(markup: marks, supportedFeatureSet: .latest)
        super.init()
        let view = UIImageView(image: picture)
        view.frame = CGRect(origin: .zero, size: size)
        paper.contentView = view
        paper.delegate = self
        picker.addObserver(paper)
        // Ink goes on a photo, so it keeps its color in dark mode.
        picker.colorUserInterfaceStyle = .light
        paper.overrideUserInterfaceStyle = .light
        picker.accessoryItem = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] action in
            self?.add(from: action.sender as? UIBarButtonItem)
        })
        paper.pencilKitResponderState.activeToolPicker = picker
        paper.pencilKitResponderState.toolPickerVisibility = .visible
    }

    private func add(from button: UIBarButtonItem?) {
        let sign = UIAction(title: "Add Signature", image: UIImage(systemName: "signature")) { [weak self] _ in
            self?.afterMenu { self?.signing = true }
        }
        let describe = UIAction(title: "Image Description", image: UIImage(systemName: "accessibility")) { [weak self] _ in
            self?.afterMenu { self?.describing = true }
        }
        let menu = MarkupEditViewController(supportedFeatureSet: .latest, additionalActions: [sign, describe])
        menu.delegate = paper
        menu.modalPresentationStyle = .popover
        menu.popoverPresentationController?.barButtonItem = button
        menu.popoverPresentationController?.delegate = self
        paper.present(menu, animated: true)
    }

    /// The menu closes itself after a choice, so wait for it before showing a sheet.
    private func afterMenu(_ show: @escaping () -> Void) {
        paper.presentedViewController?.dismiss(animated: true)
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            show()
        }
    }

    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    /// The tool picker floats above sheets, so it has to step aside.
    func showTools(_ shown: Bool) {
        paper.pencilKitResponderState.toolPickerVisibility = shown ? .visible : .hidden
        if shown { paper.becomeFirstResponder() }
    }

    /// Puts a picture in the middle, at up to half the photo's width.
    func insert(_ image: UIImage) {
        guard var marks = paper.markup, let picture = image.cgImage, image.size.width > 0 else { return }
        let scale = min(size.width / 2 / image.size.width, size.height / 3 / image.size.height, 1.5)
        let fitted = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        marks.insertNewImage(picture, frame: CGRect(x: (size.width - fitted.width) / 2,
                                                    y: (size.height - fitted.height) / 2,
                                                    width: fitted.width, height: fitted.height))
        paper.markup = marks
        refresh()
    }

    func undo() {
        paper.undoManager?.undo()
        refresh()
    }

    func redo() {
        paper.undoManager?.redo()
        refresh()
    }

    private func refresh() {
        canUndo = paper.undoManager?.canUndo ?? false
        canRedo = paper.undoManager?.canRedo ?? false
    }

    func paperMarkupViewControllerDidChangeMarkup(_ controller: PaperMarkupViewController) { refresh() }
    func paperMarkupViewControllerDidChangeSelection(_ controller: PaperMarkupViewController) { refresh() }
    func paperMarkupViewControllerDidBeginDrawing(_ controller: PaperMarkupViewController) {}
    func paperMarkupViewControllerDidChangeContentVisibleFrame(_ controller: PaperMarkupViewController) {}
}

private struct MarkupCanvas: UIViewControllerRepresentable {
    let editor: MarkupEditor

    func makeUIViewController(context: Context) -> Host { Host(editor: editor) }
    func updateUIViewController(_ host: Host, context: Context) {}

    /// Fits the picture between the header and the tool picker.
    final class Host: UIViewController {
        private let editor: MarkupEditor
        private var fitted = CGSize.zero

        init(editor: MarkupEditor) {
            self.editor = editor
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            addChild(editor.paper)
            view.addSubview(editor.paper.view)
            editor.paper.didMove(toParent: self)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let area = view.bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: 110, right: 0))
            guard area.size != fitted, area.width > 0, area.height > 0, editor.size.width > 0 else { return }
            fitted = area.size
            let scale = min(area.width / editor.size.width, area.height / editor.size.height)
            // Just the photo's own space, so that no canvas of another color shows around it.
            let size = CGSize(width: editor.size.width * scale, height: editor.size.height * scale)
            editor.paper.view.frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                             width: size.width, height: size.height)
            editor.paper.zoomRange = scale...(scale * 8)
            editor.paper.view.layoutIfNeeded()
            editor.paper.scrollConfiguration.zoomScale = scale
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            editor.paper.becomeFirstResponder()
        }
    }
}
