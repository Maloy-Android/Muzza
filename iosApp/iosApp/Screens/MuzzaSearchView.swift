import SwiftUI

private enum MuzzaSearchCategory: String, CaseIterable {
    case songs, videos, albums, artists, profiles, playlists, community

    var title: String {
        switch self {
        case .songs: return "Songs"
        case .videos: return "Videos"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .profiles: return "Profiles"
        case .playlists: return "Playlists"
        case .community: return "Community"
        }
    }
}

struct MuzzaSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: MuzzaPlayback
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var query = ""
    @State private var category: MuzzaSearchCategory = .songs
    @State private var items: [MuzzaLiveItem] = []
    @State private var continuation: String?
    @State private var isLoading = false
    @State private var searched = false
    @State private var showResults = false
    @State private var submittedQuery = ""
    @State private var history: [MuzzaLiveItem] = []
    @State private var suggestions: [MuzzaLiveItem] = []
    @State private var recommended: [MuzzaLiveItem] = []
    @State private var searchError: String?
    @State private var pageError: String?
    @State private var requestID = UUID()
    @State private var loadedContinuations: Set<String> = []

    init(playback: MuzzaPlayback) {
        _playback = ObservedObject(wrappedValue: playback)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search Muzza", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { submit(query) }
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(12).background(Color(.secondarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    if showResults {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(MuzzaSearchCategory.allCases, id: \.self) { value in
                                let isSelected = category == value
                                Button { category = value } label: {
                                    Text(LocalizedStringKey(value.title)).font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 15).padding(.vertical, 9)
                                        .foregroundStyle(isSelected ? MuzzaAccent.stored.contrastColor : Color.primary)
                                        .background(isSelected ? MuzzaAccent.stored.effectiveColor : Color(.secondarySystemFill))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    }

                    if !showResults {
                        suggestionsView
                    } else {
                    searchResults
                    }
                    if showResults && isLoading {
                        MuzzaSongRowsSkeleton(count: 8)
                    } else if let searchError {
                        MuzzaErrorView(message: searchError) { Task { await search() } }
                    } else if showResults && searched && items.isEmpty {
                        MuzzaEmptyView(symbol: "magnifyingglass", message: "No results found.")
                    }
                    if let pageError {
                        MuzzaErrorView(message: pageError) { Task { await loadMore() } }
                    } else if showResults && continuation != nil && !isLoading {
                        MuzzaSongRowsSkeleton(count: 2)
                            .onAppear { Task { await loadMore() } }
                    }
                }
                .padding(16).padding(.bottom, 30)
            }
            .modifier(MuzzaPageBackground())
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .navigationDestination(for: MuzzaCollectionRoute.self) { MuzzaCollectionView(route: $0, playback: playback) }
            .task(id: "\(category.rawValue)-\(hideExplicit)-\(showResults)") { if showResults { await search() } }
            .task(id: query) { await loadSuggestions() }
            .onChange(of: query) { if $0 != submittedQuery { showResults = false } }
        }
    }

    private func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submittedQuery = trimmed
        query = trimmed
        showResults = true
        Task {
            await MuzzaAPI.addSearchHistory(trimmed)
        }
    }

    private func loadSuggestions() async {
        if !query.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
        guard !Task.isCancelled else { return }
        guard let response = try? await MuzzaAPI.searchSuggestions(query: query, hideExplicit: hideExplicit),
              !Task.isCancelled else { return }
        history = response.items.filter { $0.kind == "history" }
        suggestions = response.items.filter { $0.kind == "query" }
        recommended = response.sections.first?.items ?? []
    }

    @ViewBuilder
    private var suggestionsView: some View {
        if !recommended.isEmpty {
            Text("Search results").font(.headline)
            ForEach(Array(recommended.enumerated()), id: \.offset) { index, item in
                if item.kind == "song" {
                    MuzzaSongRow(
                        item: item, playback: playback, queue: recommended,
                        queueIndex: index, queueTitle: "Search"
                    )
                } else {
                    NavigationLink(value: MuzzaCollectionRoute(item: item)) { resultRow(item) }
                        .buttonStyle(.plain)
                }
            }
        }
        if !history.isEmpty {
            HStack {
                Text("Search history").font(.headline)
                Spacer()
                if query.isEmpty {
                    Button("Clear") {
                        history = []
                        Task { await MuzzaAPI.deleteSearchHistory(id: "") }
                    }
                    .font(.subheadline)
                }
            }
            ForEach(history, id: \.id) { item in
                suggestionRow(item, icon: "clock.arrow.circlepath", deletable: true)
            }
        }
        if !suggestions.isEmpty {
            Text("Suggestions").font(.headline)
            ForEach(suggestions, id: \.id) { item in
                suggestionRow(item, icon: "magnifyingglass", deletable: false)
            }
        }
    }

    private func suggestionRow(_ item: MuzzaLiveItem, icon: String, deletable: Bool) -> some View {
        HStack(spacing: 12) {
            Button { submit(item.title) } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon).foregroundStyle(.secondary)
                    Text(item.title).lineLimit(1)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if deletable {
                Button {
                    history.removeAll { $0.id == item.id }
                    Task { await MuzzaAPI.deleteSearchHistory(id: item.id) }
                } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                    .accessibilityLabel("Delete")
            }
            Button { query = item.title } label: {
                Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
            }
            .accessibilityLabel("Fill search field")
        }
    }

    private func resultRow(_ item: MuzzaLiveItem) -> some View {
        HStack(spacing: 12) {
            MuzzaArtwork(item: item, size: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
            if item.kind == "song" {
                MuzzaSongRow(
                    item: item, playback: playback, queue: items,
                    queueIndex: index, queueTitle: "\(category.title) search"
                )
            } else {
                NavigationLink(value: MuzzaCollectionRoute(item: item)) {
                    HStack(spacing: 12) {
                        MuzzaArtwork(item: item, size: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func search() async {
        let id = UUID()
        requestID = id
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        items = []
        continuation = nil
        loadedContinuations.removeAll()
        searchError = nil
        pageError = nil
        searched = false
        guard !text.isEmpty else {
            isLoading = false
            return
        }
        isLoading = true
        defer { if requestID == id { isLoading = false } }
        do {
            try await Task.sleep(nanoseconds: 350_000_000)
            let response = try await MuzzaAPI.search(
                query: text, category: category.rawValue, hideExplicit: hideExplicit, continuation: nil
            )
            guard !Task.isCancelled, requestID == id else { return }
            items = uniqueItems(response.items)
            continuation = response.continuation
            searched = true
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            searchError = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard !isLoading, let token = continuation, !loadedContinuations.contains(token) else { return }
        let id = requestID
        isLoading = true
        pageError = nil
        defer { if requestID == id { isLoading = false } }
        do {
            let response = try await MuzzaAPI.search(
                query: query.trimmingCharacters(in: .whitespacesAndNewlines),
                category: category.rawValue, hideExplicit: hideExplicit, continuation: token
            )
            guard !Task.isCancelled, requestID == id else { return }
            loadedContinuations.insert(token)
            items = uniqueItems(items + response.items)
            if response.continuation == token || response.continuation.map({ loadedContinuations.contains($0) }) == true {
                pageError = "YouTube returned an invalid continuation."
                continuation = nil
            } else {
                isLoading = false
                continuation = response.continuation
            }
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            pageError = error.localizedDescription
        }
    }

    private func uniqueItems(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        var seen = Set<String>()
        return items.filter { seen.insert("\($0.kind):\($0.id)").inserted }
    }
}
