import SwiftUI

/// How the library is laid out: by year, by month, or every photo.
enum LibraryScale: String, CaseIterable, Identifiable {
    case years = "Years", months = "Months", all = "All"
    var id: Self { self }
}

/// What the library and the tabs around it share.
@MainActor @Observable
final class LibraryBarState {
    var scale = LibraryScale.all
    var selecting = false
    /// Counts presses of Library while it is already showing.
    var bottomRequests = 0
}
