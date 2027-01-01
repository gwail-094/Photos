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
struct SearchPhotosIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search Photos"
    static let description = IntentDescription("Finds photos in iPhoto by what is in them.")
    static let searchScopes: [StringSearchScope] = [.general]

    @Parameter(title: "Search For", requestValueDialog: "What should I search for?")
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        // Run without any words, it arrives empty rather than asking by itself.
        let words = criteria.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw $criteria.needsValueError("What should I search for?") }
        SiriSearch.shared.ask(words)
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
