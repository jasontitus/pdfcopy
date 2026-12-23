import SwiftUI
import PDFKit
import PDFCopyCore

/// Search highlights are independent of the copy selection, so OCR can keep progressing.
@MainActor
final class PDFSearchModel: ObservableObject {
    @Published var focusRequest = UUID()
    @Published var query = "" { didSet { if query != oldValue { schedule(navigate: true) } } }
    @Published private(set) var matches: [PDFSelection] = []
    @Published private(set) var currentIndex = -1
    @Published private(set) var searching = false
    /// The search stopped early because the query is too common to list every match.
    @Published private(set) var limited = false
    private weak var document: PDFDocument?
    private weak var view: PDFView?
    private var task: Task<Void, Never>?
    private var revision = UUID()
    /// Where each match starts, in the same order as `matches`.
    private var positions: [(page: Int, location: Int)] = []
    /// The current match's position. New OCR text can add matches before it.
    private var anchor: (page: Int, location: Int)?
    /// A new query has not scrolled to its first match yet, even if OCR restarted the search.
    private var needsNavigation = false
    private let matchLimit: Int

    init(matchLimit: Int = 2000) { self.matchLimit = matchLimit }

    var countLabel: String {
        if searching { return "Searching…" }
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        return matches.isEmpty ? "No matches" : "\(currentIndex + 1) of \(matches.count)\(limited ? "+" : "")"
    }

    func attach(document: PDFDocument?, view: PDFView) {
        self.view = view
        guard self.document !== document else { return }
        self.document = document
        schedule(navigate: false)
    }

    func reset() {
        task?.cancel(); revision = UUID()
        query = ""
        clearMatches(); searching = false; anchor = nil; needsNavigation = false
        view?.highlightedSelections = nil
        document = nil
    }

    func move(_ delta: Int) {
        guard !matches.isEmpty else { return }
        currentIndex = (currentIndex + delta + matches.count) % matches.count
        anchor = positions[currentIndex]
        highlight()
        view?.go(to: matches[currentIndex])
    }

    private func clearMatches() {
        matches = []; positions = []; currentIndex = -1; limited = false
    }

    private func schedule(navigate: Bool) {
        task?.cancel()
        let token = UUID(); revision = token
        if navigate { needsNavigation = true; anchor = nil }
        clearMatches()
        view?.highlightedSelections = nil
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let document, !document.isLocked else { searching = false; return }
        let limit = matchLimit
        searching = true
        task = Task { [weak self, document] in
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            var found: [PDFSelection] = [], starts: [(page: Int, location: Int)] = []
            for index in 0..<document.pageCount {
                guard !Task.isCancelled else { return }
                guard found.count < limit else { break }
                if let page = document.page(at: index), let string = page.string {
                    for range in TextMatcher.ranges(of: needle, in: string, limit: limit - found.count) {
                        guard let selection = page.selection(for: range) else { continue }
                        found.append(selection); starts.append((index, range.location))
                    }
                }
                // Keep scrolling, typing, and cancellation responsive between pages.
                await Task.yield()
            }
            guard let self, !Task.isCancelled, self.revision == token, self.document === document else { return }
            self.matches = found; self.positions = starts
            self.limited = found.count >= limit
            // Stay on the same match, or begin a new search at the page being read.
            let visiblePage = self.view?.currentPage.map { document.index(for: $0) } ?? 0
            let start = self.anchor ?? (visiblePage == NSNotFound ? 0 : visiblePage, 0)
            self.currentIndex = found.isEmpty ? -1 : starts.firstIndex { ($0.page, $0.location) >= start } ?? 0
            self.searching = false
            self.highlight()
            guard !found.isEmpty else { return }
            self.anchor = starts[self.currentIndex]
            if self.needsNavigation { self.needsNavigation = false; self.view?.go(to: found[self.currentIndex]) }
        }
    }

    private func highlight() {
        for (index, match) in matches.enumerated() {
            #if os(macOS)
            match.color = (index == currentIndex ? NSColor.systemOrange : .systemYellow).withAlphaComponent(0.45)
            #else
            match.color = (index == currentIndex ? UIColor.systemOrange : .systemYellow).withAlphaComponent(0.45)
            #endif
        }
        view?.highlightedSelections = matches
    }
}

struct PDFSearchBar: View {
    @ObservedObject var search: PDFSearchModel
    var recognizing: Bool
    var close: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in PDF", text: $search.query)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { search.move(1) }
                    .accessibilityIdentifier("pdfSearchField")
                Button { search.move(-1) } label: { Image(systemName: "chevron.up") }
                    .disabled(search.matches.isEmpty).accessibilityLabel("Previous match")
                Button { search.move(1) } label: { Image(systemName: "chevron.down") }
                    .disabled(search.matches.isEmpty).accessibilityLabel("Next match")
                Button { search.query = ""; close() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Close search")
            }
            HStack {
                Text(search.countLabel).monospacedDigit().accessibilityIdentifier("searchCount")
                if recognizing { Text("Results update as text is recognized.") }
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(10)
        .task { await Task.yield(); focused = true }
        .onChange(of: search.focusRequest) { _, _ in focused = true }
        #if os(macOS)
        .onExitCommand { search.query = ""; close() }
        #endif
    }
}
