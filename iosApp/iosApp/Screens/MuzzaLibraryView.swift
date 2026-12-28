import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct MuzzaHistoryEntry: Identifiable {
    let index: Int
    let item: MuzzaLiveItem

    var id: String { item.id }
}

private struct MuzzaHistoryGroup: Identifiable {
    let title: String
    var entries: [MuzzaHistoryEntry]

    var id: String { title }
}

private func muzzaLocalizedCount(
    _ count: Int,
    singular: String,
    few: String,
    plural: String
) -> String {
    let wordKey: String
    if Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true {
        let lastTwo = abs(count) % 100
        let last = lastTwo % 10
        if (11...14).contains(lastTwo) {
            wordKey = plural
        } else if last == 1 {
            wordKey = singular
        } else if (2...4).contains(last) {
            wordKey = few
        } else {
            wordKey = plural
        }
    } else {
        wordKey = count == 1 ? singular : plural
    }
    let word = NSLocalizedString(wordKey, comment: "")
    return String.localizedStringWithFormat(NSLocalizedString("%lld %@", comment: ""), Int64(count), word)
}

struct MuzzaCollectionTitleFramePreferenceKey: PreferenceKey {
    static var defaultValue: CGRect = .null

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

private enum MuzzaLibraryCategory: String, CaseIterable, Hashable {
    case playlists = "Playlists"
    case songs = "Songs"
    case albums = "Albums"
    case artists = "Artists"
    case downloads = "Downloads"
    case history = "History"
    case stats = "Statistics"
}

private enum MuzzaLibrarySort: String, CaseIterable {
    case recent = "Recently Added"
    case title = "Title"
    case reverseTitle = "Title (Z-A)"
}

private enum MuzzaArtistFilter: String, CaseIterable {
    case liked = "Liked"
    case profiles = "Profiles"
    case library = "Library"
}

private enum MuzzaAlbumFilter: String, CaseIterable {
    case liked = "Liked"
    case library = "Library"
}

private enum MuzzaSongFilter: String, CaseIterable {
    case liked = "Liked"
    case library = "Library"
}

private enum MuzzaPlaylistFilter: String, CaseIterable {
    case liked = "Liked"
    case local = "Local"
}

private struct MuzzaLibraryCategoryView: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    let category: MuzzaLibraryCategory
    @Environment(\.muzzaBottomOverlayInset) private var bottomOverlayInset
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var showPlaylistDialog = false
    @State private var fabVisible = true
    @State private var fabLastY: CGFloat = 0
    @State private var playlistName = ""
    @State private var syncPlaylist = false
    @State private var playlistToRename: MuzzaLiveItem?
    @State private var confirmation: MuzzaConfirmationRequest?
    @AppStorage("muzza.librarySort") private var sortMode: MuzzaLibrarySort = .recent
    @AppStorage("muzza.librarySongFilter") private var songFilter: MuzzaSongFilter = .liked
    @AppStorage("muzza.libraryAlbumFilter") private var albumFilter: MuzzaAlbumFilter = .liked
    @AppStorage("muzza.libraryArtistFilter") private var artistFilter: MuzzaArtistFilter = .liked
    @AppStorage("muzza.libraryPlaylistFilter") private var playlistFilter: MuzzaPlaylistFilter = .liked
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var isRemovingSelectedLibrarySongs = false
    @State private var navigationDestination: MuzzaCollectionRoute?
    @State private var playlistCreatorError: String?
    @State private var playlistSearchText = ""
    @State private var librarySearchText = ""
    @State private var historySearchText = ""
    @State private var completeHistory: [MuzzaLiveItem] = []
    @State private var isLoadingHistory = false
    @State private var historyLoaded = false
    @State private var historyError: String?
    @State private var groupedHistory: [MuzzaHistoryGroup] = []
    @State private var historyRefreshPending = false
    @State private var filterSnapshot: MuzzaLibraryFilterSnapshot?
    @State private var filterSnapshotScope = ""
    @State private var filterSnapshotError: String?
    @State private var filterSnapshotRequestID = UUID()
    @State private var fetchedLibraryAlbums: [String: MuzzaLiveItem] = [:]
    @State private var albumMetadataError: String?
    @State private var albumMetadataRetry = 0

    private static let historyDateParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    init(category: MuzzaLibraryCategory, playback: MuzzaPlayback, account: MuzzaAccount) {
        self.category = category
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
    }

    private var liked: [MuzzaLiveItem] {
        playback.liked.filter { !hideExplicit || !($0.explicit ?? false) }
    }

    private var recent: [MuzzaLiveItem] {
        let items = category == .history && historyLoaded ? completeHistory : playback.recent
        return items.filter { !hideExplicit || !($0.explicit ?? false) }
    }

    private var sortedSongs: [MuzzaLiveItem] {
        let items = (songFilter == .liked ? liked : playback.librarySongs)
            .filter { !hideExplicit || !($0.explicit ?? false) }
        return sortMode == .recent ? items : sortByTitle(items)
    }

    private var sortedDownloads: [MuzzaLiveItem] {
        let items = playback.downloads.filter { !hideExplicit || !($0.explicit ?? false) }
        return sortMode == .recent ? items : sortByTitle(items)
    }

    private var sortedRecent: [MuzzaLiveItem] {
        sortMode == .recent ? recent : sortByTitle(recent)
    }

    private var sortedAlbums: [MuzzaLiveItem] {
        let items = albumFilter == .liked ? playback.albums : albumsInLibrary
        return sortMode == .recent ? items : sortByTitle(items)
    }

    private var albumsInLibrary: [MuzzaLiveItem] {
        var items: [MuzzaLiveItem] = []
        var seen = Set<String>()
        let byAlbum = Dictionary(grouping: playback.librarySongs.filter { $0.album != nil }) { $0.album?.id ?? "" }
        let savedAlbums = Dictionary(playback.albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for song in playback.librarySongs {
            guard let album = song.album, !album.id.isEmpty, seen.insert(album.id).inserted else { continue }
            let matching = byAlbum[album.id] ?? []
            let saved = fetchedLibraryAlbums[album.id] ?? savedAlbums[album.id]
            let detailedAlbum = matching.compactMap(\.album).first {
                !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !["Album", "Open album"].contains($0.title)
            }
            let artists = saved?.artists?.isEmpty == false ? saved?.artists ?? []
                : (detailedAlbum?.artists?.isEmpty == false ? detailedAlbum?.artists ?? [] : song.artists ?? [])
            items.append(MuzzaLiveItem(
                id: album.id,
                title: saved?.title ?? detailedAlbum?.title
                    ?? (album.title.isEmpty ? NSLocalizedString("Album", comment: "") : album.title),
                subtitle: artists.map(\.name).joined(separator: ", "),
                thumbnail: saved?.thumbnail.isEmpty == false ? saved?.thumbnail ?? ""
                    : (matching.compactMap { $0.album?.thumbnail }.first { !$0.isEmpty }
                       ?? matching.first(where: { !$0.thumbnail.isEmpty })?.thumbnail ?? ""),
                kind: "album",
                params: nil,
                explicit: nil,
                duration: nil,
                entryId: nil,
                downloadPath: nil,
                remoteLiked: nil,
                artists: artists,
                album: detailedAlbum ?? album
            ))
        }
        return items
    }

    private var activeFilterSnapshot: MuzzaLibraryFilterSnapshot? {
        filterSnapshotScope == (playback.accountScope ?? "") ? filterSnapshot : nil
    }

    @MainActor
    private func loadMissingLibraryAlbums() async {
        guard category == .albums, albumFilter == .library else { return }
        albumMetadataError = nil
        let incomplete = albumsInLibrary.filter {
            $0.title.isEmpty || ["Album", "Open album", "Открыть альбом"].contains($0.title)
                || $0.thumbnail.isEmpty || $0.subtitle.isEmpty
        }
        for album in incomplete {
            guard !Task.isCancelled else { return }
            do {
                let response = try await MuzzaAPI.collection(
                    MuzzaCollectionRoute(item: album), hideExplicit: hideExplicit, forceRemote: true
                )
                guard !Task.isCancelled else { return }
                guard let resolved = response.collection else {
                    throw MuzzaAPIError.requestFailed("Album details are unavailable.")
                }
                fetchedLibraryAlbums[album.id] = resolved
            } catch {
                guard !Task.isCancelled else { return }
                albumMetadataError = error.localizedDescription
            }
        }
    }

    private var sortedArtists: [MuzzaLiveItem] {
        let items: [MuzzaLiveItem]
        switch artistFilter {
        case .liked:
            items = playback.artists.filter {
                $0.id.hasPrefix("UC") && $0.artists?.first?.isProfile != true
            }
        case .profiles:
            items = playback.artists.filter {
                $0.id.hasPrefix("UC") && $0.artists?.first?.isProfile == true
            }
        case .library:
            items = activeFilterSnapshot?.artists.map(\.item) ?? []
        }
        return sortMode == .recent ? items : sortByTitle(items)
    }

    private var filteredAlbums: [MuzzaLiveItem] {
        sortedAlbums.filter {
            MuzzaMediaRules.searchMatches(query: librarySearchText, title: $0.title, subtitle: $0.subtitle)
        }
    }

    private var filteredArtists: [MuzzaLiveItem] {
        let counts = Dictionary(uniqueKeysWithValues: (activeFilterSnapshot?.artists ?? []).map {
            ($0.item.id, $0.songCount)
        })
        let artists = sortedArtists.filter {
            MuzzaMediaRules.searchMatches(query: librarySearchText, title: $0.title, subtitle: $0.subtitle)
        }
        let missingIDs = Set(artists.lazy.map(\.id).filter { counts[$0] == nil })
        var likedCounts: [String: Int] = [:]
        if !missingIDs.isEmpty {
            for song in liked {
                for id in Set(song.artists?.compactMap(\.id) ?? []) where missingIDs.contains(id) {
                    likedCounts[id, default: 0] += 1
                }
            }
        }
        return artists.map { artist in
            let count = counts[artist.id] ?? likedCounts[artist.id] ?? 0
            return artist.withSubtitle(
                muzzaLocalizedCount(count, singular: "song", few: "songs few", plural: "songs")
            )
        }
    }

    private var filteredRecent: [MuzzaLiveItem] {
        sortedRecent.filter {
            MuzzaMediaRules.searchMatches(
                query: historySearchText,
                title: $0.title,
                subtitle: $0.subtitle,
                credits: $0.artists?.map(\.name) ?? []
            )
        }
    }

    private var sortedPlaylists: [MuzzaLiveItem] {
        let identities = playlistFilter == .liked
            ? activeFilterSnapshot?.likedPlaylists ?? []
            : activeFilterSnapshot?.localPlaylists ?? []
        let filtered = playback.playlists.filter { identities.contains($0.libraryPlaylistIdentity) }
        let items = sortMode == .recent ? filtered : sortByTitle(filtered)
        return items.filter {
            MuzzaMediaRules.searchMatches(
                query: playlistSearchText,
                title: $0.title,
                subtitle: $0.subtitle
            )
        }
    }

    private func sortByTitle(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        items.sorted {
            let result = $0.title.localizedCaseInsensitiveCompare($1.title)
            return sortMode == .title ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private var filterSnapshotKey: String {
        "\(category.rawValue)|\(playback.libraryLoaded)|\(playback.libraryChangeToken)|" +
            "\(playback.isLibraryLoading)|\(playback.isLibraryBusy)|" +
            "\(playback.accountScope ?? "")|\(hideExplicit)"
    }

    var body: some View {
        ScrollView {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: MuzzaScrollOffsetKey.self,
                    value: geometry.frame(in: .named("muzzaCategoryScroll")).minY
                )
            }
            .frame(height: 0)
                LazyVStack(alignment: .leading, spacing: 14) {
                    if [.songs, .albums, .artists, .downloads, .history, .playlists].contains(category) {
                        HStack {
                            Spacer()
                            if category == .history && !recent.isEmpty {
                                Button(role: .destructive) {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Clear listening history?",
                                        message: Text("This action cannot be undone."),
                                        confirmTitle: "Clear History"
                                    ) {
                                        Task {
                                            if await playback.clearHistory() {
                                                completeHistory = []
                                                historyLoaded = true
                                                historyError = nil
                                                groupedHistory = []
                                            }
                                        }
                                    }
                                } label: {
                                    Label("Clear", systemImage: "trash")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            if category == .downloads && !playback.downloads.isEmpty {
                                Button(role: .destructive) {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Clear all downloads?",
                                        message: Text("This action cannot be undone."),
                                        confirmTitle: "Clear Downloads"
                                    ) {
                                        Task { _ = await playback.clearDownloads() }
                                    }
                                } label: {
                                    Label("Clear", systemImage: "trash")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            Menu {
                                ForEach(MuzzaLibrarySort.allCases, id: \.self) { mode in
                                    Button {
                                        sortMode = mode
                                    } label: {
                                        Label(
                                            mode.rawValue,
                                            systemImage: sortMode == mode ? "checkmark" : "arrow.up.arrow.down"
                                        )
                                    }
                                }
                            } label: {
                                Label("Sort", systemImage: "arrow.up.arrow.down")
                                    .font(.caption.weight(.semibold))
                            }
                            if [.songs, .downloads, .history].contains(category) {
                                Button(LocalizedStringKey(isSelecting ? "Done" : "Select")) {
                                    isSelecting.toggle()
                                    if !isSelecting { selectedIDs.removeAll() }
                                }
                                .font(.caption.weight(.semibold))
                                if isSelecting {
                                    Button("Select all") {
                                        let items = category == .songs ? sortedSongs
                                            : category == .downloads ? sortedDownloads : filteredRecent
                                        selectedIDs.formUnion(items.map(\.id))
                                    }
                                    .font(.caption.weight(.semibold))
                                }
                            }
                        }
                    }
                    if isSelecting {
                        HStack(spacing: 10) {
                            let matchingItems = (category == .songs ? sortedSongs
                                : category == .downloads ? sortedDownloads : filteredRecent)
                                .filter { selectedIDs.contains($0.id) }
                            let selectedItems = matchingItems.reduce(into: [MuzzaLiveItem]()) { result, item in
                                if !result.contains(where: { $0.id == item.id }) { result.append(item) }
                            }
                            MuzzaBatchSongActions(items: selectedItems, playback: playback) {
                                selectedIDs.removeAll()
                            }
                            if category == .downloads {
                                Button(role: .destructive) {
                                    let items = selectedItems
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Remove selected downloads?",
                                        message: Text("This action cannot be undone."),
                                        confirmTitle: "Remove"
                                    ) {
                                        batchRemoveDownloads(items)
                                    }
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                                .buttonStyle(.bordered)
                                .disabled(selectedItems.isEmpty || playback.isLibraryBusy)
                            }
                            if category == .songs && songFilter == .liked {
                                Button(role: .destructive) {
                                    let items = selectedItems
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Unlike selected songs?",
                                        message: Text("This action cannot be undone."),
                                        confirmTitle: "Unlike"
                                    ) {
                                        batchUnlike(items)
                                    }
                                } label: {
                                    Label("Unlike", systemImage: "heart.slash")
                                }
                                .buttonStyle(.bordered)
                                .disabled(selectedItems.isEmpty || playback.isLibraryBusy)
                            }
                            if category == .songs && songFilter == .library {
                                Button(role: .destructive) {
                                    let items = selectedItems
                                    let scope = playback.accountScope
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Remove selected tracks?",
                                        message: Text("This action cannot be undone."),
                                        confirmTitle: "Remove"
                                    ) {
                                        batchRemoveFromLibrary(items, scope: scope)
                                    }
                                } label: {
                                    Label("Remove from library", systemImage: "bookmark.slash")
                                }
                                .buttonStyle(.bordered)
                                .disabled(selectedItems.isEmpty || playback.isLibraryBusy || isRemovingSelectedLibrarySongs)
                            }
                        }
                    }
                    if playback.isLibraryLoading && !playback.libraryLoaded {
                        MuzzaSongRowsSkeleton(count: 6)
                    } else if let error = playback.libraryError, !playback.libraryLoaded {
                        MuzzaErrorView(message: error) { Task { await playback.refreshLibrary(forceRemoteSync: true) } }
                    } else {
                        if let error = playback.libraryError {
                            MuzzaErrorView(message: error) { Task { await playback.refreshLibrary(forceRemoteSync: true) } }
                        }
                        categoryContent
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12)
                .padding(.bottom, bottomOverlayInset + 16)
            }
            .coordinateSpace(name: "muzzaCategoryScroll")
            .onPreferenceChange(MuzzaScrollOffsetKey.self) { y in
                if y >= 0 || y > fabLastY { fabVisible = true } else if y < fabLastY - 2 { fabVisible = false }
                fabLastY = y
            }
            .overlay(alignment: .bottomTrailing) {
                if category == .playlists && fabVisible {
                    Button {
                        playlistToRename = nil
                        playlistName = ""
                        syncPlaylist = false
                        showPlaylistDialog = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(MuzzaAccent.stored.contrastColor)
                            .frame(width: 56, height: 56)
                            .background(MuzzaAccent.stored.effectiveColor)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(radius: 4, y: 2)
                    }
                    .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                    .padding(.trailing, 16).padding(.bottom, bottomOverlayInset + 16)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("New playlist")
                }
            }
            .animation(.easeInOut(duration: 0.2), value: fabVisible)
            .modifier(MuzzaPageBackground())
            .navigationTitle(LocalizedStringKey(category.rawValue))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .refreshable {
                if category == .history {
                    await loadHistory()
                } else {
                    await playback.refreshLibrary(forceRemoteSync: true)
                }
            }
            .task(id: category) {
                guard category == .history, !historyLoaded else { return }
                await loadHistory()
            }
            .task(id: filterSnapshotKey) {
                await loadFilterSnapshot()
            }
            .task(id: "\(category.rawValue):\(albumFilter.rawValue):\(playback.libraryChangeToken):\(albumMetadataRetry):\(playback.accountScope ?? "")") {
                await loadMissingLibraryAlbums()
            }
            .onChange(of: playback.accountScope) { _ in
                fetchedLibraryAlbums = [:]
                albumMetadataError = nil
                isSelecting = false
                selectedIDs.removeAll()
                confirmation = nil
            }
            .onAppear {
                if category == .history, historyLoaded {
                    groupedHistory = historyGroups(filteredRecent)
                }
            }
            .onChange(of: historySearchText) { _ in
                selectedIDs.removeAll()
                refreshHistoryGroups()
            }
            .onChange(of: hideExplicit) { _ in
                selectedIDs.removeAll()
                confirmation = nil
                refreshHistoryGroups()
            }
            .onChange(of: songFilter) { _ in
                selectedIDs.removeAll()
                confirmation = nil
            }
            .onChange(of: sortedSongs) { updated in
                if category == .songs { selectedIDs.formIntersection(updated.map(\.id)) }
            }
            .onChange(of: sortedDownloads) { updated in
                if category == .downloads { selectedIDs.formIntersection(updated.map(\.id)) }
            }
            .onChange(of: sortedRecent) { _ in
                if category == .history { selectedIDs.formIntersection(filteredRecent.map(\.id)) }
            }
            .onChange(of: sortMode) { _ in refreshHistoryGroups() }
            .onChange(of: playback.listeningHistoryClearVersion) { _ in
                if category == .history, historyLoaded || isLoadingHistory { Task { await loadHistory() } }
            }
            .fullScreenCover(item: $navigationDestination) { destination in
                MuzzaCollectionScreenCover(route: destination, playback: playback)
            }
            .alert(
                "Could not open playlist creator",
                isPresented: Binding(
                    get: { playlistCreatorError != nil },
                    set: { if !$0 { playlistCreatorError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { playlistCreatorError = nil }
            } message: {
                Text(playlistCreatorError ?? "Playlist creator information is unavailable.")
            }
        .fullScreenCover(isPresented: $showPlaylistDialog, onDismiss: {
            playlistName = ""
            playlistToRename = nil
            syncPlaylist = false
        }) {
            MuzzaPlaylistFormView(
                playlist: playlistToRename,
                playback: playback,
                account: account,
                playlistName: $playlistName,
                syncPlaylist: $syncPlaylist
            )
        }
        .muzzaConfirmation(request: $confirmation)
    }

    private func loadHistory() async {
        guard !isLoadingHistory else {
            historyRefreshPending = true
            return
        }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        repeat {
            historyRefreshPending = false
            do {
                completeHistory = try await MuzzaAPI.history()
                historyLoaded = true
                historyError = nil
                refreshHistoryGroups()
            } catch {
                guard !Task.isCancelled else { return }
                historyError = error.localizedDescription
            }
        } while historyRefreshPending && !Task.isCancelled
    }

    private func loadFilterSnapshot() async {
        guard [.artists, .playlists].contains(category) else { return }
        let scope = playback.accountScope ?? ""
        if filterSnapshotScope != scope {
            filterSnapshot = nil
            filterSnapshotScope = scope
            filterSnapshotError = nil
        }
        guard playback.libraryLoaded, !playback.isLibraryLoading, !playback.isLibraryBusy else { return }
        let requestID = UUID()
        filterSnapshotRequestID = requestID
        filterSnapshotError = nil
        do {
            let snapshot = try await MuzzaAPI.libraryFilterSnapshot(hideExplicit: hideExplicit)
            guard !Task.isCancelled, filterSnapshotRequestID == requestID,
                  (playback.accountScope ?? "") == scope,
                  !playback.isLibraryLoading, !playback.isLibraryBusy else { return }
            filterSnapshot = snapshot
        } catch {
            guard !Task.isCancelled, filterSnapshotRequestID == requestID else { return }
            filterSnapshotError = error.localizedDescription
        }
    }

    @ViewBuilder
    private var filterSnapshotStatus: some View {
        if filterSnapshotScope == (playback.accountScope ?? ""), let filterSnapshotError {
            MuzzaErrorView(message: filterSnapshotError) {
                Task { await loadFilterSnapshot() }
            }
        } else if activeFilterSnapshot == nil {
            MuzzaSongRowsSkeleton(count: 4)
        }
    }

    private func filterChips<Filter: Hashable & RawRepresentable>(
        _ filters: [Filter], selection: Binding<Filter>
    ) -> some View where Filter.RawValue == String {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { filter in
                    let isSelected = selection.wrappedValue == filter
                    Button {
                        selection.wrappedValue = filter
                    } label: {
                        Text(LocalizedStringKey(filter.rawValue))
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .foregroundStyle(isSelected ? MuzzaAccent.stored.contrastColor : Color.primary)
                            .background(isSelected ? MuzzaAccent.stored.effectiveColor : Color(.secondarySystemFill))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private var categoryContent: some View {
        switch category {
        case .playlists:
            filterChips(MuzzaPlaylistFilter.allCases, selection: $playlistFilter)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search playlists", text: $playlistSearchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !playlistSearchText.isEmpty {
                    Button { playlistSearchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Clear playlist search")
                }
            }
            .padding(12)
            .background(Color(.secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            filterSnapshotStatus
            if activeFilterSnapshot == nil {
                EmptyView()
            } else if sortedPlaylists.isEmpty {
                MuzzaEmptyView(
                    symbol: "music.note.list",
                    message: playlistSearchText.isEmpty ? "No playlists yet." : "No playlists match your search."
                )
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 12) {
                    ForEach(sortedPlaylists, id: \.libraryPlaylistIdentity) { playlist in
                        NavigationLink(value: MuzzaCollectionRoute(item: playlist)) {
                            VStack(alignment: .leading, spacing: 8) {
                                MuzzaMediaCard(
                                    item: playlist,
                                    size: 160,
                                    aspectRatio: 1,
                                    fillsWidth: true,
                                    isNowPlaying: playback.isPlaying
                                        && muzzaIsCollectionActive(playlist, playback: playback),
                                    onPlay: { muzzaToggleCollectionPlayback(playlist, playback: playback) }
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            MuzzaCollectionPlaybackActions(item: playlist, playback: playback)
                            let navigationTargets = muzzaNavigationTargets(for: playlist)
                            if !navigationTargets.isEmpty {
                                Section("Navigate") {
                                    ForEach(navigationTargets) { target in
                                        Button {
                                            navigationDestination = MuzzaCollectionRoute(item: target.item)
                                        } label: {
                                            Label(target.title, systemImage: target.systemImage)
                                        }
                                    }
                                }
                            } else if playlist.kind == "playlist" {
                                Button {
                                    Task { await openPlaylistCreator(for: playlist) }
                                } label: {
                                    Label("Go to playlist creator", systemImage: "person")
                                }
                            }
                            if playlist.kind == "localPlaylist" {
                                Button {
                                    playlistToRename = playlist
                                    playlistName = playlist.title
                                    showPlaylistDialog = true
                                } label: {
                                    Label("Rename playlist", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Delete playlist?",
                                        message: Text(playlist.title),
                                        confirmTitle: "Delete"
                                    ) {
                                        Task { _ = await playback.deletePlaylist(playlist) }
                                    }
                                } label: {
                                    Label("Delete playlist", systemImage: "trash")
                                }
                            } else {
                                Button {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Remove playlist from library?",
                                        message: Text(playlist.title),
                                        confirmTitle: "Remove"
                                    ) {
                                        playback.toggleSaved(playlist)
                                    }
                                } label: {
                                    Label("Remove from library", systemImage: "bookmark.slash")
                                }
                            }
                        }
                    }
                }
            }
        case .songs:
            let items = sortedSongs
            filterChips(MuzzaSongFilter.allCases, selection: $songFilter)
            if items.isEmpty {
                MuzzaEmptyView(
                    symbol: songFilter == .liked ? "heart" : "music.note",
                    message: songFilter == .liked ? "No liked songs yet." : "No songs in your library yet."
                )
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    selectableSongRow(item: item, queue: items, index: index)
                }
            }
        case .albums:
            filterChips(MuzzaAlbumFilter.allCases, selection: $albumFilter)
            if albumFilter == .library, let albumMetadataError {
                MuzzaErrorView(message: albumMetadataError) { albumMetadataRetry += 1 }
            }
            searchableSavedItems(
                filteredAlbums,
                symbol: "square.stack",
                placeholder: "Search albums",
                emptyMessage: albumFilter == .liked ? "No saved albums yet." : "No albums yet.",
                noResultsMessage: "No albums match your search."
            )
        case .artists:
            filterChips(MuzzaArtistFilter.allCases, selection: $artistFilter)
            filterSnapshotStatus
            if activeFilterSnapshot != nil {
                searchableSavedItems(
                    filteredArtists,
                    symbol: "person",
                    placeholder: "Search artists",
                    emptyMessage: artistFilter == .library ? "No results found." : "No saved artists yet.",
                    noResultsMessage: "No artists match your search."
                )
            }
        case .downloads:
            let items = sortedDownloads
            if items.isEmpty {
                MuzzaEmptyView(symbol: "arrow.down.circle", message: "No downloaded songs yet.")
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    selectableSongRow(item: item, queue: items, index: index)
                }
            }
        case .history:
            let items = filteredRecent
            if let historyError, !historyLoaded {
                MuzzaErrorView(message: historyError) {
                    Task { await loadHistory() }
                }
            } else if isLoadingHistory && !historyLoaded {
                MuzzaSongRowsSkeleton(count: 6)
            } else if sortedRecent.isEmpty {
                MuzzaEmptyView(symbol: "clock", message: "No listening history yet.")
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    searchField(placeholder: "Search in history", text: $historySearchText)
                    if items.isEmpty {
                        MuzzaEmptyView(symbol: "magnifyingglass", message: "No matching songs.")
                    } else {
                        ForEach(groupedHistory) { group in
                            Text(LocalizedStringKey(group.title)).font(.title2.bold()).foregroundStyle(Color.accentColor)
                                .padding(.top, 8)
                            ForEach(group.entries) { entry in
                                selectableSongRow(item: entry.item, queue: items, index: entry.index)
                            }
                        }
                    }
                }
            }
        case .stats:
            MuzzaListeningStatsView(playback: playback)
        }
    }

    private func searchField(placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(LocalizedStringKey(placeholder), text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(12)
        .background(Color(.secondarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func searchableSavedItems(
        _ items: [MuzzaLiveItem],
        symbol: String,
        placeholder: String,
        emptyMessage: String,
        noResultsMessage: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(LocalizedStringKey(placeholder), text: $librarySearchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !librarySearchText.isEmpty {
                    Button { librarySearchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(12)
            .background(Color(.secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if items.isEmpty {
                MuzzaEmptyView(
                    symbol: symbol,
                    message: librarySearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? emptyMessage : noResultsMessage
                )
            } else {
                MuzzaSavedGrid(items: items, playback: playback, symbol: symbol, emptyMessage: emptyMessage)
            }
        }
    }

    private func historyGroups(_ items: [MuzzaLiveItem]) -> [MuzzaHistoryGroup] {
        let calendar = Calendar.current
        let now = Date()
        func title(_ item: MuzzaLiveItem) -> String {
            guard let raw = item.playedAt,
                  let date = Self.historyDateParser.date(from: String(raw.prefix(19))) else {
                return NSLocalizedString("Earlier", comment: "")
            }
            let days = calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
            ).day ?? 0
            switch days {
            case ..<1: return NSLocalizedString("Today", comment: "")
            case 1: return NSLocalizedString("Yesterday", comment: "")
            case 2...6: return NSLocalizedString("This week", comment: "")
            case 7...30: return NSLocalizedString("This month", comment: "")
            default: return NSLocalizedString("Earlier", comment: "")
            }
        }
        var result: [MuzzaHistoryGroup] = []
        var groupIndices: [String: Int] = [:]
        for (index, item) in items.enumerated() {
            let name = title(item)
            let entry = MuzzaHistoryEntry(index: index, item: item)
            if let groupIndex = groupIndices[name] {
                result[groupIndex].entries.append(entry)
            } else {
                groupIndices[name] = result.count
                result.append(MuzzaHistoryGroup(title: name, entries: [entry]))
            }
        }
        return result
    }

    private func refreshHistoryGroups() {
        guard category == .history, historyLoaded else { return }
        groupedHistory = historyGroups(filteredRecent)
    }

    @MainActor
    private func openPlaylistCreator(for playlist: MuzzaLiveItem) async {
        do {
            let response = try await MuzzaAPI.collection(
                MuzzaCollectionRoute(item: playlist),
                hideExplicit: false
            )
            guard let creator = response.collection?.artists?.first(where: {
                guard let id = $0.id else { return false }
                return !id.isEmpty
            }), let id = creator.id else {
                playlistCreatorError = "Playlist creator information is unavailable."
                return
            }
            navigationDestination = MuzzaCollectionRoute(id: id, kind: "artist", title: creator.name)
        } catch {
            playlistCreatorError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func selectableSongRow(item: MuzzaLiveItem, queue: [MuzzaLiveItem], index: Int) -> some View {
        MuzzaSelectableSongRow(
            title: item.title, selecting: isSelecting, selected: selectedIDs.contains(item.id),
            toggle: {
                if !selectedIDs.insert(item.id).inserted { selectedIDs.remove(item.id) }
            }
        ) {
            MuzzaSongRow(
                item: item, playback: playback, queue: queue, queueIndex: index,
                queueTitle: category.rawValue
            )
        }
    }

    private func batchRemoveDownloads(_ items: [MuzzaLiveItem]) {
        Task {
            for item in items {
                if await playback.removeDownload(item) { selectedIDs.remove(item.id) }
            }
        }
    }

    private func batchUnlike(_ items: [MuzzaLiveItem]) {
        Task {
            await playback.removeLikes(items)
        }
    }

    private func batchRemoveFromLibrary(_ items: [MuzzaLiveItem], scope: String?) {
        guard !isRemovingSelectedLibrarySongs, playback.accountScope == scope else { return }
        isRemovingSelectedLibrarySongs = true
        Task {
            defer { isRemovingSelectedLibrarySongs = false }
            for item in items {
                guard playback.accountScope == scope else {
                    playback.message = NSLocalizedString("The account changed while updating the library.", comment: "")
                    return
                }
                guard playback.isInLibrary(item) else { continue }
                guard await playback.removeSongFromLibrary(item) else { return }
            }
        }
    }

}

private struct MuzzaPlaylistFormView: View {
    let playlist: MuzzaLiveItem?
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @Binding var playlistName: String
    @Binding var syncPlaylist: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false

    init(
        playlist: MuzzaLiveItem?,
        playback: MuzzaPlayback,
        account: MuzzaAccount,
        playlistName: Binding<String>,
        syncPlaylist: Binding<Bool>
    ) {
        self.playlist = playlist
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
        _playlistName = playlistName
        _syncPlaylist = syncPlaylist
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Playlist name", text: $playlistName)
                    .textInputAutocapitalization(.words)
                if playlist == nil {
                    if account.profile != nil {
                        Toggle("Sync with YouTube Music", isOn: $syncPlaylist)
                    }
                    Text(LocalizedStringKey(syncPlaylist && account.profile != nil
                         ? "This playlist will be created in your YouTube Music account."
                         : "The playlist is stored on this device."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(playlist == nil ? "New playlist" : "Rename playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(playlist == nil ? "Create" : "Save") {
                        let name = playlistName
                        let shouldSync = syncPlaylist && account.profile != nil && playlist == nil
                        isSaving = true
                        Task {
                            let succeeded: Bool
                            if let playlist {
                                succeeded = await playback.renamePlaylist(playlist, name: name)
                            } else {
                                succeeded = await playback.createPlaylist(name, syncToYouTube: shouldSync)
                            }
                            if succeeded {
                                dismiss()
                            } else {
                                isSaving = false
                            }
                        }
                    }
                    .disabled(isSaving || playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }
}

struct MuzzaLibraryView: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @Binding var showSearch: Bool
    @Binding var showSettings: Bool
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @AppStorage("muzza.libraryArtistFilter") private var artistFilter: MuzzaArtistFilter = .liked
    @State private var likedInfo: MuzzaLiveItem?
    @State private var artistFilterSnapshot: MuzzaLibraryFilterSnapshot?
    @State private var artistFilterSnapshotScope = ""
    @State private var artistFilterSnapshotRequestID = UUID()

    init(
        playback: MuzzaPlayback,
        account: MuzzaAccount,
        showSearch: Binding<Bool>,
        showSettings: Binding<Bool>
    ) {
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
        _showSearch = showSearch
        _showSettings = showSettings
    }

    private var liked: [MuzzaLiveItem] {
        playback.liked.filter { !hideExplicit || !($0.explicit ?? false) }
    }

    private var artistsForHome: [MuzzaLiveItem] {
        switch artistFilter {
        case .liked:
            return playback.artists.filter {
                $0.id.hasPrefix("UC") && $0.artists?.first?.isProfile != true
            }
        case .profiles:
            return playback.artists.filter {
                $0.id.hasPrefix("UC") && $0.artists?.first?.isProfile == true
            }
        case .library:
            guard artistFilterSnapshotScope == (playback.accountScope ?? "") else { return [] }
            return artistFilterSnapshot?.artists.map(\.item) ?? []
        }
    }

    private var artistFilterSnapshotKey: String {
        "\(artistFilter.rawValue)|\(playback.libraryLoaded)|\(playback.libraryChangeToken)|" +
            "\(playback.isLibraryLoading)|\(playback.isLibraryBusy)|" +
            "\(playback.accountScope ?? "")|\(hideExplicit)"
    }

    private var likedRoute: MuzzaCollectionRoute {
        MuzzaCollectionRoute(id: "liked-songs", kind: "likedPlaylist")
    }

    private var likedTitle: String {
        likedInfo.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? "Liked Songs"
    }

    private func countText(_ count: Int, _ singular: String, _ few: String, _ plural: String) -> String {
        muzzaLocalizedCount(count, singular: singular, few: few, plural: plural)
    }

    private func explicitFiltered(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        items.filter { !hideExplicit || !($0.explicit ?? false) }
    }

    @ViewBuilder
    private func autoTileMenu(title: String, items: [MuzzaLiveItem]) -> some View {
        Button {
            if let first = items.first {
                playback.play(first, in: items, startingAt: 0, queueTitle: title)
            }
        } label: { Label("Play", systemImage: "play.fill") }
        .disabled(items.isEmpty)
        Button {
            playback.playShuffled(items, queueTitle: title)
        } label: { Label("Shuffle", systemImage: "shuffle") }
        .disabled(items.isEmpty)
    }

    private func playTop(shuffled: Bool) async {
        let items = explicitFiltered((try? await MuzzaAPI.topSongs().items) ?? [])
        guard let first = items.first else { return }
        if shuffled {
            playback.playShuffled(items, queueTitle: "My top 50")
        } else {
            playback.play(first, in: items, startingAt: 0, queueTitle: "My top 50")
        }
    }


    var body: some View {
        NavigationStack {
            MuzzaCollapsingScrollView(title: "Library", playback: playback, account: account, search: { showSearch = true }, settings: { showSettings = true }, onRefresh: { await playback.refreshLibrary(forceRemoteSync: true) }) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if playback.isLibraryLoading && !playback.libraryLoaded {
                        MuzzaLibrarySkeleton().padding(.horizontal, 16)
                    } else if let error = playback.libraryError, !playback.libraryLoaded {
                        MuzzaErrorView(message: error) { Task { await playback.refreshLibrary(forceRemoteSync: true) } }
                    } else {
                        if let error = playback.libraryError {
                            MuzzaErrorView(message: error) { Task { await playback.refreshLibrary(forceRemoteSync: true) } }
                        }
                        likedCard
                        if liked.count > 3 { recentlyAdded }
                        sectionTitle("Also in your library")
                        libraryGrid
                        if !artistsForHome.isEmpty { yourArtists }
                    }
                }
                .padding(.top, 8)
            }
            .modifier(MuzzaPageBackground())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MuzzaCollectionRoute.self) { MuzzaCollectionView(route: $0, playback: playback) }
            .navigationDestination(for: MuzzaLibraryCategory.self) {
                MuzzaLibraryCategoryView(category: $0, playback: playback, account: account)
            }
            .task {
                if likedInfo == nil {
                    likedInfo = try? await MuzzaAPI.collection(likedRoute, hideExplicit: false).collection
                }
            }
            .task(id: artistFilterSnapshotKey) {
                await loadArtistFilterSnapshot()
            }
        }
    }

    private func loadArtistFilterSnapshot() async {
        let scope = playback.accountScope ?? ""
        if artistFilterSnapshotScope != scope {
            artistFilterSnapshot = nil
            artistFilterSnapshotScope = scope
        }
        guard artistFilter == .library,
              playback.libraryLoaded, !playback.isLibraryLoading, !playback.isLibraryBusy else { return }
        let requestID = UUID()
        artistFilterSnapshotRequestID = requestID
        do {
            let snapshot = try await MuzzaAPI.libraryFilterSnapshot(hideExplicit: hideExplicit)
            guard !Task.isCancelled, artistFilterSnapshotRequestID == requestID,
                  (playback.accountScope ?? "") == scope,
                  !playback.isLibraryLoading, !playback.isLibraryBusy else { return }
            artistFilterSnapshot = snapshot
        } catch {
            guard !Task.isCancelled, artistFilterSnapshotRequestID == requestID else { return }
            artistFilterSnapshot = nil
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(LocalizedStringKey(title))
            .font(.title2.bold())
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .padding(.horizontal, 16).padding(.top, 28).padding(.bottom, 14)
    }

    private var likedCard: some View {
        NavigationLink(value: likedRoute) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    likedAvatar
                    Text(likedTitle).font(.title2.bold()).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.right").font(.title3.weight(.semibold))
                }
                if let author = likedInfo?.artists?.first?.name {
                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(countText(liked.count, "song", "songs few", "songs")).font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .contextMenu {
            Button {
                playback.playCollection(muzzaCollectionItem(
                    id: "liked-songs", title: likedTitle, subtitle: "", thumbnail: "", kind: "likedPlaylist"
                ))
            } label: { Label("Play", systemImage: "play.fill") }
            .disabled(liked.isEmpty)
            if playback.canSyncPlaylists {
                Button {
                    playback.playCollection(
                        muzzaCollectionItem(
                            id: "liked-songs", title: likedTitle, subtitle: "", thumbnail: "",
                            kind: "likedPlaylist"
                        ),
                        radio: true
                    )
                } label: { Label("Start radio", systemImage: "dot.radiowaves.left.and.right") }
                .disabled(liked.isEmpty || playback.isLoadingCollection || playback.isLoadingRadio)
            }
            Button {
                playback.playShuffled(liked, queueTitle: likedTitle)
            } label: { Label("Shuffle", systemImage: "shuffle") }
            .disabled(liked.isEmpty)
        }
    }

    @ViewBuilder
    private var likedAvatar: some View {
        if let info = likedInfo, !info.thumbnail.isEmpty {
            MuzzaArtwork(item: info, size: 36)
                .frame(width: 36, height: 36)
                .clipShape(Circle())
        } else {
            Image(systemName: "heart.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(MuzzaAccent.stored.contrastColor)
                .frame(width: 36, height: 36)
                .background(LinearGradient(
                    colors: [Color.accentColor, Color.accentColor.opacity(0.5)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .clipShape(Circle())
        }
    }

    private var recentlyAdded: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Recently Added")
                    .font(.title2.bold()).foregroundStyle(Color.accentColor).lineLimit(1)
                Spacer()
                Button {
                    playback.play(liked[0], in: liked, startingAt: 0, queueTitle: likedTitle)
                } label: {
                    Text("Play").font(.caption.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .overlay(Capsule().stroke(Color.accentColor.opacity(0.5), lineWidth: 1))
                }
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 16).padding(.top, 28).padding(.bottom, 10)
            MuzzaSongGrid(items: Array(liked.prefix(16)), playback: playback, queueTitle: likedTitle)
                .padding(.horizontal, 16)
        }
    }

    private var libraryGrid: some View {
        VStack(spacing: 8) {
            NavigationLink(value: MuzzaCollectionRoute(id: "library", kind: "autoPlaylist")) {
                tile(icon: "music.note.square.stack.fill", title: "Songs from library",
                     subtitle: countText(liked.count, "song", "songs few", "songs"))
            }
            .buttonStyle(.plain)
            .contextMenu { autoTileMenu(title: "Songs from library", items: liked) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                NavigationLink(value: MuzzaCollectionRoute(id: "downloaded", kind: "autoPlaylist")) {
                    tile(icon: "arrow.down.circle.fill", title: "Downloads",
                         subtitle: countText(playback.downloads.count, "song", "songs few", "songs"))
                }
                .buttonStyle(.plain)
                .contextMenu { autoTileMenu(title: "Downloads", items: explicitFiltered(playback.downloads)) }
                NavigationLink(value: MuzzaCollectionRoute(id: "top", kind: "autoPlaylist")) {
                    tile(icon: "chart.line.uptrend.xyaxis", title: "My top 50", subtitle: "Most played")
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        Task { await playTop(shuffled: false) }
                    } label: { Label("Play", systemImage: "play.fill") }
                    Button {
                        Task { await playTop(shuffled: true) }
                    } label: { Label("Shuffle", systemImage: "shuffle") }
                }
                NavigationLink(value: MuzzaCollectionRoute(id: "local", kind: "autoPlaylist")) {
                    tile(icon: "iphone", title: "Local",
                         subtitle: countText(playback.localSongs.count, "song", "songs few", "songs"))
                }
                .buttonStyle(.plain)
                .contextMenu { autoTileMenu(title: "Local", items: explicitFiltered(playback.localSongs)) }
                NavigationLink(value: MuzzaCollectionRoute(id: "cached", kind: "autoPlaylist")) {
                    tile(icon: "internaldrive.fill", title: "Cached",
                         subtitle: countText(playback.cachedSongs.count, "song", "songs few", "songs"))
                }
                .buttonStyle(.plain)
                .contextMenu { autoTileMenu(title: "Cached", items: explicitFiltered(playback.cachedSongs)) }
                NavigationLink(value: MuzzaLibraryCategory.playlists) {
                    tile(icon: "music.note.list", title: "Playlists",
                         subtitle: countText(playback.playlists.count, "playlist", "playlists few", "playlists"))
                }
                .buttonStyle(.plain)
                NavigationLink(value: MuzzaLibraryCategory.albums) {
                    tile(icon: "opticaldisc.fill", title: "Albums",
                         subtitle: countText(playback.albums.count, "album", "albums few", "albums"))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    private func tile(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title)).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(LocalizedStringKey(subtitle)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .background(Color(.secondarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var yourArtists: some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink(value: MuzzaLibraryCategory.artists) {
                HStack {
                    Text("Your artists")
                        .font(.title2.bold()).foregroundStyle(Color.accentColor).lineLimit(1)
                    Spacer()
                    Image(systemName: "arrow.right").font(.title3.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 16).padding(.top, 28).padding(.bottom, 14)
            }
            .buttonStyle(.plain)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(artistsForHome.prefix(20)) { artist in
                        let count = artistFilter == .library
                            ? (artistFilterSnapshot?.artists.first(where: { $0.item.id == artist.id })?.songCount ?? 0)
                            : liked.filter { song in
                                song.artists?.contains { $0.id == artist.id } == true
                            }.count
                        NavigationLink(value: MuzzaCollectionRoute(item: artist)) {
                            VStack(alignment: .leading, spacing: 8) {
                                MuzzaArtwork(item: artist, size: 120)
                                    .frame(width: 120, height: 120)
                                    .clipShape(Circle())
                                Text(artist.title).font(.subheadline.bold()).lineLimit(1)
                                HStack(spacing: 4) {
                                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                                    Text(countText(count, "song", "songs few", "songs"))
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(width: 120, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            MuzzaCollectionPlaybackActions(item: artist, playback: playback)
                            Button {
                                playback.toggleSaved(artist)
                            } label: {
                                Label(
                                    playback.isSaved(artist) ? "Remove from library" : "Save",
                                    systemImage: playback.isSaved(artist) ? "bookmark.slash" : "bookmark"
                                )
                            }
                            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

struct MuzzaLibraryDetailSheet: View {
    let isStats: Bool
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MuzzaLibraryCategoryView(category: isStats ? .stats : .history, playback: playback, account: account)
                .navigationDestination(for: MuzzaCollectionRoute.self) { MuzzaCollectionView(route: $0, playback: playback) }
                .toolbar(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

private struct MuzzaListeningStatsView: View {
    @ObservedObject var playback: MuzzaPlayback
    @State private var period: MuzzaStatsPeriod = .month
    @State private var navigationDestination: MuzzaCollectionRoute?
    @State private var statistics: MuzzaListeningStatistics?
    @State private var statisticsError: String?
    @State private var isLoading = false

    private enum MuzzaStatsPeriod: String, CaseIterable {
        case week = "7 days"
        case month = "30 days"
        case year = "Year"
        case all = "All"

        var days: Int? {
            switch self {
            case .week: return 7
            case .month: return 30
            case .year: return 365
            case .all: return nil
            }
        }
    }

    private func ranked<Item>(
        _ items: [Item],
        count: KeyPath<Item, Int>,
        title: (Item) -> String,
        id: (Item) -> String
    ) -> [Item] {
        MuzzaMediaRules.topRanked(items, count: { $0[keyPath: count] }, title: title, id: id)
    }

    private var topTracks: [(item: MuzzaLiveItem, count: Int)] {
        ranked(statistics?.tracks ?? [], count: \.count, title: { $0.item.title }, id: { $0.item.id })
            .map { (item: $0.item, count: $0.count) }
    }

    private var topAlbums: [(item: MuzzaLiveItem, count: Int)] {
        ranked(
            statistics?.albums ?? [],
            count: \.count,
            title: { $0.item.album?.title ?? "" },
            id: { $0.item.album?.id ?? "" }
        ).compactMap { entry in
            guard let album = entry.item.album else { return nil }
            return (
                item: muzzaCollectionItem(
                    id: album.id,
                    title: album.title,
                    subtitle: playCountText(entry.count),
                    thumbnail: album.thumbnail ?? entry.item.thumbnail,
                    kind: "album"
                ),
                count: entry.count
            )
        }
    }

    private var topArtists: [(item: MuzzaLiveItem, count: Int)] {
        ranked(
            statistics?.artists ?? [],
            count: \.count,
            title: { $0.artist.name },
            id: { $0.artist.id ?? $0.artist.name }
        ).map { entry in
            let artistID = entry.artist.id ?? entry.artist.name
            let thumbnail = (
                [entry.artist.thumbnail, playback.artists.first(where: { $0.id == artistID })?.thumbnail,
                 entry.fallbackThumbnail]
            ).compactMap { $0 }.first(where: { !$0.isEmpty }) ?? ""
            return (
                item: muzzaCollectionItem(
                    id: artistID,
                    title: entry.artist.name,
                    subtitle: playCountText(entry.count),
                    thumbnail: thumbnail,
                    kind: "artist"
                ),
                count: entry.count
            )
        }
    }

    private var topPlaylists: [(item: MuzzaLiveItem, count: Int)] {
        let counts = statistics?.playlists ?? [:]
        return playback.playlists.compactMap { playlist in
            let count = counts[playlist.id, default: 0]
            return count > 0 ? (item: playlist, count: count) : nil
        }
        .sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.item.title.localizedCaseInsensitiveCompare($1.item.title) == .orderedAscending
        }
        .prefix(5)
        .map { $0 }
    }

    private func playCountText(_ count: Int) -> String {
        String.localizedStringWithFormat(NSLocalizedString("%lld plays", comment: ""), Int64(count))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Period", selection: $period) {
                ForEach(MuzzaStatsPeriod.allCases, id: \.self) { value in
                    Text(LocalizedStringKey(value.rawValue)).tag(value)
                }
            }
            .pickerStyle(.segmented)

            if let statisticsError {
                MuzzaErrorView(message: statisticsError) { Task { await loadStatistics() } }
            } else if isLoading && statistics == nil {
                MuzzaSongRowsSkeleton(count: 4)
            } else {
                rankedTrackSection
                rankedCardSection("Top artists", items: topArtists, allowsPlayback: false)
                rankedCardSection("Top albums", items: topAlbums, allowsPlayback: true)
                rankedCardSection("Top playlists", items: topPlaylists, allowsPlayback: true)
            }
        }
        .task(id: "\(period.rawValue):\(playback.listeningHistoryVersion)") {
            await loadStatistics()
        }
        .fullScreenCover(item: $navigationDestination) { route in
            MuzzaCollectionScreenCover(route: route, playback: playback)
        }
    }

    private func loadStatistics() async {
        let requestedPeriod = period
        let requestedVersion = playback.listeningHistoryVersion
        isLoading = true
        statistics = nil
        statisticsError = nil
        do {
            let result = try await playback.listeningStatistics(withinDays: requestedPeriod.days)
            guard !Task.isCancelled, requestedPeriod == period,
                  requestedVersion == playback.listeningHistoryVersion else { return }
            statistics = MuzzaListeningStatistics(
                tracks: ranked(result.tracks, count: \.count, title: { $0.item.title }, id: { $0.item.id }),
                albums: ranked(
                    result.albums, count: \.count,
                    title: { $0.item.album?.title ?? "" }, id: { $0.item.album?.id ?? "" }
                ),
                artists: ranked(
                    result.artists, count: \.count,
                    title: { $0.artist.name }, id: { $0.artist.id ?? $0.artist.name }
                ),
                playlists: result.playlists
            )
            isLoading = false
        } catch {
            guard !Task.isCancelled, requestedPeriod == period,
                  requestedVersion == playback.listeningHistoryVersion else { return }
            statisticsError = error.localizedDescription
            isLoading = false
        }
    }

    @ViewBuilder
    private var rankedTrackSection: some View {
        if !topTracks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Top tracks").font(.title2.bold()).foregroundStyle(Color.accentColor)
                ForEach(Array(topTracks.enumerated()), id: \.offset) { index, entry in
                    MuzzaSongRow(
                        item: entry.item,
                        playback: playback,
                        queue: topTracks.map(\.item),
                        queueIndex: index,
                        queueTitle: "Top tracks",
                        compact: true,
                        subtitleOverride: "\(playCountText(entry.count)) • \(entry.item.subtitle)"
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func rankedCardSection(
        _ title: String,
        items: [(item: MuzzaLiveItem, count: Int)],
        allowsPlayback: Bool
    ) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(LocalizedStringKey(title)).font(.title2.bold()).foregroundStyle(Color.accentColor)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, entry in
                            let cardItem = entry.item.withSubtitle(playCountText(entry.count))
                            NavigationLink(value: MuzzaCollectionRoute(item: entry.item)) {
                                MuzzaMediaCard(
                                    item: cardItem,
                                    size: 128,
                                    aspectRatio: 1,
                                    isNowPlaying: allowsPlayback && playback.isPlaying
                                        && muzzaIsCollectionActive(entry.item, playback: playback),
                                    onPlay: allowsPlayback
                                        ? { muzzaToggleCollectionPlayback(entry.item, playback: playback) }
                                        : nil
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if allowsPlayback {
                                    MuzzaCollectionPlaybackActions(item: entry.item, playback: playback)
                                }
                                Button {
                                    playback.toggleSaved(entry.item)
                                } label: {
                                    Label(
                                        playback.isSaved(entry.item) ? "Remove from library" : "Save",
                                        systemImage: playback.isSaved(entry.item) ? "bookmark.slash" : "bookmark"
                                    )
                                }
                                .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                                let targets = muzzaNavigationTargets(for: entry.item)
                                if !targets.isEmpty {
                                    Section("Navigate") {
                                        ForEach(targets) { target in
                                            Button {
                                                navigationDestination = MuzzaCollectionRoute(item: target.item)
                                            } label: {
                                                Label(target.title, systemImage: target.systemImage)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

}

private struct MuzzaSavedGrid: View {
    let items: [MuzzaLiveItem]
    let playback: MuzzaPlayback
    let symbol: String
    let emptyMessage: String
    @State private var navigationDestination: MuzzaCollectionRoute?
    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    init(items: [MuzzaLiveItem], playback: MuzzaPlayback, symbol: String, emptyMessage: String) {
        self.items = items
        self.playback = playback
        self.symbol = symbol
        self.emptyMessage = emptyMessage
    }

    var body: some View {
        if items.isEmpty {
            MuzzaEmptyView(symbol: symbol, message: emptyMessage)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(items) { item in
                    NavigationLink(value: MuzzaCollectionRoute(item: item)) {
                        MuzzaMediaCard(
                            item: item, size: 160, aspectRatio: 1, fillsWidth: true,
                            isNowPlaying: playback.isPlaying && muzzaIsCollectionActive(item, playback: playback),
                            onPlay: ["album", "playlist"].contains(item.kind)
                                ? { muzzaToggleCollectionPlayback(item, playback: playback) } : nil
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if ["album", "artist", "playlist"].contains(item.kind) {
                            MuzzaCollectionPlaybackActions(item: item, playback: playback)
                            Button {
                                playback.toggleSaved(item)
                            } label: {
                                Label(
                                    playback.isSaved(item) ? "Remove from library" : "Save",
                                    systemImage: playback.isSaved(item) ? "bookmark.slash" : "bookmark"
                                )
                            }
                            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                        }
                        let navigationTargets = muzzaNavigationTargets(for: item)
                        if !navigationTargets.isEmpty {
                            Section("Navigate") {
                                ForEach(navigationTargets) { target in
                                    Button {
                                        navigationDestination = MuzzaCollectionRoute(item: target.item)
                                    } label: {
                                        Label(target.title, systemImage: target.systemImage)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .fullScreenCover(item: $navigationDestination) { destination in
                MuzzaCollectionScreenCover(route: destination, playback: playback)
            }
        }
    }
}

struct MuzzaCollectionView: View {
    let route: MuzzaCollectionRoute
    @ObservedObject var playback: MuzzaPlayback
    @Environment(\.muzzaBottomOverlayInset) private var bottomOverlayInset
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var songs: [MuzzaLiveItem] = []
    @State private var selectingSongs = false
    @State private var selectedSongIndices = Set<Int>()
    @State private var selectionSnapshot: [MuzzaLiveItem] = []
    @State private var selectionFilterVersion = 0
    @State private var isRemovingSelectedPlaylistSongs = false
    @State private var confirmation: MuzzaConfirmationRequest?
    @State private var remoteSongs: [MuzzaLiveItem] = []
    @State private var sections: [MuzzaLiveSection] = []
    @State private var resolvedCollection: MuzzaLiveItem?
    @State private var headerTitleVisible = true
    @State private var continuation: String?
    @State private var isLoading = true
    @State private var isRefreshingCollection = false
    @State private var loadError: String?
    @State private var pageError: String?
    @State private var requestID = UUID()
    @State private var loadedKey: String?
    @State private var appearRevision = 0
    @State private var loadedContinuations: Set<String> = []
    @State private var relatedContinuation: String?
    @State private var isLoadingRelated = false
    @State private var relatedError: String?
    @State private var showPlaylistEditor = false
    @State private var isLoadingPlaylistEditor = false
    @State private var playlistEditorItems: [MuzzaLiveItem] = []
    @State private var showLocalImporter = false
    @State private var playlistSearchText = ""
    @FocusState private var playlistSearchFocused: Bool
    @State private var artistLikedCount: Int = 0

    private var isBrowsePage: Bool {
        ["browse", "youtubeBrowse", "genre", "moodAndGenres", "newReleases", "artistItems"].contains(route.kind)
    }

    private var supportsPlaylistSearch: Bool {
        ["playlist", "localPlaylist", "likedPlaylist", "autoPlaylist"].contains(route.kind)
    }

    private var visibleSongIndices: [Int] {
        songs.indices.filter { index in
            let song = songs[index]
            return (!hideExplicit || !(song.explicit ?? false)) && MuzzaMediaRules.searchMatches(
                query: playlistSearchText,
                title: song.title,
                subtitle: song.subtitle,
                credits: song.artists?.map(\.name) ?? []
            )
        }
    }

    private var selectedVisibleSongIndices: [Int] {
        visibleSongIndices.filter { selectedSongIndices.contains($0) }
    }

    private var isNewClips: Bool {
        route.kind == "genre" && route.resourceID == "FEmusic_new_releases_videos"
    }

    private var isNewAlbumsPage: Bool {
        route.kind == "genre" && route.resourceID == "FEmusic_new_releases_albums"
    }

    // Chip pages scroll horizontally; "see all" pages use a vertical grid.
    private var usesVerticalGrid: Bool {
        isBrowsePage && (
            isNewAlbumsPage
                || !["genre", "browse", "youtubeBrowse"].contains(route.kind)
                || isMixesPage
                || isListenAgainPage
                || isChartsPage
        )
    }

    private var isMixesPage: Bool {
        route.kind == "browse" && route.resourceID.hasPrefix("FEmusic_mixed_for_you")
    }

    private var isListenAgainPage: Bool {
        route.kind == "browse" && route.resourceID.hasPrefix("FEmusic_listen_again")
    }

    private var isChartsPage: Bool {
        route.kind == "browse" && route.resourceID.hasPrefix("FEmusic_charts")
    }

    private var collectionTitle: String {
        if route.kind == "moodAndGenres" {
            return route.title ?? NSLocalizedString("Moods and genres", comment: "")
        }
        return route.title ?? resolvedCollection?.title ?? sections.first?.title ?? ""
    }

    private var listeningPlaylistID: String? {
        let playlistID = resolvedCollection?.playlistId
        return playback.listeningPlaylistID(
            id: (playlistID?.isEmpty == false ? playlistID : nil) ?? resolvedCollection?.id ?? route.resourceID,
            kind: route.kind
        )
    }

    private var isSearchingPlaylist: Bool {
        supportsPlaylistSearch && !playlistSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isPlaylistSearchActive: Bool {
        supportsPlaylistSearch && (playlistSearchFocused || isSearchingPlaylist)
    }

    init(route: MuzzaCollectionRoute, playback: MuzzaPlayback) {
        self.route = route
        _playback = ObservedObject(wrappedValue: playback)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if !isBrowsePage {
                    if isLoading && resolvedCollection == nil {
                        MuzzaCollectionLoadingSkeleton(kind: route.kind)
                    } else if let collection = resolvedCollection, !isPlaylistSearchActive {
                        collectionHeader(collection)
                    }
                } else if !songs.isEmpty && !isSearchingPlaylist {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) { playbackButtons(resolvedCollection) }
                    }
                }
                if supportsPlaylistSearch && !isLoading {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search in playlist", text: $playlistSearchText)
                            .focused($playlistSearchFocused)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !playlistSearchText.isEmpty {
                            Button {
                                playlistSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("Clear playlist search")
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .disabled(isRemovingSelectedPlaylistSongs)
                }
                if !songs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            Button(LocalizedStringKey(selectingSongs ? "Done" : "Select")) {
                                selectingSongs.toggle()
                                selectedSongIndices.removeAll()
                            }
                            if selectingSongs {
                                Button("Select all") { selectedSongIndices.formUnion(visibleSongIndices) }
                                MuzzaBatchSongActions(
                                    items: selectedVisibleSongIndices.map { songs[$0] },
                                    playback: playback
                                ) { selectedSongIndices.removeAll() }
                                if route.kind == "localPlaylist", let playlist = resolvedCollection,
                                   playlist.isEditable == true {
                                    Button(role: .destructive) {
                                        let items = selectedVisibleSongIndices.map { songs[$0] }
                                        let scope = playback.accountScope
                                        confirmation = MuzzaConfirmationRequest(
                                            title: "Remove selected tracks?",
                                            message: Text("This action cannot be undone."),
                                            confirmTitle: "Remove"
                                        ) {
                                            batchRemoveFromPlaylist(items, playlist: playlist, scope: scope)
                                        }
                                    } label: {
                                        Label("Remove from playlist", systemImage: "minus.circle")
                                    }
                                    .disabled(selectedVisibleSongIndices.isEmpty || playback.isLibraryBusy)
                                }
                                if route.kind == "autoPlaylist" && route.resourceID == "library" {
                                    Button(role: .destructive) {
                                        let items = selectedVisibleSongIndices.map { songs[$0] }
                                        let scope = playback.accountScope
                                        confirmation = MuzzaConfirmationRequest(
                                            title: "Remove selected tracks?",
                                            message: Text("This action cannot be undone."),
                                            confirmTitle: "Remove"
                                        ) {
                                            batchRemoveFromLibraryPlaylist(items, scope: scope)
                                        }
                                    } label: {
                                        Label("Remove from library", systemImage: "bookmark.slash")
                                    }
                                    .disabled(selectedVisibleSongIndices.isEmpty || playback.isLibraryBusy)
                                }
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .disabled(isRemovingSelectedPlaylistSongs)
                    }
                }
                let sourcePlaylistID = listeningPlaylistID
                ForEach(visibleSongIndices, id: \.self) { index in
                    let song = songs[index]
                    MuzzaSelectableSongRow(
                        title: song.title, selecting: selectingSongs, selected: selectedSongIndices.contains(index),
                        toggle: {
                            if !selectedSongIndices.insert(index).inserted { selectedSongIndices.remove(index) }
                        }
                    ) {
                        MuzzaSongRow(
                            item: song, playback: playback, queue: songs, queueIndex: index,
                            queueTitle: collectionTitle,
                            playbackPlaylistID: sourcePlaylistID,
                            playlist: route.kind == "localPlaylist" ? resolvedCollection : nil,
                            onPlaylistChange: { songs = visible($0) },
                            trackNumber: route.kind == "album" ? index + 1 : nil
                        )
                    }
                    .disabled(isRemovingSelectedPlaylistSongs)
                }
                if supportsPlaylistSearch && !songs.isEmpty && visibleSongIndices.isEmpty {
                    MuzzaEmptyView(symbol: "magnifyingglass", message: "No matching songs.")
                }
                if !isSearchingPlaylist {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        MuzzaMediaSectionView(
                            section: section,
                            playback: playback,
                            layout: isNewClips ? .list : (usesVerticalGrid ? .grid : .horizontal),
                            mediaAspectRatio: isNewClips ? 16.0 / 9.0 : 1,
                            showsTitle: MuzzaMediaRules.showsCollectionSectionTitles(
                                kind: route.kind, resourceID: route.resourceID
                            ),
                            showsSeeAll: !isBrowsePage,
                            hidesArtistNavigation: route.kind == "artist",
                            usesSongGrid: route.kind == "artist"
                                || ["genre", "browse", "youtubeBrowse"].contains(route.kind),
                            songGridStartsRadio: route.kind == "artist",
                            fallbackArtistName: route.kind == "artist" ? resolvedCollection?.title : nil,
                            showsAlbumReleaseYearForLibrarySection: route.kind == "artist"
                        )
                    }
                }
                if !isSearchingPlaylist && isLoading && isBrowsePage && songs.isEmpty && sections.isEmpty {
                    if route.kind == "moodAndGenres" {
                        MuzzaGenreSkeleton()
                    } else if isNewClips {
                        MuzzaVideoBrowseShimmer()
                    } else if usesVerticalGrid {
                        MuzzaGridSkeleton(rows: 3)
                    } else {
                        MuzzaSectionsSkeleton()
                    }
                } else if !isSearchingPlaylist && isLoading && !isBrowsePage && resolvedCollection != nil
                            && sections.isEmpty && songs.isEmpty {
                    MuzzaSongRowsSkeleton()
                } else if !isSearchingPlaylist && isLoading {
                    MuzzaSongRowsSkeleton(count: 3)
                } else if !isSearchingPlaylist, let loadError {
                    MuzzaErrorView(message: loadError) { Task { await reload() } }
                } else if songs.isEmpty && sections.isEmpty {
                    MuzzaEmptyView(symbol: "music.note.list", message: "There are no items here yet.")
                }
                if !isSearchingPlaylist, let relatedError {
                    HStack {
                        Text(relatedError).font(.footnote).foregroundStyle(.secondary)
                        if relatedContinuation != nil {
                            Button("Retry") { Task { await loadRelated() } }
                        }
                    }
                } else if !isSearchingPlaylist, relatedContinuation != nil && !isLoadingRelated && !isRefreshingCollection {
                    MuzzaSongRowsSkeleton(count: 2)
                        .onAppear { Task { await loadRelated() } }
                }
                if !isSearchingPlaylist, let pageError {
                    MuzzaErrorView(message: pageError) {
                        Task {
                            if continuation == nil {
                                await reload(forceRemote: true)
                            } else {
                                await loadMore()
                            }
                        }
                    }
                } else if !isSearchingPlaylist, continuation != nil && !isLoading && !isRefreshingCollection {
                    MuzzaSongRowsSkeleton(count: 2)
                        .onAppear { Task { await loadMore() } }
                }
            }
            .padding(.horizontal, (isBrowsePage || route.kind == "artist") ? 8 : 16)
            .padding(.bottom, bottomOverlayInset + 16)
            // On the mood & genres chips page, rebuild the stack on re-appear so cells
            // measured during the push transition cannot stay collapsed to one chip.
            .id(route.kind == "moodAndGenres" ? appearRevision : 0)
        }
        .fileImporter(isPresented: $showLocalImporter, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                _ = await MuzzaLocalLibrary.importFiles(urls)
                await loadAutoPlaylist()
            }
        }
        .coordinateSpace(name: "muzzaCollectionScroll")
        .onPreferenceChange(MuzzaCollectionTitleFramePreferenceKey.self) { frame in
            let visible = frame != .null && frame.maxY > 0
            if headerTitleVisible != visible {
                headerTitleVisible = visible
            }
        }
        .modifier(MuzzaPageBackground())
        .navigationTitle(isBrowsePage ? collectionTitle : (!headerTitleVisible ? collectionTitle : ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: "\(route.kind)-\(route.id)-\(route.params ?? "")-\(hideExplicit)-\(playback.accountScope ?? "")") {
            headerTitleVisible = true
            await reload()
        }
        .refreshable {
            if !isRemovingSelectedPlaylistSongs { await reload(forceRemote: true) }
        }
        .onAppear {
            if route.kind == "moodAndGenres" { appearRevision += 1 }
        }
        .onChange(of: playback.libraryChangeToken) { _ in
            if !isRemovingSelectedPlaylistSongs && ["autoPlaylist", "likedPlaylist", "localPlaylist"].contains(route.kind) {
                Task { await reload() }
            }
        }
        .onChange(of: playlistSearchText) { _ in
            selectionFilterVersion &+= 1
            selectedSongIndices.removeAll()
            confirmation = nil
        }
        .onChange(of: hideExplicit) { _ in
            selectionFilterVersion &+= 1
            selectedSongIndices.removeAll()
            confirmation = nil
        }
        .onChange(of: playback.accountScope) { _ in
            selectionFilterVersion &+= 1
            selectedSongIndices.removeAll()
            confirmation = nil
        }
        .onChange(of: songs) { updated in
            guard !isRemovingSelectedPlaylistSongs else { return }
            let preservesPrefix = updated.count >= selectionSnapshot.count
                && selectionSnapshot.indices.allSatisfy { index in
                    selectionSnapshot[index].id == updated[index].id
                        && selectionSnapshot[index].entryId == updated[index].entryId
                }
            if !preservesPrefix { selectedSongIndices.removeAll() }
            selectionSnapshot = updated
        }
        .onChange(of: playback.collectionsChangeToken) { _ in
            if ["album", "artist", "playlist"].contains(route.kind) { Task { await reload() } }
        }
        .onChange(of: playback.cachedSongs.count) { _ in
            if route.kind == "autoPlaylist" && route.resourceID == "cached" { Task { await loadAutoPlaylist() } }
        }
        .onChange(of: playback.localSongs.count) { _ in
            if route.kind == "autoPlaylist" && route.resourceID == "local" { Task { await loadAutoPlaylist() } }
        }
        .fullScreenCover(isPresented: $showPlaylistEditor) {
            if let playlist = resolvedCollection {
                MuzzaPlaylistEditorView(playlist: playlist, playback: playback, items: playlistEditorItems) {
                    songs = visible($0)
                }
            }
        }
        .muzzaConfirmation(request: $confirmation)
    }

    private func batchRemoveFromPlaylist(
        _ items: [MuzzaLiveItem], playlist: MuzzaLiveItem, scope: String?
    ) {
        guard !isRemovingSelectedPlaylistSongs, !items.isEmpty,
              route.kind == "localPlaylist", playlist.isEditable == true,
              playback.accountScope == scope else { return }
        let entryIDs = items.compactMap(\.entryId)
        guard entryIDs.count == items.count, Set(entryIDs).count == items.count else {
            playback.message = NSLocalizedString("The playlist entry is missing its identifier.", comment: "")
            return
        }
        guard Set(entryIDs).isSubset(of: Set(selectedVisibleSongIndices.compactMap { songs[$0].entryId })) else { return }
        let search = playlistSearchText
        let explicit = hideExplicit
        let filterVersion = selectionFilterVersion
        isRemovingSelectedPlaylistSongs = true
        requestID = UUID()
        isLoading = false
        isRefreshingCollection = false
        Task {
            var remaining = Set(entryIDs)
            defer {
                selectionSnapshot = songs
                if playback.accountScope == scope, playlistSearchText == search,
                   hideExplicit == explicit, selectionFilterVersion == filterVersion {
                    selectedSongIndices = Set(visibleSongIndices.filter { index in
                        songs[index].entryId.map { remaining.contains($0) } ?? false
                    })
                } else {
                    selectedSongIndices.removeAll()
                }
                isRemovingSelectedPlaylistSongs = false
            }
            for item in items {
                guard playback.accountScope == scope else {
                    playback.message = NSLocalizedString("The account changed while updating the playlist.", comment: "")
                    return
                }
                guard playlistSearchText == search, hideExplicit == explicit,
                      selectionFilterVersion == filterVersion else { return }
                do {
                    let updated = try await playback.remove(item, from: playlist)
                    guard playback.accountScope == scope else {
                        playback.message = NSLocalizedString("The account changed while updating the playlist.", comment: "")
                        return
                    }
                    if let id = item.entryId { remaining.remove(id) }
                    songs = visible(updated)
                } catch {
                    playback.message = error.localizedDescription
                    return
                }
            }
        }
    }

    private func batchRemoveFromLibraryPlaylist(_ items: [MuzzaLiveItem], scope: String?) {
        guard !isRemovingSelectedPlaylistSongs, !items.isEmpty, playback.accountScope == scope else { return }
        guard Set(items.map(\.id)).isSubset(of: Set(selectedVisibleSongIndices.map { songs[$0].id })) else { return }
        let search = playlistSearchText
        let explicit = hideExplicit
        let filterVersion = selectionFilterVersion
        isRemovingSelectedPlaylistSongs = true
        Task {
            var remaining = Set(items.map(\.id))
            defer {
                selectionSnapshot = songs
                if playback.accountScope == scope, playlistSearchText == search,
                   hideExplicit == explicit, selectionFilterVersion == filterVersion {
                    selectedSongIndices = Set(visibleSongIndices.filter { remaining.contains(songs[$0].id) })
                } else {
                    selectedSongIndices.removeAll()
                }
                isRemovingSelectedPlaylistSongs = false
            }
            for item in items {
                guard playback.accountScope == scope else {
                    playback.message = NSLocalizedString("The account changed while updating the library.", comment: "")
                    return
                }
                guard playlistSearchText == search, hideExplicit == explicit,
                      selectionFilterVersion == filterVersion else { return }
                guard playback.isInLibrary(item) else {
                    remaining.remove(item.id)
                    songs = visible(playback.librarySongs)
                    continue
                }
                guard await playback.removeSongFromLibrary(item) else { return }
                guard playback.accountScope == scope else {
                    playback.message = NSLocalizedString("The account changed while updating the library.", comment: "")
                    return
                }
                remaining.remove(item.id)
                songs = visible(playback.librarySongs)
            }
        }
    }

    @ViewBuilder
    private func playbackButtons(_ collection: MuzzaLiveItem?) -> some View {
        let tracks = route.kind == "artist" ? artistTracks : songs
        if let first = tracks.first {
            Button {
                playback.play(
                    first, in: tracks, startingAt: 0,
                    queueTitle: collectionTitle, playlistID: listeningPlaylistID
                )
            } label: {
                Label("Play", systemImage: "play.fill")
                    .foregroundStyle(MuzzaAccent.stored.contrastColor)
            }
            .buttonStyle(.borderedProminent)
            Button {
                playback.playShuffled(tracks, queueTitle: collectionTitle, playlistID: listeningPlaylistID)
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            .buttonStyle(.bordered)
        }
        if let collection,
           (route.kind == "likedPlaylist" && playback.canSyncPlaylists)
            || (route.kind != "likedPlaylist" && (collection.radioEndpoint != nil || collection.playlistId != nil)) {
            Button {
                playback.playCollection(collection, radio: true)
            } label: {
                Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
            }
            .buttonStyle(.bordered)
            .disabled(playback.isLoadingCollection || playback.isLoadingRadio)
        }
    }

    private var artistTracks: [MuzzaLiveItem] {
        uniqueItems(songs + sections.flatMap(\.items).filter { $0.kind == "song" })
    }

    private var titleFrameReader: some View {
        GeometryReader { geometry in
            Color.clear.preference(
                key: MuzzaCollectionTitleFramePreferenceKey.self,
                value: geometry.frame(in: .named("muzzaCollectionScroll"))
            )
        }
    }

    // Regular artists get a full-width cover header; profiles keep the round avatar.
    private func isArtistBanner(_ collection: MuzzaLiveItem) -> Bool {
        route.kind == "artist" && !isArtistProfile(collection) && !collection.thumbnail.isEmpty
    }

    private func isArtistProfile(_ collection: MuzzaLiveItem) -> Bool {
        route.kind == "artist" && collection.artists?.first?.isProfile == true
    }

    private func artistBanner(_ collection: MuzzaLiveItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // Android ArtistBannerHeader: banner box is width / 1.2, not a full-width square.
            MuzzaArtwork(
                item: muzzaCollectionItem(
                    id: collection.id, title: collection.title, subtitle: "",
                    thumbnail: collection.thumbnail, kind: "artistBanner"
                ),
                size: UIScreen.main.bounds.width,
                aspectRatio: 1.2
            )
            .mask {
                GeometryReader { geometry in
                    let fadeStart = max(0, 1 - 200 / max(geometry.size.height, 1))
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: fadeStart),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            Text(collection.title)
                .font(.system(size: 32, weight: .bold))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .background { titleFrameReader }
            if showsArtistSubtitle(collection) {
                Text(collection.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
            }
        }
        .padding(.horizontal, -8)
    }

    private func profileArtistBanner(_ collection: MuzzaLiveItem) -> some View {
        let bannerURL = URL(string: collection.banner ?? collection.thumbnail)
        // Android ArtistProfileHeader: the banner is a matchParentSize background behind
        // the content column, so the header height wraps the avatar/title instead of
        // stretching to the full screen height.
        return VStack(spacing: 12) {
            MuzzaArtwork(item: collection, size: 144)
                .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 2))
                .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
            Text(collection.title)
                .font(.system(size: 32, weight: .bold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
                .background { titleFrameReader }
            if showsArtistSubtitle(collection) {
                Text(collection.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                if let bannerURL {
                    AsyncImage(url: bannerURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Rectangle().fill(Color(.secondarySystemBackground))
                    }
                } else {
                    Rectangle().fill(Color(.secondarySystemBackground))
                }
            }
        }
        .clipped()
        .padding(.horizontal, -8)
    }

    private func showsArtistSubtitle(_ collection: MuzzaLiveItem) -> Bool {
        let subtitle = collection.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return !subtitle.isEmpty && subtitle.caseInsensitiveCompare("Artist") != .orderedSame
    }

    @ViewBuilder
    private func collectionHeader(_ collection: MuzzaLiveItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if isArtistProfile(collection) {
                profileArtistBanner(collection)
            } else if isArtistBanner(collection) {
                artistBanner(collection)
            } else if route.kind == "artist", let banner = collection.banner, let url = URL(string: banner) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(Color(.secondarySystemFill))
                }
                .frame(height: 150)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            if route.kind == "autoPlaylist" {
                HStack {
                    Spacer()
                    Image(systemName: autoPlaylistIcon)
                        .font(.system(size: 80, weight: .semibold))
                        .foregroundStyle(MuzzaAccent.stored.contrastColor)
                        .frame(width: 220, height: 220)
                        .background(LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.45)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ))
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Spacer()
                }
                .padding(.top, 8)
            } else if route.kind == "localPlaylist" || (route.kind == "playlist" && playback.playlists.contains(where: {
                $0.kind == "playlist" &&
                    MuzzaPlaylistOverlayStore<MuzzaLiveItem>.canonicalID($0.id) ==
                    MuzzaPlaylistOverlayStore<MuzzaLiveItem>.canonicalID(route.resourceID)
            })) {
                HStack {
                    Spacer()
                    MuzzaLocalPlaylistArtwork(item: collection, size: 220)
                    Spacer()
                }
                .padding(.top, 8)
            } else if !collection.thumbnail.isEmpty && !isArtistBanner(collection) && !isArtistProfile(collection) {
                HStack {
                    Spacer()
                    MuzzaArtwork(item: collection, size: 220)
                    Spacer()
                }
                .padding(.top, 8)
            }
            if !isArtistBanner(collection) && !isArtistProfile(collection) {
                Text(collection.title)
                    .font(.largeTitle.bold())
                    .background { titleFrameReader }
                collectionSubtitle(collection)
            }
            if route.kind == "album", continuation == nil, !songs.isEmpty {
                Text(muzzaLocalizedCount(songs.count, singular: "song", few: "songs few", plural: "songs"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if route.kind == "autoPlaylist" && route.resourceID == "local" {
                Button { showLocalImporter = true } label: {
                    Label("Add songs from Files", systemImage: "plus.circle")
                }
                .buttonStyle(.bordered)
            }
            if let description = collection.description, !description.isEmpty {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    playbackButtons(collection)
                    if ["album", "artist", "playlist"].contains(route.kind) {
                        Button { playback.toggleSaved(collection) } label: {
                            Label {
                                Text(LocalizedStringKey(playback.isSaved(collection) ? "Saved on device" : "Save on device"))
                            } icon: {
                                Image(systemName: playback.isSaved(collection) ? "bookmark.fill" : "bookmark")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                    }
                    if route.kind == "localPlaylist" && !songs.isEmpty {
                        Button { openPlaylistEditor() } label: {
                            Label("Edit playlist", systemImage: "pencil")
                        }
                        .buttonStyle(.bordered)
                        .disabled(playback.isLibraryBusy || isLoadingPlaylistEditor)
                    }
                    if !songs.isEmpty {
                        let missingDownloads = songs.filter {
                            $0.kind == "song" && !playback.isDownloaded($0)
                        }
                        if !missingDownloads.isEmpty {
                            Button {
                                for song in missingDownloads { playback.download(song) }
                            } label: {
                                Label("Download offline", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(.bordered)
                            .disabled(!playback.libraryLoaded)
                        }
                    }
                }
            }
        }
    }

    private func visible(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        items.filter { !hideExplicit || !($0.explicit ?? false) }
    }

    private func openPlaylistEditor() {
        guard !isLoadingPlaylistEditor else { return }
        isLoadingPlaylistEditor = true
        Task {
            defer { isLoadingPlaylistEditor = false }
            do {
                let response = try await MuzzaAPI.collection(route, hideExplicit: false)
                playlistEditorItems = response.items
                showPlaylistEditor = true
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func collectionSubtitle(_ collection: MuzzaLiveItem) -> some View {
        let artists = displayArtists(for: collection)
        if route.kind == "artist" {
            Text(muzzaLocalizedCount(artistLikedCount, singular: "song", few: "songs few", plural: "songs"))
                .foregroundStyle(.secondary)
        } else if ["album", "playlist", "likedPlaylist"].contains(route.kind), !artists.isEmpty {
            HStack(spacing: 4) {
                if ["playlist", "likedPlaylist"].contains(route.kind),
                   let avatar = collection.authorAvatarUrl,
                   let url = URL(string: avatar) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Circle().fill(Color(.secondarySystemFill)).muzzaShimmer()
                    }
                    .frame(width: 22, height: 22)
                    .clipShape(Circle())
                }
                ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                    if let id = artist.id, !id.isEmpty {
                        NavigationLink(
                            value: MuzzaCollectionRoute(id: id, kind: "artist")
                        ) {
                            Text(artist.name).foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(artist.name)
                    }
                    if index < artists.count - 1 {
                        Text(",")
                    }
                }
                if !collectionSubtitleDetails(for: collection, artists: artists).isEmpty {
                    Text("• \(collectionSubtitleDetails(for: collection, artists: artists))")
                }
            }
            .foregroundStyle(.secondary)
        } else if !collection.subtitle.isEmpty {
            Text(collection.subtitle).foregroundStyle(.secondary)
        } else {
            EmptyView()
        }
    }

    // Album pages sometimes omit the header artists; fall back to the track credits.
    private func displayArtists(for collection: MuzzaLiveItem) -> [MuzzaArtistMetadata] {
        if route.kind == "album" {
            return MuzzaMediaRules.albumArtists(
                explicit: collection.artists,
                trackArtists: songs.map { $0.artists ?? [] },
                key: { $0.id ?? $0.name }
            )
        }
        return ["playlist", "likedPlaylist"].contains(route.kind) ? collection.artists ?? [] : []
    }

    private func collectionSubtitleDetails(for collection: MuzzaLiveItem, artists: [MuzzaArtistMetadata]) -> String {
        let artistNames = artists.map(\.name)
        let combinedArtists = artistNames.joined(separator: ", ")
        let subtitleDetails = collection.subtitle
            .components(separatedBy: " • ")
            .filter { $0 != combinedArtists && !artistNames.contains($0) }
        var details = subtitleDetails
        if route.kind == "album" {
            if let releaseDate = collection.releaseDate, !releaseDate.isEmpty {
                details.append(String.localizedStringWithFormat(NSLocalizedString("Released %@", comment: ""), releaseDate))
            } else if let year = collection.year {
                details.append(String.localizedStringWithFormat(NSLocalizedString("Released %@", comment: ""), String(year)))
            }
        }
        if ["playlist", "likedPlaylist"].contains(route.kind), let songCount = collection.songCountText, !songCount.isEmpty {
            details.append(songCount)
        }
        return details.joined(separator: " • ")
    }

    private var autoPlaylistIcon: String {
        switch route.resourceID {
        case "downloaded": return "arrow.down.circle.fill"
        case "top": return "chart.line.uptrend.xyaxis"
        case "cached": return "internaldrive.fill"
        case "local": return "iphone"
        default: return "music.note.square.stack.fill"
        }
    }

    private func loadAutoPlaylist() async {
        let title: String
        var items: [MuzzaLiveItem]
        switch route.resourceID {
        case "downloaded":
            title = "Downloads"
            items = playback.downloads
        case "local":
            title = "Local"
            items = playback.localSongs
        case "cached":
            title = "Cached"
            items = playback.cachedSongs
        case "top":
            title = "My top 50"
            items = (try? await MuzzaAPI.topSongs().items) ?? []
        default:
            title = "Songs from library"
            items = playback.librarySongs
        }
        guard !Task.isCancelled else { return }
        items = visible(items)
        songs = items
        sections = []
        continuation = nil
        relatedContinuation = nil
        resolvedCollection = muzzaCollectionItem(
            id: route.resourceID, title: NSLocalizedString(title, comment: ""),
            subtitle: muzzaLocalizedCount(
                items.count,
                singular: "song",
                few: "songs few",
                plural: "songs"
            ),
            thumbnail: "", kind: "autoPlaylist"
        )
        loadError = nil
        isLoading = false
    }

    private func reload(forceRemote: Bool = false) async {
        if forceRemote && playback.canSyncPlaylists &&
            (route.kind == "likedPlaylist" || (route.kind == "autoPlaylist" && route.resourceID == "library")) {
            await playback.refreshLibrary(forceRemoteSync: true)
        }
        if route.kind == "autoPlaylist" {
            await loadAutoPlaylist()
            return
        }
        let id = UUID()
        requestID = id
        let key = "\(route.kind)-\(route.id)-\(route.params ?? "")-\(hideExplicit)-\(playback.accountScope ?? "")"
        let canPreserveItems = loadedKey == key
        isRefreshingCollection = true
        isLoading = true
        loadError = nil
        pageError = nil
        relatedError = nil
        if !canPreserveItems {
            songs = []
            remoteSongs = []
            sections = []
            resolvedCollection = nil
            continuation = nil
            relatedContinuation = nil
            loadedContinuations.removeAll()
        }
        defer {
            if requestID == id {
                isLoading = false
                isRefreshingCollection = false
            }
        }
        do {
            if let cached = try await MuzzaAPI.cachedCollection(route, hideExplicit: hideExplicit) {
                guard !Task.isCancelled, requestID == id else { return }
                try applyCollection(cached, key: key)
                isLoading = false
                if !forceRemote, let cachedAt = cached.cachedAt {
                    let age = Date().timeIntervalSince1970 - Double(cachedAt)
                    let maxAge: TimeInterval = route.kind == "album" ? 7 * 24 * 60 * 60 : 24 * 60 * 60
                    if age >= 0 && age < maxAge { return }
                }
            }
            let response = try await MuzzaAPI.collection(route, hideExplicit: hideExplicit, forceRemote: true)
            guard !Task.isCancelled, requestID == id else { return }
            try applyCollection(response, key: key)
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            loadError = error.localizedDescription
            if loadedKey != key, route.kind == "album" {
                resolvedCollection = playback.albums.first { $0.id == route.resourceID }
            } else if loadedKey != key, route.kind == "artist" {
                resolvedCollection = playback.artists.first { $0.id == route.resourceID }
                artistLikedCount = playback.liked.filter { song in
                    (!hideExplicit || !(song.explicit ?? false))
                        && song.artists?.contains { $0.id == route.resourceID } == true
                }.count
            } else if loadedKey != key, route.kind == "playlist" {
                resolvedCollection = playback.playlists.first {
                    $0.kind == "playlist" &&
                        MuzzaPlaylistOverlayStore<MuzzaLiveItem>.canonicalID($0.id) ==
                        MuzzaPlaylistOverlayStore<MuzzaLiveItem>.canonicalID(route.resourceID)
                }
                do {
                    songs = try playback.playlistTracks([], kind: route.kind, id: route.resourceID, hideExplicit: hideExplicit)
                } catch {
                    loadError = error.localizedDescription
                }
            }
        }
    }

    private func applyCollection(_ response: MuzzaLiveResponse, key: String) throws {
        remoteSongs = albumTracks(visible(response.items))
        songs = try playback.playlistTracks(remoteSongs, kind: route.kind, id: route.resourceID, hideExplicit: hideExplicit)
        sections = response.sections
        if let collection = response.collection {
            resolvedCollection = collection
            if route.kind == "artist" {
                let liked = playback.liked.filter { !hideExplicit || !($0.explicit ?? false) }
                artistLikedCount = liked.filter { song in
                    song.artists?.contains { $0.id == collection.id } == true
                }.count
            }
        }
        if response.continuation == "" {
            continuation = nil
            pageError = NSLocalizedString("YouTube returned an invalid continuation.", comment: "")
        } else {
            continuation = response.continuation
        }
        relatedContinuation = response.relatedContinuation
        loadedContinuations.removeAll()
        loadedKey = key
    }

    private func loadMore() async {
        guard !isLoading, !isRefreshingCollection,
              let token = continuation, !loadedContinuations.contains(token) else { return }
        let id = requestID
        isLoading = true
        pageError = nil
        defer { if requestID == id { isLoading = false } }
        do {
            let response = try await MuzzaAPI.collection(
                route,
                hideExplicit: hideExplicit,
                continuation: token,
                playlistId: resolvedCollection?.playlistId
            )
            guard !Task.isCancelled, requestID == id else { return }
            let updatedRemote = albumTracks(remoteSongs + visible(response.items))
            let updatedSongs = try playback.playlistTracks(updatedRemote, kind: route.kind, id: route.resourceID, hideExplicit: hideExplicit)
            loadedContinuations.insert(token)
            remoteSongs = updatedRemote
            songs = updatedSongs
            sections = mergedSections(response.sections, preserving: sections)
            if response.continuation == "" ||
                response.continuation == token ||
                response.continuation.map({ loadedContinuations.contains($0) }) == true {
                pageError = NSLocalizedString("YouTube returned an invalid continuation.", comment: "")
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

    private func loadRelated() async {
        guard !isLoadingRelated, !isRefreshingCollection,
              let token = relatedContinuation,
              !loadedContinuations.contains(token) else { return }
        let id = requestID
        relatedError = nil
        isLoadingRelated = true
        defer { isLoadingRelated = false }
        do {
            let relatedRoute = MuzzaCollectionRoute(id: route.resourceID, kind: "playlistRelated")
            let response = try await MuzzaAPI.collection(
                relatedRoute,
                hideExplicit: hideExplicit,
                continuation: token
            )
            guard !Task.isCancelled, requestID == id else { return }
            loadedContinuations.insert(token)
            sections = mergedSections(response.sections, preserving: sections)
            if response.relatedContinuation == token {
                relatedContinuation = nil
                relatedError = NSLocalizedString("YouTube returned a repeated related-playlist continuation.", comment: "")
            } else {
                relatedContinuation = response.relatedContinuation
            }
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            relatedError = error.localizedDescription
        }
    }

    private func uniqueItems(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        MuzzaMediaRules.uniqueMediaItems(items, identity: \.mediaIdentity)
    }

    private func albumTracks(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        let tracks = uniqueItems(items)
        guard route.kind == "album", let first = tracks.first, let last = tracks.last,
              tracks.count > 1, repeatedAlbumTrack(first, last) else { return tracks }
        return Array(tracks.dropLast())
    }

    private func repeatedAlbumTrack(_ first: MuzzaLiveItem, _ last: MuzzaLiveItem) -> Bool {
        if first.id == last.id { return true }
        return MuzzaMediaRules.isRepeatedAlbumTrack(
            firstTitle: first.title,
            firstArtists: (first.artists ?? []).map { $0.id ?? $0.name },
            firstDuration: first.duration,
            lastTitle: last.title,
            lastArtists: (last.artists ?? []).map { $0.id ?? $0.name },
            lastDuration: last.duration
        )
    }

    private func mergedSections(
        _ fresh: [MuzzaLiveSection],
        preserving old: [MuzzaLiveSection]
    ) -> [MuzzaLiveSection] {
        var merged = fresh
        for oldSection in old {
            if let index = merged.firstIndex(where: {
                $0.title == oldSection.title
                    && $0.moreItem?.kind == oldSection.moreItem?.kind
                    && $0.moreItem?.id == oldSection.moreItem?.id
            }) {
                let current = merged[index]
                let items = MuzzaMediaRules.uniqueMediaItems(
                    current.items + oldSection.items, identity: \.mediaIdentity
                )
                merged[index] = MuzzaLiveSection(
                    title: current.title,
                    items: items,
                    moreItem: current.moreItem ?? oldSection.moreItem
                )
            } else {
                merged.append(oldSection)
            }
        }
        return merged
    }
}

enum MuzzaLocalPlaylistArtworkStore {
    private static let maximumDimension: CGFloat = 1200
    static let didChange = Notification.Name("muzza.playlistArtwork.didChange")

    private static func fileURL(for playlistID: String) -> URL {
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("Muzza/PlaylistArtwork", isDirectory: true)
        var hash: UInt64 = 14695981039346656037
        for byte in playlistID.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return directory.appendingPathComponent("playlist-\(String(hash, radix: 16)).jpg")
    }

    static func image(for playlistID: String) -> UIImage? {
        UIImage(contentsOfFile: fileURL(for: playlistID).path)
    }

    @discardableResult
    static func save(_ data: Data, for playlistID: String) throws -> UIImage {
        guard let source = UIImage(data: data), source.size.width > 0, source.size.height > 0 else {
            throw MuzzaAPIError.requestFailed("The selected image could not be read.")
        }
        let scale = min(1, maximumDimension / max(source.size.width, source.size.height))
        let size = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in source.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = image.jpegData(compressionQuality: 0.88) else {
            throw MuzzaAPIError.requestFailed("The selected image could not be saved.")
        }
        let url = fileURL(for: playlistID)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        try jpeg.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        NotificationCenter.default.post(name: didChange, object: playlistID)
        return image
    }

    static func remove(for playlistID: String) throws {
        let url = fileURL(for: playlistID)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
            NotificationCenter.default.post(name: didChange, object: playlistID)
        }
    }
}

private struct MuzzaLocalPlaylistArtwork: View {
    let item: MuzzaLiveItem
    let size: CGFloat
    @State private var customArtwork: UIImage?
    @State private var photoSelection: PhotosPickerItem?
    @State private var artworkError: String?
    @State private var confirmation: MuzzaConfirmationRequest?

    var body: some View {
        PhotosPicker(selection: $photoSelection, matching: .images) {
            artwork
        }
        .buttonStyle(.plain)
        .contextMenu {
            if customArtwork != nil {
                Button(role: .destructive) {
                    confirmation = MuzzaConfirmationRequest(
                        title: "Remove custom cover?",
                        message: Text("This action cannot be undone."),
                        confirmTitle: "Remove"
                    ) {
                        do {
                            try MuzzaLocalPlaylistArtworkStore.remove(for: item.playlistArtworkKey)
                            customArtwork = nil
                        } catch {
                            artworkError = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Remove custom cover", systemImage: "trash")
                }
            }
        }
        .muzzaConfirmation(request: $confirmation)
        .alert(
            "Could not update artwork",
            isPresented: Binding(
                get: { artworkError != nil },
                set: { if !$0 { artworkError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { artworkError = nil }
        } message: {
            Text(artworkError ?? "")
        }
        .task(id: item.playlistArtworkKey) {
            customArtwork = MuzzaLocalPlaylistArtworkStore.image(for: item.playlistArtworkKey)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: MuzzaLocalPlaylistArtworkStore.didChange)
                .receive(on: DispatchQueue.main)
        ) { notification in
            guard notification.object as? String == item.playlistArtworkKey else { return }
            customArtwork = MuzzaLocalPlaylistArtworkStore.image(for: item.playlistArtworkKey)
        }
        .onChange(of: photoSelection) { selection in
            guard let selection else { return }
            Task {
                do {
                    guard let data = try await selection.loadTransferable(type: Data.self) else {
                        throw MuzzaAPIError.requestFailed("No image was selected.")
                    }
                    customArtwork = try MuzzaLocalPlaylistArtworkStore.save(data, for: item.playlistArtworkKey)
                } catch {
                    artworkError = error.localizedDescription
                }
                if photoSelection == selection { photoSelection = nil }
            }
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let customArtwork {
            Image(uiImage: customArtwork)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if !item.thumbnail.isEmpty {
            MuzzaArtwork(item: item, size: size)
        } else {
            Image(systemName: "music.note.list")
                .font(.system(size: 80, weight: .semibold))
                .foregroundStyle(MuzzaAccent.stored.contrastColor)
                .frame(width: size, height: size)
                .background(LinearGradient(
                    colors: [Color.accentColor, Color.accentColor.opacity(0.45)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}
