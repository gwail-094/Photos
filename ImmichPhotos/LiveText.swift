import SwiftUI
import VisionKit

/// Apple's Live Text on a picture: the text in it can be selected, copied, looked up and translated.
/// It is all worked out on the iPhone.
@MainActor
final class LiveText: NSObject, ImageAnalysisInteractionDelegate {
    let interaction = ImageAnalysisInteraction()
    private static let analyzer = ImageAnalyzer()
    private var read: UIImage?
    private var task: Task<Void, Never>?

    override init() {
        super.init()
        interaction.delegate = self
    }

    func attach(to view: UIImageView) {
        view.isUserInteractionEnabled = true
        view.addInteraction(interaction)
    }

    /// Looks for text in the picture, once it has been still for a moment.
    func analyze(_ image: UIImage?) {
        guard image !== read else { return }
        read = image
        task?.cancel()
        interaction.analysis = nil
        interaction.preferredInteractionTypes = []
        guard let image, ImageAnalyzer.isSupported else { return }
        task = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let analysis = try? await Self.analyzer.analyze(image, configuration: .init([.text, .machineReadableCode]))
            guard !Task.isCancelled, let analysis else { return }
            interaction.analysis = analysis
            interaction.preferredInteractionTypes = .automatic
        }
    }

    /// Whether a touch there belongs to the text rather than to the photo.
    func claims(_ gesture: UIGestureRecognizer) -> Bool {
        guard let view = interaction.view else { return false }
        let point = gesture.location(in: view)
        return interaction.hasInteractiveItem(at: point) || interaction.hasActiveTextSelection
            && interaction.hasText(at: point)
    }
}
