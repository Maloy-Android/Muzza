import SwiftUI

private enum MuzzaSearchCategory: String, CaseIterable, Hashable {
    case all, songs, videos, albums, artists, profiles, community, playlists

    var title: String {
        switch self {
        case .all: return "All"
        case .songs: return "Songs"
        case .videos: return "Videos"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .profiles: return "Profiles"
        case .community: return "Community playlists"
        case .playlists: return "Featured playlists"
        }
    }

    var canPlayAll: Bool { self == .songs || self == .videos }
    var localizedTitle: String { NSLocalizedString(title, comment: "") }
}

private struct MuzzaSearchRoute: Hashable {
    let query: String
}

private struct MuzzaSuggestionRequest: Hashable {
    let query: String
    let hideExplicit: Bool
}

struct MuzzaSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: MuzzaPlayback
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @AppStorage("muzza.pauseSearchHistory") private var pauseSearchHistory = false
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var path = NavigationPath()
    @State private var history: [MuzzaLiveItem] = []
    @State private var suggestions: [MuzzaLiveItem] = []
    @State private var recommended: [MuzzaLiveItem] = []
    @State private var suggestionError: String?
    @State private var suggestionRequestID = UUID()
    @State private var suggestionRetryTask: Task<Void, Never>?
    @State private var suggestionsVisible = false
    @State private var isDeletingHistory = false
    @State private var confirmation: MuzzaConfirmationRequest?

    init(playback: MuzzaPlayback, initialQuery: String = "") {
        _playback = ObservedObject(wrappedValue: playback)
        _query = State(initialValue: initialQuery)
    }
    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        suggestionsView
                        if let suggestionError {
                            MuzzaErrorView(message: suggestionError) {
                                retrySuggestions()
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .modifier(MuzzaPageBackground())
            .muzzaConfirmation(request: $confirmation)
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        searchFocused = false
                        dismiss()
                    }
                }
            }
            .navigationDestination(for: MuzzaSearchRoute.self) { route in
                MuzzaSearchResultsView(query: route.query, playback: playback, path: $path) {
                    if !path.isEmpty { path.removeLast(path.count) }
                }
            }
            .navigationDestination(for: MuzzaCollectionRoute.self) {
                MuzzaCollectionView(route: $0, playback: playback)
                    .navigationBarBackButtonHidden(false)
                    .toolbar(.visible, for: .navigationBar)
            }
            .task(id: MuzzaSuggestionRequest(query: query, hideExplicit: hideExplicit)) {
                await loadSuggestions(for: query, hideExplicit: hideExplicit)
            }
            .onChange(of: query) { _ in
                suggestionRetryTask?.cancel()
                suggestions = []
                recommended = []
                suggestionError = nil
            }
            .onChange(of: hideExplicit) { _ in
                suggestionRetryTask?.cancel()
                suggestions = []
                recommended = []
                suggestionError = nil
            }
            .onAppear {
                suggestionsVisible = true
                searchFocused = true
            }
            .onDisappear {
                suggestionsVisible = false
                suggestionRequestID = UUID()
                suggestionRetryTask?.cancel()
                suggestionRetryTask = nil
            }
        }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search Muzza", text: $query)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { submit(query) }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(12)
        .background(Color(.secondarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        searchFocused = false
        path.append(MuzzaSearchRoute(query: trimmed))
        if !pauseSearchHistory {
            Task {
                do {
                    try await MuzzaAPI.addSearchHistoryChecked(trimmed)
                } catch is CancellationError {
                } catch {
                    playback.message = "\(NSLocalizedString("Search history", comment: "")): \(error.localizedDescription)"
                }
            }
        }
    }

    private func loadSuggestions(for text: String, hideExplicit: Bool) async {
        guard !Task.isCancelled, query == text, self.hideExplicit == hideExplicit else { return }
        let id = UUID()
        suggestionRequestID = id
        do {
            if !text.isEmpty { try await Task.sleep(nanoseconds: 250_000_000) }
            let response = try await MuzzaAPI.searchSuggestions(query: text, hideExplicit: hideExplicit)
            guard !Task.isCancelled, suggestionRequestID == id,
                  query == text, self.hideExplicit == hideExplicit else { return }
            history = response.items.filter { $0.kind == "history" }
            suggestions = response.items.filter { $0.kind == "query" }
            recommended = response.sections.first?.items ?? []
            suggestionError = response.suggestionsError
        } catch {
            guard !(error is CancellationError), !Task.isCancelled, suggestionRequestID == id,
                  query == text, self.hideExplicit == hideExplicit else { return }
            suggestionError = error.localizedDescription
        }
    }

    private func retrySuggestions() {
        suggestionRetryTask?.cancel()
        let text = query
        let explicit = hideExplicit
        suggestionRetryTask = Task {
            await loadSuggestions(for: text, hideExplicit: explicit)
        }
    }

    @ViewBuilder
    private var suggestionsView: some View {
        if !recommended.isEmpty {
            Text("Search results").font(.headline)
            ForEach(Array(recommended.enumerated()), id: \.offset) { index, item in
                MuzzaSearchItemRow(
                    item: item, playback: playback, queue: recommended, queueIndex: index,
                    queueTitle: "Search", startsRadio: true, path: $path
                )
            }
        }
        if !history.isEmpty {
            HStack {
                Text("Search history").font(.headline)
                Spacer()
                if query.isEmpty {
                    Button("Clear") {
                        confirmation = MuzzaConfirmationRequest(
                            title: "Clear search history?",
                            message: Text("Remove all searches from your history?"),
                            confirmTitle: "Clear"
                        ) {
                            deleteHistory(id: nil)
                        }
                    }
                        .font(.subheadline)
                        .disabled(isDeletingHistory)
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
                    confirmation = MuzzaConfirmationRequest(
                        title: "Delete search?",
                        message: Text("Remove “\(item.title)” from your search history?"),
                        confirmTitle: "Delete"
                    ) {
                        deleteHistory(id: item.id)
                    }
                } label: {
                    Image(systemName: "xmark").foregroundStyle(.secondary)
                }
                .accessibilityLabel("Delete")
                .disabled(isDeletingHistory)
            }
            Button {
                query = item.title
                searchFocused = true
            } label: {
                Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
            }
            .accessibilityLabel("Fill search field")
        }
    }

    private func deleteHistory(id: String?) {
        guard !isDeletingHistory else { return }
        isDeletingHistory = true
        suggestionRetryTask?.cancel()
        suggestionRetryTask = nil
        suggestionRequestID = UUID()
        let previousHistory = history
        let previousQuery = query
        if let id {
            history.removeAll { $0.id == id }
        } else {
            history = []
        }
        Task {
            defer { isDeletingHistory = false }
            do {
                try await MuzzaAPI.deleteSearchHistoryChecked(id: id ?? "")
                if suggestionsVisible {
                    await loadSuggestions(for: query, hideExplicit: hideExplicit)
                }
            } catch {
                if suggestionsVisible, query == previousQuery { history = previousHistory }
                if !(error is CancellationError) {
                    playback.message = "\(NSLocalizedString("Search history", comment: "")): \(error.localizedDescription)"
                }
            }
        }
    }
}

private struct MuzzaSearchPage {
    var requestID = UUID()
    var items: [MuzzaLiveItem] = []
    var sections: [MuzzaLiveSection] = []
    var continuation: String?
    var loadedContinuations: Set<String> = []
    var isLoading = false
    var isLoadingMore = false
    var loaded = false
    var error: String?
    var pageError: String?
}

private struct MuzzaSearchLoadKey: Hashable {
    let category: MuzzaSearchCategory
    let hideExplicit: Bool
}

private struct MuzzaSearchResultsView: View {
    let query: String
    @ObservedObject var playback: MuzzaPlayback
    @Binding var path: NavigationPath
    let editSearch: () -> Void
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var category: MuzzaSearchCategory = .all
    @State private var scrollToTopRevision = 0
    @State private var pages: [MuzzaSearchCategory: MuzzaSearchPage] = [:]
    @State private var cacheExplicit: Bool?
    @State private var selecting = false
    @State private var selectedSongIDs = Set<String>()

    init(
        query: String,
        playback: MuzzaPlayback,
        path: Binding<NavigationPath>,
        editSearch: @escaping () -> Void
    ) {
        self.query = query
        _playback = ObservedObject(wrappedValue: playback)
        _path = path
        self.editSearch = editSearch
    }

    private var loadKey: MuzzaSearchLoadKey {
        MuzzaSearchLoadKey(category: category, hideExplicit: hideExplicit)
    }

    var body: some View {
        VStack(spacing: 0) {
            categoryChips
            Divider()
            if let page = pages[category], page.loaded, cacheExplicit == hideExplicit {
                let songs = selectableSongs(page, category: category)
                if !songs.isEmpty {
                    HStack {
                        Button(LocalizedStringKey(selecting ? "Done" : "Select")) {
                            selecting.toggle()
                            selectedSongIDs.removeAll()
                        }
                        if selecting {
                            Button("Select all") { selectedSongIDs = Set(songs.map(\.id)) }
                            MuzzaBatchSongActions(
                                items: songs.filter { selectedSongIDs.contains($0.id) }, playback: playback
                            ) { selectedSongIDs.removeAll() }
                        }
                        Spacer()
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Color.clear.frame(height: 0).id("search-results-top")
                        if cacheExplicit != hideExplicit {
                            MuzzaSongRowsSkeleton(count: 8)
                        } else if let page = pages[category] {
                            resultContent(page, category: category)
                        } else {
                            MuzzaSongRowsSkeleton(count: 8)
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 72)
                }
                .onChange(of: scrollToTopRevision) { _ in
                    withAnimation { proxy.scrollTo("search-results-top", anchor: .top) }
                }
            }
        }
        .modifier(MuzzaPageBackground())
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(false)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button(action: editSearch) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                        Text(query).lineLimit(1)
                    }
                }
                .accessibilityLabel("Edit search")
            }
        }
        .overlay(alignment: .bottomTrailing) { playAllButton }
        .onChange(of: hideExplicit) { _ in
            selecting = false
            selectedSongIDs.removeAll()
        }
        .task(id: loadKey) {
            let key = loadKey
            await load(category: key.category, hideExplicit: key.hideExplicit)
        }
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MuzzaSearchCategory.allCases, id: \.self) { value in
                    let isSelected = category == value
                    Button {
                        category = value
                        selecting = false
                        selectedSongIDs.removeAll()
                        scrollToTopRevision &+= 1
                    } label: {
                        Text(LocalizedStringKey(value.title))
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 15)
                            .padding(.vertical, 9)
                            .foregroundStyle(isSelected ? MuzzaAccent.stored.contrastColor : Color.primary)
                            .background(isSelected ? MuzzaAccent.stored.effectiveColor : Color(.secondarySystemFill))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private func resultContent(_ page: MuzzaSearchPage, category: MuzzaSearchCategory) -> some View {
        if page.isLoading {
            MuzzaSongRowsSkeleton(count: 8)
        } else if let error = page.error {
            MuzzaErrorView(message: error) {
                Task { await load(category: category, hideExplicit: hideExplicit, force: true) }
            }
        } else if page.loaded {
            if category == .all {
                if page.sections.isEmpty {
                    MuzzaEmptyView(symbol: "magnifyingglass", message: "No results found.")
                }
                ForEach(Array(page.sections.enumerated()), id: \.offset) { _, section in
                    Text(LocalizedStringKey(summaryTitle(section)))
                        .font(.headline)
                        .padding(.top, 4)
                    ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                        selectableRow(item, queue: [item], index: 0, title: item.title, startsRadio: true)
                    }
                }
            } else {
                ForEach(Array(page.items.enumerated()), id: \.offset) { index, item in
                    selectableRow(item, queue: page.items, index: index,
                                  title: category.localizedTitle, startsRadio: false)
                }
                if page.items.isEmpty && page.continuation == nil && page.pageError == nil {
                    MuzzaEmptyView(symbol: "magnifyingglass", message: "No results found.")
                }
                if page.isLoadingMore {
                    MuzzaSongRowsSkeleton(count: 2)
                } else if let error = page.pageError {
                    MuzzaErrorView(message: error) {
                        Task {
                            if page.continuation == nil {
                                await load(category: category, hideExplicit: hideExplicit, force: true)
                            } else {
                                await loadMore(category: category, hideExplicit: hideExplicit)
                            }
                        }
                    }
                } else if page.continuation != nil {
                    MuzzaSongRowsSkeleton(count: 2)
                        .onAppear {
                            Task { await loadMore(category: category, hideExplicit: hideExplicit) }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private var playAllButton: some View {
        if !selecting, cacheExplicit == hideExplicit, category.canPlayAll,
           let page = pages[category], page.loaded {
            let songs = page.items.filter { $0.kind == "song" }
            if let first = songs.first {
                Button {
                    playback.play(first, in: songs, startingAt: 0, queueTitle: category.localizedTitle)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(MuzzaAccent.stored.contrastColor)
                        .frame(width: 56, height: 56)
                        .background(MuzzaAccent.stored.effectiveColor)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(radius: 4, y: 2)
                }
                .accessibilityLabel("Play all")
                .padding(16)
            }
        }
    }

    private func selectableSongs(_ page: MuzzaSearchPage, category: MuzzaSearchCategory) -> [MuzzaLiveItem] {
        let items = category == .all ? page.sections.flatMap(\.items) : page.items
        return uniqueItems(items.filter { $0.kind == "song" })
    }

    @ViewBuilder
    private func selectableRow(
        _ item: MuzzaLiveItem, queue: [MuzzaLiveItem], index: Int, title: String, startsRadio: Bool
    ) -> some View {
        MuzzaSelectableSongRow(
            title: item.title, selecting: selecting && item.kind == "song",
            selected: selectedSongIDs.contains(item.id),
            toggle: {
                if !selectedSongIDs.insert(item.id).inserted { selectedSongIDs.remove(item.id) }
            }
        ) {
            MuzzaSearchItemRow(
                item: item, playback: playback, queue: queue, queueIndex: index,
                queueTitle: title, startsRadio: startsRadio, path: $path
            )
        }
    }

    private func summaryTitle(_ section: MuzzaLiveSection) -> String {
        switch section.sourceKey ?? "" {
        case "search:0": return "Top results"
        case "search:1": return "Songs"
        case "search:2": return "Videos"
        case "search:3": return "Albums"
        case "search:4": return "Featured playlists"
        case "search:5": return "Community playlists"
        case "search:6": return "Artists"
        case "search:7": return "Profiles"
        case "search:8": return "Other"
        default: return section.title
        }
    }

    private func load(category: MuzzaSearchCategory, hideExplicit: Bool, force: Bool = false) async {
        guard !Task.isCancelled, self.hideExplicit == hideExplicit else { return }
        if cacheExplicit != hideExplicit {
            pages.removeAll()
            cacheExplicit = hideExplicit
        }
        if !force, pages[category]?.loaded == true { return }
        if self.category == category {
            selecting = false
            selectedSongIDs.removeAll()
        }

        var page = MuzzaSearchPage()
        let id = page.requestID
        page.isLoading = true
        pages[category] = page
        do {
            let response = try await MuzzaAPI.search(
                query: query, category: category.rawValue, hideExplicit: hideExplicit, continuation: nil
            )
            guard !Task.isCancelled, self.hideExplicit == hideExplicit,
                  cacheExplicit == hideExplicit, pages[category]?.requestID == id else { return }
            page.items = uniqueItems(response.items)
            page.sections = response.sections
            page.continuation = category == .all ? nil : response.continuation
            page.isLoading = false
            page.loaded = true
            pages[category] = page
        } catch {
            guard !Task.isCancelled, self.hideExplicit == hideExplicit,
                  cacheExplicit == hideExplicit, pages[category]?.requestID == id else { return }
            page.isLoading = false
            page.error = error.localizedDescription
            pages[category] = page
        }
    }

    private func loadMore(category: MuzzaSearchCategory, hideExplicit: Bool) async {
        guard category != .all, self.hideExplicit == hideExplicit, cacheExplicit == hideExplicit,
              var page = pages[category], page.loaded, !page.isLoadingMore,
              let token = page.continuation, !page.loadedContinuations.contains(token) else { return }
        let id = page.requestID
        page.isLoadingMore = true
        page.pageError = nil
        pages[category] = page
        do {
            let response = try await MuzzaAPI.search(
                query: query, category: category.rawValue, hideExplicit: hideExplicit, continuation: token
            )
            guard !Task.isCancelled, self.hideExplicit == hideExplicit, cacheExplicit == hideExplicit,
                  var latest = pages[category], latest.requestID == id, latest.continuation == token else { return }
            latest.isLoadingMore = false
            latest.loadedContinuations.insert(token)
            latest.items = uniqueItems(latest.items + response.items)
            if response.continuation == token
                || response.continuation.map({ latest.loadedContinuations.contains($0) }) == true {
                latest.pageError = NSLocalizedString("YouTube returned an invalid continuation.", comment: "")
                latest.continuation = nil
            } else {
                latest.continuation = response.continuation
            }
            pages[category] = latest
        } catch {
            guard !Task.isCancelled, self.hideExplicit == hideExplicit, cacheExplicit == hideExplicit,
                  var latest = pages[category], latest.requestID == id, latest.continuation == token else { return }
            latest.isLoadingMore = false
            latest.pageError = error.localizedDescription
            pages[category] = latest
        }
    }

    private func uniqueItems(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        var seen = Set<String>()
        return items.filter { seen.insert("\($0.kind):\($0.id)").inserted }
    }
}

private struct MuzzaSearchItemRow: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback
    let queue: [MuzzaLiveItem]
    let queueIndex: Int
    let queueTitle: String
    let startsRadio: Bool
    @Binding var path: NavigationPath
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var collectionLoadTask: Task<Void, Never>?
    @State private var isLoadingCollection = false

    init(
        item: MuzzaLiveItem,
        playback: MuzzaPlayback,
        queue: [MuzzaLiveItem],
        queueIndex: Int,
        queueTitle: String,
        startsRadio: Bool,
        path: Binding<NavigationPath>
    ) {
        self.item = item
        _playback = ObservedObject(wrappedValue: playback)
        self.queue = queue
        self.queueIndex = queueIndex
        self.queueTitle = queueTitle
        self.startsRadio = startsRadio
        _path = path
    }

    var body: some View {
        if item.kind == "song" {
            MuzzaSongRow(
                item: item, playback: playback, queue: queue, queueIndex: queueIndex,
                queueTitle: queueTitle, onPlay: play
            )
        } else {
            HStack(spacing: 8) {
                NavigationLink(value: MuzzaCollectionRoute(item: item)) {
                    HStack(spacing: 12) {
                        MuzzaArtwork(item: item, size: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if ["album", "artist", "playlist"].contains(item.kind) {
                    Menu { collectionActions } label: {
                        if isLoadingCollection {
                            ProgressView().frame(width: 38, height: 38)
                        } else {
                            Image(systemName: "ellipsis")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(MuzzaAccent.stored.effectiveColor)
                                .frame(width: 38, height: 38)
                                .background(Color(.secondarySystemFill))
                                .clipShape(Circle())
                        }
                    }
                    .accessibilityLabel("Collection actions")
                }
            }
            .contextMenu { collectionActions }
            .onDisappear {
                collectionLoadTask?.cancel()
                collectionLoadTask = nil
            }
        }
    }

    private func play() {
        if playback.current?.id == item.id {
            playback.toggle()
        } else if startsRadio {
            playback.startRadio(item)
        } else {
            playback.play(item, in: queue, startingAt: queueIndex, queueTitle: queueTitle)
        }
    }

    @ViewBuilder
    private var collectionActions: some View {
        if ["album", "artist", "playlist"].contains(item.kind) {
            MuzzaCollectionPlaybackActions(item: item, playback: playback)
            Button { playback.toggleSaved(item) } label: {
                Label(
                    playback.isSaved(item) ? "Remove from library" : "Save",
                    systemImage: playback.isSaved(item) ? "bookmark.slash" : "bookmark"
                )
            }
            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
            if ["album", "playlist"].contains(item.kind), hasEditablePlaylist {
                Button(action: addCollectionToPlaylist) {
                    Label("Add to playlist", systemImage: "text.badge.plus")
                }
                .disabled(isLoadingCollection || playback.isLibraryBusy)
            }
            ForEach(muzzaNavigationTargets(for: item)) { target in
                Button { path.append(MuzzaCollectionRoute(item: target.item)) } label: {
                    Label(target.title, systemImage: target.systemImage)
                }
            }
        }
    }

    private var hasEditablePlaylist: Bool {
        !playback.playlists.isEmpty
    }

    private func addCollectionToPlaylist() {
        guard !isLoadingCollection else { return }
        isLoadingCollection = true
        let route = MuzzaCollectionRoute(item: item)
        let scope = playback.accountScope
        let explicit = hideExplicit
        collectionLoadTask = Task { @MainActor in
            defer {
                isLoadingCollection = false
                collectionLoadTask = nil
            }
            do {
                var response = try await MuzzaAPI.collection(route, hideExplicit: explicit, forceRemote: true)
                var songs = response.items.filter { $0.kind == "song" && !$0.id.isEmpty }
                let playlistID = response.collection?.playlistId ?? item.playlistId
                var seen = Set<String>()
                while let token = response.continuation {
                    guard !token.isEmpty, seen.insert(token).inserted else {
                        throw MuzzaAPIError.requestFailed("YouTube returned an invalid continuation.")
                    }
                    response = try await MuzzaAPI.collection(
                        route, hideExplicit: explicit, continuation: token, playlistId: playlistID
                    )
                    songs += response.items.filter { $0.kind == "song" && !$0.id.isEmpty }
                }
                try Task.checkCancellation()
                guard playback.accountScope == scope else {
                    throw MuzzaAPIError.requestFailed(NSLocalizedString("The account changed while loading the collection.", comment: ""))
                }
                songs = try playback.playlistTracks(
                    songs, kind: item.kind, id: item.id, hideExplicit: explicit
                )
                guard !songs.isEmpty else {
                    throw MuzzaAPIError.requestFailed(NSLocalizedString("This collection has no playable songs.", comment: ""))
                }
                guard hasEditablePlaylist else {
                    throw MuzzaAPIError.requestFailed(NSLocalizedString("No playlists available", comment: ""))
                }
                playback.presentAddToPlaylist(for: songs)
            } catch is CancellationError {
            } catch {
                playback.message = error.localizedDescription
            }
        }
    }
}
