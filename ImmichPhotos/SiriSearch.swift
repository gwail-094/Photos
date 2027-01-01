import AppIntents
import SwiftUI

/// What Siri or Shortcuts asked to search for, until the app has shown it.
@MainActor @Observable
final class SiriSearch {
    static let shared = SiriSearch()
    private(set) var count = 0
    private var words: String?

    func ask(_ words: String) {
        self.words = words
        count += 1
    }

    func take() -> String? {
        defer { words = nil }
        return words
    }
}

/// Opens iPhoto on the results. Immich does the looking, by what is in the picture.
///
/// The words are plain text: Siri can take any spoken answer as text, but could not make
/// one into a system search term, and kept asking again.
struct SearchPhotosIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Photos"
    static let description = IntentDescription("Finds photos in iPhoto by what is in them.")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Search For", requestValueDialog: "What should I search for?")
    var words: String

    @MainActor
    func perform() async throws -> some IntentResult {
        let asked = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { throw $words.needsValueError("What should I search for?") }
        SiriSearch.shared.ask(asked)
        return .result()
    }
}

struct PhotoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchPhotosIntent(),
                    phrases: ["Search \(.applicationName)",
                              "Search in \(.applicationName)",
                              "Find photos in \(.applicationName)"],
                    shortTitle: "Search iPhoto",
                    systemImageName: "magnifyingglass")
    }
}
