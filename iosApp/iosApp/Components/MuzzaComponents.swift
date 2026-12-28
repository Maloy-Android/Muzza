import Combine
import SwiftUI

struct MuzzaAddToPlaylistMenuButton: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback

    var body: some View {
        Button {
            playback.presentAddToPlaylist(for: [item])
        } label: {
            Label("Add to playlist", systemImage: "text.badge.plus")
        }
        .disabled(playback.isLibraryBusy)
    }
}

struct MuzzaAddToPlaylistDialog: View {
    @Environment(\.dismiss) private var dismissScreen
    @ObservedObject var playback: MuzzaPlayback
    private let requestedItems: [MuzzaLiveItem]?
    private let onAdded: () -> Void
    @State private var errorMessage: String?
    @State private var isAdding = false
    @State private var activePlaylist: MuzzaLiveItem?
    @State private var activeScope: String?
    @State private var activeUsesLocalOverlay = false
    @State private var addSession = MuzzaPlaylistAddSession()
    @State private var nextItemIndex = 0
    @State private var confirmationMessage = ""
    @State private var showAddConfirmation = false

    init(playback: MuzzaPlayback, items: [MuzzaLiveItem]? = nil, onAdded: @escaping () -> Void = {}) {
        _playback = ObservedObject(wrappedValue: playback)
        requestedItems = items
        self.onAdded = onAdded
    }

    private var items: [MuzzaLiveItem] { requestedItems ?? playback.addToPlaylistItems }

    private var playlists: [MuzzaLiveItem] {
        playback.playlists
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    if items.count > 1 && playlists.contains(where: {
                        MuzzaPlaylistOverlayRules.usesLocalOverlay(
                            kind: $0.kind, isEditable: $0.isEditable, canSync: playback.canSyncPlaylists
                        )
                    }) {
                        Section {
                            Text("Duplicate checks may reuse a recent snapshot during this batch. Changes elsewhere may not be detected.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if playlists.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "music.note.list")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No playlists available")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 180)
                } else {
                    ForEach(playlists) { playlist in
                        Button {
                            if activePlaylist?.libraryPlaylistIdentity != playlist.libraryPlaylistIdentity {
                                activePlaylist = playlist
                                activeScope = playback.accountScope
                                activeUsesLocalOverlay = MuzzaPlaylistOverlayRules.usesLocalOverlay(
                                    kind: playlist.kind, isEditable: playlist.isEditable, canSync: playback.canSyncPlaylists
                                )
                                addSession = MuzzaPlaylistAddSession()
                                nextItemIndex = 0
                            }
                            add(to: playlist, allowFirstDuplicate: false)
                        } label: {
                            HStack(spacing: 12) {
                                MuzzaArtwork(item: playlist, size: 52)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(playlist.title)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(playlistMetadata(playlist))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isAdding || playback.isLibraryBusy)
                    }
                }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismissScreen() }
                        .disabled(isAdding)
                }
            }
            .toolbar(.visible, for: .navigationBar)
            .overlay {
                if isAdding { ProgressView() }
            }
        }
        .confirmationDialog(confirmationMessage, isPresented: $showAddConfirmation, titleVisibility: .visible) {
            if let playlist = activePlaylist {
                Button("Add anyway") { add(to: playlist, allowFirstDuplicate: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .interactiveDismissDisabled(isAdding)
    }

    private func playlistMetadata(_ playlist: MuzzaLiveItem) -> String {
        var details = [String]()
        if MuzzaPlaylistOverlayRules.usesLocalOverlay(
            kind: playlist.kind, isEditable: playlist.isEditable, canSync: playback.canSyncPlaylists
        ) {
            details.append(NSLocalizedString("Changes are stored on this device", comment: ""))
        }
        let subtitle = playlist.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !subtitle.isEmpty && !["Playlist", "Local playlist"].contains(where: {
            $0.caseInsensitiveCompare(subtitle) == .orderedSame
        }) {
            details.append(subtitle)
        }
        if let songCount = playlist.songCountText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !songCount.isEmpty {
            details.append(songCount)
        }
        return details.isEmpty
            ? (playlist.kind == "localPlaylist" ? "Local playlist" : "Playlist")
            : details.joined(separator: " · ")
    }

    private func add(to playlist: MuzzaLiveItem, allowFirstDuplicate: Bool) {
        guard !isAdding else { return }
        isAdding = true
        errorMessage = nil
        Task {
            defer { isAdding = false }
            var allowDuplicate = allowFirstDuplicate
            do {
                while nextItemIndex < items.count {
                    guard playback.accountScope == activeScope,
                          activeUsesLocalOverlay == MuzzaPlaylistOverlayRules.usesLocalOverlay(
                            kind: playlist.kind, isEditable: playlist.isEditable, canSync: playback.canSyncPlaylists
                          ) else {
                        activePlaylist = nil
                        throw MuzzaAPIError.requestFailed(
                            NSLocalizedString("Playlist access changed. Choose the playlist again.", comment: "")
                        )
                    }
                    let item = items[nextItemIndex]
                    try await playback.add(item, to: playlist, allowDuplicate: allowDuplicate, session: addSession)
                    nextItemIndex += 1
                    allowDuplicate = false
                }
                onAdded()
                dismissScreen()
            } catch MuzzaAPIError.duplicateSong {
                confirmationMessage = NSLocalizedString("This song is already in the playlist.", comment: "")
                showAddConfirmation = true
            } catch MuzzaAPIError.playlistDuplicateCheckUnavailable {
                confirmationMessage = NSLocalizedString(
                    "Could not check the complete original playlist for duplicates. Add this song anyway?", comment: ""
                )
                showAddConfirmation = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct MuzzaPageBackground: ViewModifier {
    @AppStorage("muzza.pureBlack") private var pureBlack = false
    @Environment(\.colorScheme) private var colorScheme

    init() {}

    func body(content: Content) -> some View {
        content.background(pureBlack && colorScheme == .dark ? Color.black : Color(.systemBackground))
    }
}

struct MuzzaHeader: View {
    let title: String
    let search: () -> Void
    let account: MuzzaAccount
    let playback: MuzzaPlayback
    let settings: () -> Void
    @State private var showHistory = false
    @State private var showStats = false

    init(
        _ title: String,
        search: @escaping () -> Void,
        account: MuzzaAccount,
        playback: MuzzaPlayback,
        settings: @escaping () -> Void
    ) {
        self.title = title
        self.search = search
        self.account = account
        self.playback = playback
        self.settings = settings
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(LocalizedStringKey(title))
                .font(.system(size: 29, weight: .bold))
                .lineLimit(1)
            Spacer()
            Button(action: search) {
                Image(systemName: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .background(Color(.secondarySystemFill))
                    .clipShape(Circle())
            }
                .accessibilityLabel("Search")
            Menu {
                Button { showHistory = true } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                Button { showStats = true } label: {
                    Label("Statistics", systemImage: "chart.bar")
                }
                Button(action: settings) {
                    Label("Settings", systemImage: "gearshape")
                }
            } label: {
                if let profile = account.profile, let avatarUrl = profile.thumbnailUrl, let url = URL(string: avatarUrl) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Circle().fill(Color(.secondarySystemFill))
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(Circle())
                    .contentShape(Rectangle())
                        .accessibilityLabel("Account")
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .background(Color(.secondarySystemFill))
                        .clipShape(Circle())
                        .contentShape(Rectangle())
                        .accessibilityLabel("Account")
                }
            }
            .menuStyle(.borderlessButton)
        }
        .padding(.bottom, 6)
        .fullScreenCover(isPresented: $showHistory) {
            MuzzaLibraryDetailSheet(isStats: false, playback: playback, account: account)
        }
        .fullScreenCover(isPresented: $showStats) {
            MuzzaLibraryDetailSheet(isStats: true, playback: playback, account: account)
        }
    }
}

struct MuzzaScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct MuzzaBottomOverlayInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var muzzaBottomOverlayInset: CGFloat {
        get { self[MuzzaBottomOverlayInsetKey.self] }
        set { self[MuzzaBottomOverlayInsetKey.self] = newValue }
    }
}

private struct MuzzaHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// Top bar that scrolls away with the content and returns on any upward scroll.
struct MuzzaCollapsingScrollView<Content: View>: View {
    let title: String
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    let search: () -> Void
    let settings: () -> Void
    var onRefresh: (() async -> Void)? = nil
    var onScrollVisibilityChange: ((Bool) -> Void)? = nil
    @ViewBuilder let content: () -> Content
    @State private var isRefreshing = false
    @State private var pull: CGFloat = 0
    @AppStorage("muzza.pureBlack") private var pureBlack = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var headerHeight: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var lastY: CGFloat = 0
    @State private var snapTask: Task<Void, Never>?
    @Environment(\.muzzaBottomOverlayInset) private var bottomOverlayInset

    private var topInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?.keyWindow?.safeAreaInsets.top ?? 0
    }

    private var background: Color {
        pureBlack && colorScheme == .dark ? Color.black : Color(.systemBackground)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(spacing: 0) {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: MuzzaScrollOffsetKey.self,
                            value: geometry.frame(in: .named("muzzaTopBarScroll")).minY
                        )
                    }
                    .frame(height: 0)
                    MuzzaHeader(title, search: {}, account: account, playback: playback, settings: {})
                        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
                        .hidden().allowsHitTesting(false)
                    content()
                }
                .padding(.bottom, bottomOverlayInset + 16)
            }
            .coordinateSpace(name: "muzzaTopBarScroll")
            .refreshable {
                isRefreshing = true
                // Unstructured so SwiftUI re-rendering during the pull can't cancel the network requests.
                if let onRefresh { await Task { await onRefresh() }.value }
                isRefreshing = false
            }
            .onPreferenceChange(MuzzaScrollOffsetKey.self) { y in
                pull = max(0, y)
                if y >= 0 {
                    offset = 0
                    onScrollVisibilityChange?(true)
                } else if y < lastY - 2 {
                    onScrollVisibilityChange?(false)
                } else if y > lastY + 2 {
                    onScrollVisibilityChange?(true)
                } else {
                    let hide = headerHeight + topInset
                    offset = min(0, max(-hide, offset + (y - lastY)))
                }
                lastY = y
                snapTask?.cancel()
                snapTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled else { return }
                    let hide = headerHeight + topInset
                    let target: CGFloat = offset > -hide / 2 ? 0 : -hide
                    if offset != target { withAnimation(.easeOut(duration: 0.2)) { offset = target } }
                }
            }
            MuzzaHeader(
                title, search: search,
                account: account,
                playback: playback,
                settings: settings
            )
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .background(background)
                .background(alignment: .bottom) {
                    LinearGradient(colors: [background, background.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 14).offset(y: 14)
                }
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: MuzzaHeaderHeightKey.self, value: geometry.size.height)
                    }
                }
                .offset(y: offset)
            if isRefreshing || pull > 12 {
                Group {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        ProgressView(value: min(1, pull / 80))
                            .progressViewStyle(.circular)
                    }
                }
                .padding(8)
                .background(.regularMaterial, in: Circle())
                .padding(.top, headerHeight + 44)
                .frame(maxWidth: .infinity, alignment: .top)
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .onPreferenceChange(MuzzaHeaderHeightKey.self) { headerHeight = $0 }
        .overlay(alignment: .top) {
            Color.clear.frame(height: 0)
                .background(alignment: .bottom) { background.frame(height: topInset) }
        }
    }
}

@MainActor struct MuzzaSpeedDial: View {
    let items: [MuzzaLiveItem]
    @ObservedObject var playback: MuzzaPlayback
    @Binding var isRandomizing: Bool
    let randomize: () -> Void
    @State private var page = 0
    @State private var randomRoute: MuzzaCollectionRoute?
    @State private var confirmation: MuzzaConfirmationRequest?
    @State private var selecting = false
    @State private var selectedSongIDs = Set<String>()
    private let columns = 3
    private let rows = 3

    init(
        items: [MuzzaLiveItem], playback: MuzzaPlayback,
        isRandomizing: Binding<Bool>, randomize: @escaping () -> Void
    ) {
        self.items = items
        _playback = ObservedObject(wrappedValue: playback)
        _isRandomizing = isRandomizing
        self.randomize = randomize
    }

    private var cells: [MuzzaLiveItem?] {
        var result: [MuzzaLiveItem?] = items
        result.insert(nil, at: min(columns * rows - 1, result.count))
        return result
    }

    var body: some View {
        let perPage = columns * rows
        let cells = cells
        let width = (UIScreen.main.bounds.width - 32) / CGFloat(columns)
        let pages = (cells.count + perPage - 1) / perPage
        VStack(spacing: 6) {
            let songs = items.filter { $0.kind == "song" }.reduce(into: [MuzzaLiveItem]()) { result, item in
                if !result.contains(where: { $0.id == item.id }) { result.append(item) }
            }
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
                .font(.caption.weight(.semibold))
            }
            TabView(selection: $page) {
                ForEach(0..<pages, id: \.self) { index in
                    VStack(spacing: 0) {
                        ForEach(0..<rows, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(0..<columns, id: \.self) { column in
                                    let cell = index * perPage + row * columns + column
                                    Group {
                                        if cell < cells.count {
                                            if let item = cells[cell] {
                                                tile(item, side: width - 8)
                                            } else {
                                                randomTile
                                            }
                                        } else {
                                            Color.clear
                                        }
                                    }
                                    .frame(width: width, height: width)
                                    .padding(4)
                                    .frame(width: width, height: width)
                                }
                            }
                        }
                    }
                    .tag(index)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: width * CGFloat(rows))
            if pages > 1 {
                HStack(spacing: 8) {
                    ForEach(0..<pages, id: \.self) { index in
                        Circle()
                            .fill(index == page ? MuzzaAccent.stored.effectiveColor : Color(.tertiaryLabel))
                            .frame(width: 8, height: 8)
                    }
                }
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { randomRoute != nil }, set: { if !$0 { randomRoute = nil } }
        )) {
            if let randomRoute { MuzzaCollectionView(route: randomRoute, playback: playback) }
        }
        .muzzaConfirmation(request: $confirmation)
        .onChange(of: items) { updated in
            selectedSongIDs.formIntersection(updated.filter { $0.kind == "song" }.map(\.id))
            if !updated.contains(where: { $0.kind == "song" }) { selecting = false }
        }
    }

    @ViewBuilder
    private func tile(_ item: MuzzaLiveItem, side: CGFloat) -> some View {
        let active = playback.current?.id == item.id
            || muzzaIsCollectionActive(item, playback: playback)
        if selecting && item.kind == "song" {
            Button {
                if !selectedSongIDs.insert(item.id).inserted { selectedSongIDs.remove(item.id) }
            } label: {
                card(item, side: side, active: active)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: selectedSongIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2).foregroundStyle(.white).shadow(radius: 3).padding(6)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(item.title))
            .accessibilityAddTraits(selectedSongIDs.contains(item.id) ? .isSelected : [])
        } else if item.kind == "song" {
            Button { play(item) } label: { card(item, side: side, active: active) }
                .buttonStyle(.plain)
                .contextMenu { menu(item) }
        } else {
            NavigationLink(value: MuzzaCollectionRoute(item: item)) { card(item, side: side, active: active) }
                .buttonStyle(.plain)
                .contextMenu { menu(item) }
        }
    }

    @ViewBuilder
    private func menu(_ item: MuzzaLiveItem) -> some View {
        if !MuzzaLocalLibrary.isLocal(item) {
            Button { playback.startRadio(item) } label: {
                Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
            }
        }
        Button { playback.enqueue(item, playNext: true) } label: {
            Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button { playback.enqueue(item, playNext: false) } label: {
            Label("Add to queue", systemImage: "text.badge.plus")
        }
        if item.kind == "song" {
            Button { muzzaToggleLike(item, playback: playback, confirmation: $confirmation) } label: {
                Label(playback.isLiked(item) ? "Remove like" : "Like",
                      systemImage: playback.isLiked(item) ? "heart.slash" : "heart")
            }
            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
            Button { muzzaToggleSongLibrary(item, playback: playback, confirmation: $confirmation) } label: {
                Label(
                    playback.isInLibrary(item) ? "Remove from library" : "Add to library",
                    systemImage: playback.isInLibrary(item) ? "bookmark.slash" : "bookmark"
                )
            }
            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
            if !MuzzaLocalLibrary.isLocal(item) {
                Button {
                    if playback.isDownloaded(item) {
                        muzzaConfirmDownloadRemoval(item, playback: playback, confirmation: $confirmation)
                    }
                    else { playback.download(item) }
                } label: {
                    Label(playback.isDownloaded(item) ? "Remove download" : "Download", systemImage: "arrow.down.circle")
                }
            }
            if !playback.playlists.isEmpty {
                MuzzaAddToPlaylistMenuButton(item: item, playback: playback)
            }
        }
        let targets = muzzaNavigationTargets(for: item)
        if !targets.isEmpty {
            Section("Navigate") {
                ForEach(targets) { target in
                    Button { randomRoute = MuzzaCollectionRoute(item: target.item) } label: {
                        Label(target.title, systemImage: target.systemImage)
                    }
                }
            }
        }
    }

    private func card(_ item: MuzzaLiveItem, side: CGFloat, active: Bool) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            MuzzaArtwork(item: item, size: side)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.4), location: 0),
                    .init(color: .clear, location: 0.35),
                    .init(color: .black.opacity(0.6), location: 0.7),
                    .init(color: .black.opacity(0.9), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            HStack(spacing: 2) {
                Text(item.title).font(.subheadline.bold()).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 0)
                if item.kind != "song" {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.white)
                }
            }
            .padding(8)
            if active && playback.isPlaying {
                Image(systemName: "waveform").font(.caption.bold()).foregroundStyle(.white)
                    .padding(6).background(.black.opacity(0.6)).clipShape(Circle())
                    .padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var randomTile: some View {
        Button { randomize() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(MuzzaAccent.stored.effectiveColor.opacity(0.35))
                let offsets: [(CGFloat, CGFloat)] = [(-1, -1), (1, -1), (0, 0), (-1, 1), (1, 1)]
                ForEach(Array(offsets.enumerated()), id: \.offset) { _, offset in
                    Circle().fill(MuzzaAccent.stored.effectiveColor.opacity(0.9)).frame(width: 14, height: 14)
                        .offset(x: isRandomizing ? 0 : offset.0 * 24, y: isRandomizing ? 0 : offset.1 * 24)
                }
                if isRandomizing { ProgressView() }
            }
            .animation(.easeInOut(duration: 0.6), value: isRandomizing)
        }
        .buttonStyle(.plain)
        .disabled(selecting)
        .accessibilityLabel("Random")
    }

    private func play(_ item: MuzzaLiveItem) {
        if playback.current?.id == item.id {
            if playback.isPlaying { playback.pause() } else { playback.resume() }
        } else if !MuzzaLocalLibrary.isLocal(item) {
            playback.startRadio(item, endpoint: item.radioEndpoint)
        } else {
            playback.play(item)
        }
    }

}

struct MuzzaBatchSongActions: View {
    let items: [MuzzaLiveItem]
    @ObservedObject var playback: MuzzaPlayback
    let clear: () -> Void
    @State private var showPlaylist = false
    @State private var playlistItems: [MuzzaLiveItem] = []
    @State private var playlistAdded = false
    @State private var isAddingToLibrary = false

    init(items: [MuzzaLiveItem], playback: MuzzaPlayback, clear: @escaping () -> Void) {
        self.items = items
        _playback = ObservedObject(wrappedValue: playback)
        self.clear = clear
    }

    var body: some View {
        Menu {
            Button {
                guard let first = items.first else { return }
                playback.play(first, in: items, startingAt: 0)
                clear()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            Button {
                playback.playShuffled(items)
                clear()
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            Button {
                let hasQueue = !playback.queue.isEmpty
                let ordered = hasQueue ? Array(items.reversed()) : items
                for item in ordered { playback.enqueue(item, playNext: hasQueue) }
                clear()
            } label: {
                Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Button {
                for item in items { playback.enqueue(item, playNext: false) }
                clear()
            } label: {
                Label("Add to queue", systemImage: "text.badge.plus")
            }
            Button {
                playlistItems = items
                playlistAdded = false
                showPlaylist = true
            } label: {
                Label("Add to playlist", systemImage: "text.badge.plus")
            }
            .disabled(playback.playlists.isEmpty)
            Button {
                let selectedItems = items
                isAddingToLibrary = true
                Task {
                    defer { isAddingToLibrary = false }
                    if await playback.addSongsToLibrary(selectedItems) { clear() }
                }
            } label: {
                Label("Add to library", systemImage: "bookmark")
            }
            .disabled(!playback.libraryLoaded || playback.isLibraryBusy || isAddingToLibrary)
            Button {
                playback.downloadBatch(items)
                clear()
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
            .disabled(!playback.libraryLoaded)
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .disabled(items.isEmpty)
        .fullScreenCover(isPresented: $showPlaylist, onDismiss: {
            if playlistAdded { clear() }
        }) {
            MuzzaAddToPlaylistDialog(playback: playback, items: playlistItems) {
                playlistAdded = true
            }.muzzaTint()
        }
    }
}

struct MuzzaSelectableSongRow<Content: View>: View {
    let title: String
    let selecting: Bool
    let selected: Bool
    let toggle: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        if selecting {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                    content().allowsHitTesting(false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            content()
        }
    }
}

// Compact 4-row horizontally paged song list used by the library and artist screens.
struct MuzzaSongGrid: View {
    let items: [MuzzaLiveItem]
    @ObservedObject var playback: MuzzaPlayback
    let queueTitle: String?
    var startsRadio = false
    @State private var selecting = false
    @State private var selected = Set<Int>()

    init(items: [MuzzaLiveItem], playback: MuzzaPlayback, queueTitle: String?, startsRadio: Bool = false) {
        self.items = items
        _playback = ObservedObject(wrappedValue: playback)
        self.queueTitle = queueTitle
        self.startsRadio = startsRadio
    }

    var body: some View {
        let columns = stride(from: 0, to: items.count, by: 4).map { Array(items[$0..<min($0 + 4, items.count)]) }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(LocalizedStringKey(selecting ? "Done" : "Select")) {
                    selecting.toggle()
                    selected.removeAll()
                }
                if selecting {
                    Button("Select all") { selected = Set(items.indices) }
                    MuzzaBatchSongActions(
                        items: selected.sorted().filter { items.indices.contains($0) }.map { items[$0] },
                        playback: playback
                    ) { selected.removeAll() }
                }
            }
            .font(.caption.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { columnIndex, column in
                        VStack(spacing: 0) {
                            ForEach(Array(column.enumerated()), id: \.offset) { offset, item in
                                let index = columnIndex * 4 + offset
                                MuzzaSelectableSongRow(
                                    title: item.title, selecting: selecting, selected: selected.contains(index),
                                    toggle: {
                                        if !selected.insert(index).inserted { selected.remove(index) }
                                    }
                                ) {
                                    MuzzaSongRow(
                                        item: item, playback: playback, queue: items,
                                        queueIndex: index, queueTitle: queueTitle,
                                        compact: true,
                                        onPlay: startsRadio ? {
                                            if playback.current?.id == item.id {
                                                playback.toggle()
                                            } else {
                                                playback.startRadio(item, endpoint: item.radioEndpoint)
                                            }
                                        } : nil
                                    )
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .frame(width: UIScreen.main.bounds.width - 72)
                    }
                }
            }
        }
        .onChange(of: items) { _ in selected.removeAll() }
    }
}

@MainActor func muzzaIsCollectionActive(_ item: MuzzaLiveItem, playback: MuzzaPlayback) -> Bool {
    guard let current = playback.current else { return false }
    switch item.kind {
    case "album":
        return current.album?.id == item.id
            || (item.playlistId != nil && current.playlistId == item.playlistId)
    case "playlist":
        return current.playlistId == item.id
            || (item.playlistId != nil && current.playlistId == item.playlistId)
    default:
        return false
    }
}

@MainActor func muzzaToggleCollectionPlayback(_ item: MuzzaLiveItem, playback: MuzzaPlayback) {
    if muzzaIsCollectionActive(item, playback: playback) {
        if playback.isPlaying { playback.pause() } else { playback.resume() }
    } else {
        playback.playCollection(item)
    }
}

@MainActor private func muzzaToggleLike(
    _ item: MuzzaLiveItem, playback: MuzzaPlayback, confirmation: Binding<MuzzaConfirmationRequest?>
) {
    guard playback.isLiked(item) else { playback.toggleLike(item); return }
    confirmation.wrappedValue = MuzzaConfirmationRequest(
        title: "Remove like?", message: Text(item.title), confirmTitle: "Remove"
    ) {
        if playback.isLiked(item) { playback.toggleLike(item) }
    }
}

@MainActor private func muzzaToggleSongLibrary(
    _ item: MuzzaLiveItem, playback: MuzzaPlayback, confirmation: Binding<MuzzaConfirmationRequest?>
) {
    guard playback.isInLibrary(item) else { playback.toggleSongLibrary(item); return }
    confirmation.wrappedValue = MuzzaConfirmationRequest(
        title: "Remove from library?", message: Text(item.title), confirmTitle: "Remove"
    ) {
        if playback.isInLibrary(item) { playback.toggleSongLibrary(item) }
    }
}

@MainActor private func muzzaToggleSaved(
    _ item: MuzzaLiveItem, playback: MuzzaPlayback, confirmation: Binding<MuzzaConfirmationRequest?>
) {
    guard playback.isSaved(item) else { playback.toggleSaved(item); return }
    confirmation.wrappedValue = MuzzaConfirmationRequest(
        title: "Remove from library?", message: Text(item.title), confirmTitle: "Remove"
    ) {
        if playback.isSaved(item) { playback.toggleSaved(item) }
    }
}

@MainActor private func muzzaConfirmDownloadRemoval(
    _ item: MuzzaLiveItem, playback: MuzzaPlayback, confirmation: Binding<MuzzaConfirmationRequest?>
) {
    confirmation.wrappedValue = MuzzaConfirmationRequest(
        title: "Remove download?", message: Text(item.title), confirmTitle: "Remove"
    ) {
        Task { _ = await playback.removeDownload(item) }
    }
}

struct MuzzaArtwork: View {
    let item: MuzzaLiveItem
    let size: CGFloat
    var aspectRatio: CGFloat = 1
    @State private var modelImage: UIImage?
    @State private var isLoadingImage = false
    @State private var displayedRequest: ArtworkRequest?
    @State private var localImage: UIImage?
    @State private var localImageID: String?
    private static let imageCache = NSCache<NSURL, UIImage>()

    private struct ArtworkRequest: Hashable {
        let id: String
        let kind: String
        let thumbnail: String
    }

    private var artworkRequest: ArtworkRequest {
        ArtworkRequest(id: item.id, kind: item.kind, thumbnail: item.thumbnail)
    }

    var body: some View {
        let request = artworkRequest
        Group {
            if ["localPlaylist", "playlist"].contains(request.kind),
               localImageID == item.playlistArtworkKey, let localImage {
                Image(uiImage: localImage).resizable().scaledToFill()
            } else if displayedRequest == request, let modelImage {
                Image(uiImage: modelImage).resizable().scaledToFill()
            } else if displayedRequest == request && isLoadingImage {
                placeholder.muzzaShimmer()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size / max(aspectRatio, 0.1))
        .modifier(MuzzaArtworkClip(kind: item.kind, size: size))
        .task(id: request) {
            await loadImage(for: request)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: MuzzaLocalPlaylistArtworkStore.didChange)
                .receive(on: DispatchQueue.main)
        ) { notification in
            guard ["localPlaylist", "playlist"].contains(item.kind),
                  let playlistID = notification.object as? String,
                  playlistID == item.playlistArtworkKey else { return }
            localImageID = playlistID
            localImage = MuzzaLocalPlaylistArtworkStore.image(for: playlistID)
        }
    }

    @MainActor
    private func loadImage(for request: ArtworkRequest) async {
        guard !Task.isCancelled else { return }
        displayedRequest = request
        modelImage = nil
        isLoadingImage = false
        if ["localPlaylist", "playlist"].contains(request.kind) {
            localImageID = item.playlistArtworkKey
            localImage = MuzzaLocalPlaylistArtworkStore.image(for: item.playlistArtworkKey)
        } else {
            localImageID = nil
            localImage = nil
        }

        var rawURL = request.thumbnail.hasPrefix("//") ? "https:\(request.thumbnail)" : request.thumbnail
        if request.kind == "artist" || request.kind == "artistBanner" {
            rawURL = rawURL.replacingOccurrences(of: "-p-l90", with: "-l90")
        }
        guard var components = URLComponents(string: rawURL),
              ["https", "http"].contains(components.scheme?.lowercased() ?? "") else { return }
        components.scheme = "https"
        guard let url = components.url else { return }
        let key = url as NSURL
        if let cached = Self.imageCache.object(forKey: key) {
            modelImage = cached
        } else if let data = Self.readDisk(url), let image = UIImage(data: data) {
            Self.imageCache.setObject(image, forKey: key)
            modelImage = image
        } else {
            isLoadingImage = true
            await loadImage(from: url, cacheKey: key, request: request)
            if !Task.isCancelled, displayedRequest == request {
                isLoadingImage = false
            }
        }
    }

    private static let diskDirectory: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func diskURL(_ url: URL) -> URL {
        var hash: UInt64 = 14695981039346656037
        for byte in url.absoluteString.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return diskDirectory.appendingPathComponent(String(hash, radix: 16))
    }

    private static func readDisk(_ url: URL) -> Data? { try? Data(contentsOf: diskURL(url)) }

    private static func writeDisk(_ data: Data, for url: URL) {
        try? data.write(to: diskURL(url), options: .atomic)
    }

    @MainActor
    private func loadImage(from url: URL, cacheKey: NSURL, request: ArtworkRequest) async {
        do {
            var urlRequest = URLRequest(url: url)
            urlRequest.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            urlRequest.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw MuzzaAPIError.requestFailed("The artwork image could not be loaded.")
            }
            guard !Task.isCancelled, displayedRequest == request, let image = UIImage(data: data) else { return }
            Self.imageCache.setObject(image, forKey: cacheKey)
            Self.writeDisk(data, for: url)
            modelImage = image
        } catch {
            if !Task.isCancelled, displayedRequest == request { modelImage = nil }
        }
    }

    private var placeholder: some View {
        Rectangle()
            .fill(Color(.secondarySystemFill))
            .overlay {
                Image(systemName: item.kind == "artist" ? "person.fill" : "music.note")
                    .font(.system(size: max(16, size * 0.24)))
                    .foregroundStyle(.secondary)
            }
    }
}

private struct MuzzaArtworkClip: ViewModifier {
    let kind: String
    let size: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if kind == "artist" {
            content.clipShape(Circle())
                .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        } else if kind == "artistBanner" {
            content
        } else {
            content.clipShape(RoundedRectangle(cornerRadius: max(8, size * 0.06)))
        }
    }
}

private struct MuzzaShimmerEffect: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { geometry in
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(0.35), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geometry.size.width * 1.4)
                        .rotationEffect(.degrees(18))
                        .offset(x: phase * geometry.size.width * 2)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }
}

extension View {
    func muzzaShimmer() -> some View {
        modifier(MuzzaShimmerEffect())
    }
}

struct MuzzaCollectionLoadingSkeleton: View {
    let kind: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if kind == "artist" {
                Rectangle().fill(Color(.tertiarySystemFill))
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .muzzaShimmer()
                    .padding(.horizontal, -8)
            } else {
                HStack {
                    Spacer()
                    RoundedRectangle(cornerRadius: 16).fill(Color(.tertiarySystemFill))
                        .frame(width: 210, height: 210)
                        .muzzaShimmer()
                    Spacer()
                }
            }
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(.tertiarySystemFill))
                .frame(width: 250, height: 28)
                .muzzaShimmer()
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(.tertiarySystemFill))
                .frame(width: 180, height: 16)
                .muzzaShimmer()
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(.tertiarySystemFill))
                        .frame(width: 52, height: 52)
                        .muzzaShimmer()
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(.tertiarySystemFill))
                            .frame(width: 190, height: 14)
                            .muzzaShimmer()
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(.tertiarySystemFill))
                            .frame(width: 130, height: 12)
                            .muzzaShimmer()
                    }
                    Spacer()
                }
            }
        }
        .accessibilityLabel("Loading collection")
        .accessibilityHidden(true)
    }
}

private func skeletonBlock(_ width: CGFloat? = nil, _ height: CGFloat, radius: CGFloat = 6) -> some View {
    RoundedRectangle(cornerRadius: radius)
        .fill(Color(.tertiarySystemFill))
        .frame(width: width, height: height)
        .muzzaShimmer()
}

struct MuzzaLibrarySkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RoundedRectangle(cornerRadius: 14).fill(Color(.tertiarySystemFill))
                .frame(height: 88).muzzaShimmer()
            skeletonBlock(190, 24)
            MuzzaGridSkeleton(rows: 3)
        }
        .padding(.top, 8)
        .accessibilityHidden(true)
    }
}

struct MuzzaLyricsSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<9, id: \.self) { index in
                skeletonBlock(CGFloat(140 + (index * 53) % 150), 22, radius: 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(24)
        .accessibilityHidden(true)
    }
}

struct MuzzaSongRowsSkeleton: View {
    var count = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<count, id: \.self) { _ in
                HStack(spacing: 12) {
                    skeletonBlock(52, 52, radius: 7)
                    VStack(alignment: .leading, spacing: 8) {
                        skeletonBlock(190, 14, radius: 4)
                        skeletonBlock(130, 12, radius: 4)
                    }
                    Spacer()
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct MuzzaGridSkeleton: View {
    var rows = 3

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 16) {
            ForEach(0..<(rows * 2), id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 10).fill(Color(.tertiarySystemFill))
                        .aspectRatio(1, contentMode: .fit).muzzaShimmer()
                    skeletonBlock(120, 14, radius: 4)
                    skeletonBlock(80, 12, radius: 4)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct MuzzaGenreSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<2, id: \.self) { _ in
                skeletonBlock(160, 24)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(0..<6, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemFill))
                            .frame(height: 48).muzzaShimmer()
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct MuzzaSectionsSkeleton: View {
    var count = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    skeletonBlock(180, 24)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(0..<3, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 8) {
                                    skeletonBlock(164, 164, radius: 10)
                                    skeletonBlock(120, 14, radius: 4)
                                    skeletonBlock(80, 12, radius: 4)
                                }
                            }
                        }
                    }
                    .disabled(true)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct MuzzaVideoBrowseShimmer: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(.tertiarySystemFill))
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .muzzaShimmer()
                    skeletonBlock(nil, 14, radius: 4)
                    skeletonBlock(110, 12, radius: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

private func stripeColor(_ value: Int64?) -> Color {
    guard let value else { return .accentColor }
    let argb = UInt32(truncatingIfNeeded: value)
    return Color(
        red: Double((argb >> 16) & 0xFF) / 255,
        green: Double((argb >> 8) & 0xFF) / 255,
        blue: Double(argb & 0xFF) / 255
    )
}

struct MuzzaPlayerSlider: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject private var timeline: MuzzaPlaybackProgress
    @State private var previewProgress: Double?
    let accent: Color
    let secondary: Color

    init(playback: MuzzaPlayback, accent: Color, secondary: Color) {
        _playback = ObservedObject(wrappedValue: playback)
        _timeline = ObservedObject(wrappedValue: playback.progress)
        self.accent = accent
        self.secondary = secondary
    }

    private var progress: Double {
        let value = previewProgress ?? (timeline.duration > 0 ? timeline.position / timeline.duration : 0)
        return min(max(value, 0), 1)
    }

    private var displayedPosition: Double {
        previewProgress.map { $0 * timeline.duration } ?? timeline.position
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(secondary.opacity(0.24))
                        .frame(height: 4)
                    Capsule()
                        .fill(accent)
                        .frame(width: geometry.size.width * progress, height: 4)
                    Circle()
                        .fill(accent)
                        .frame(width: 14, height: 14)
                        .offset(x: min(max(geometry.size.width * progress - 7, 0), max(geometry.size.width - 14, 0)))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            previewProgress = scrubProgress(value.location.x, width: geometry.size.width)
                        }
                        .onEnded { value in
                            let next = scrubProgress(value.location.x, width: geometry.size.width)
                            playback.seek(to: next * timeline.duration)
                            previewProgress = nil
                        }
                )
            }
            .frame(height: 28)
            .disabled(timeline.duration <= 0)
            HStack {
                Text(timeText(displayedPosition))
                Spacer()
                Text(timeText(timeline.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(secondary)
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(Text("\(timeText(displayedPosition)) of \(timeText(timeline.duration))"))
        .accessibilityAdjustableAction { direction in
            guard timeline.duration > 0 else { return }
            let step = max(timeline.duration * 0.05, 5)
            switch direction {
            case .increment:
                playback.seek(to: min(timeline.position + step, timeline.duration))
            case .decrement:
                playback.seek(to: max(timeline.position - step, 0))
            @unknown default:
                break
            }
        }
    }

    private func scrubProgress(_ x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(max(Double(x / width), 0), 1)
    }

    private func timeText(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0:00" }
        let seconds = Int(value)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct MuzzaMediaSectionView: View {
    let section: MuzzaLiveSection
    @ObservedObject var playback: MuzzaPlayback
    @State private var navigationDestination: MuzzaCollectionRoute?
    @State private var confirmation: MuzzaConfirmationRequest?
    @State private var selectingSongs = false
    @State private var selectedSongIDs = Set<String>()
    var layout: Layout = .horizontal
    var mediaAspectRatio: CGFloat = 1
    var showsTitle = true
    var showsSeeAll = true
    var hidesArtistNavigation = false
    var usesSongGrid = false
    var songGridStartsRadio = false
    var isSimilar = false
    var homeExtraStyle: HomeExtraStyle? = nil
    var homeNavigation: HomeNavigation? = nil
    var onOpenLibrary: (() -> Void)? = nil
    var fallbackArtistName: String? = nil
    var showsAlbumReleaseYearForLibrarySection = false

    enum Layout: Equatable {
        case horizontal
        case grid
        case list
    }

    enum HomeExtraStyle: Equatable {
        case dailyDiscover
        case community
    }

    enum HomeNavigation {
        case disabled
        case library
        case route(MuzzaCollectionRoute)
    }

    private var effectiveHomeNavigation: HomeNavigation? {
        guard let homeNavigation else { return nil }
        let onlyVideos = section.items.allSatisfy {
            $0.kind == "song" && $0.isVideoSong == true
        }
        guard section.moreItem != nil, !onlyVideos else { return .disabled }
        if case .library = homeNavigation, onOpenLibrary == nil { return .disabled }
        return homeNavigation
    }

    private var hasSeeAll: Bool {
        guard showsSeeAll, section.moreItem != nil else { return false }
        if case .some(.disabled) = effectiveHomeNavigation { return false }
        return true
    }

    private var mediaItems: [MuzzaLiveItem] {
        MuzzaMediaRules.uniqueMediaItems(section.items, identity: \.mediaIdentity)
    }

    private var usesCompactSongGrid: Bool {
        usesSongGrid && layout == .horizontal
            && mediaItems.allSatisfy({ $0.kind == "song" && $0.isVideoSong != true })
            && !(section.moreItem?.id.hasPrefix("MPLAUC") ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isSimilar, let source = section.moreItem {
                NavigationLink(value: MuzzaCollectionRoute(item: source)) {
                    HStack(spacing: 12) {
                        MuzzaArtwork(item: source, size: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Similar to").font(.subheadline).foregroundStyle(.secondary)
                            Text(section.title).font(.title3.bold()).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.plain)
            } else if (showsTitle && !section.title.isEmpty) || hasSeeAll
                        || (homeNavigation != nil && section.watchEndpoint != nil) {
                HStack {
                    if showsTitle && !section.title.isEmpty {
                        sectionTitle
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer()
                    }
                    if hasSeeAll, let moreItem = section.moreItem {
                        seeAll(for: moreItem)
                    }
                    if homeNavigation != nil, let endpoint = section.watchEndpoint {
                        let songs = section.items.filter { $0.kind == "song" && !$0.id.isEmpty }
                        if let first = songs.first {
                            Button {
                                playback.playYouTubeQueue(first, in: songs, endpoint: endpoint, queueTitle: section.title)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .foregroundStyle(MuzzaAccent.stored.contrastColor)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(MuzzaAccent.stored.effectiveColor)
                        }
                    }
                }
            }
            if homeExtraStyle != nil || !usesCompactSongGrid {
                let songs = mediaItems.filter { $0.kind == "song" }.reduce(into: [MuzzaLiveItem]()) { result, item in
                    if !result.contains(where: { $0.id == item.id }) { result.append(item) }
                }
                if !songs.isEmpty {
                    HStack {
                        Button(LocalizedStringKey(selectingSongs ? "Done" : "Select")) {
                            selectingSongs.toggle()
                            selectedSongIDs.removeAll()
                        }
                        if selectingSongs {
                            Button("Select all") { selectedSongIDs = Set(songs.map(\.id)) }
                            MuzzaBatchSongActions(
                                items: songs.filter { selectedSongIDs.contains($0.id) }, playback: playback
                            ) { selectedSongIDs.removeAll() }
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            if let homeExtraStyle {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(mediaItems, id: \.mediaIdentity) { item in
                            selectableCard(item) {
                                MuzzaHomeExtraCard(
                                    item: item,
                                    style: homeExtraStyle,
                                    playback: playback
                                ) {
                                    navigationDestination = MuzzaCollectionRoute(item: item)
                                }
                            }
                        }
                    }
                }
            } else if mediaItems.allSatisfy({ $0.kind == "genre" }) {
                if layout == .grid {
                    // Chunked rows instead of LazyVGrid: inside the collection page's
                    // LazyVStack, popping back from a pushed genre page could otherwise
                    // leave the grid collapsed to a single chip per section.
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(stride(from: 0, to: mediaItems.count, by: 2)), id: \.self) { start in
                            HStack(spacing: 8) {
                                ForEach(start..<min(start + 2, mediaItems.count), id: \.self) { index in
                                    let item = mediaItems[index]
                                    NavigationLink(value: MuzzaCollectionRoute(item: item)) {
                                        HStack(spacing: 0) {
                                            Rectangle()
                                                .fill(stripeColor(item.stripeColor))
                                                .frame(width: 4)
                                            Text(item.title)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.leading, 8)
                                                .padding(.trailing, 12)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48, alignment: .leading)
                                        .background(Color(.secondarySystemFill))
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                if mediaItems.count - start == 1 {
                                    Color.clear.frame(maxWidth: .infinity)
                                }
                            }
                        }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(Array(stride(from: 0, to: mediaItems.count, by: 4)), id: \.self) { start in
                                VStack(spacing: 8) {
                                    ForEach(start..<min(start + 4, mediaItems.count), id: \.self) { index in
                                        let item = mediaItems[index]
                                        NavigationLink(value: MuzzaCollectionRoute(item: item)) {
                                            HStack(spacing: 0) {
                                                Rectangle()
                                                    .fill(stripeColor(item.stripeColor))
                                                    .frame(width: 4)
                                                Text(item.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    .padding(.leading, 8)
                                                    .padding(.trailing, 12)
                                            }
                                            .frame(width: 180, height: 48)
                                            .background(Color(.secondarySystemFill))
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: 4 * 48 + 3 * 8)
                }
            } else if usesCompactSongGrid {
                MuzzaSongGrid(
                    items: mediaItems, playback: playback, queueTitle: section.title,
                    startsRadio: songGridStartsRadio
                )
            } else if layout == .grid {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    alignment: .leading,
                    spacing: 12
                ) {
                    ForEach(mediaItems, id: \.mediaIdentity) { item in
                        selectableCard(item) { mediaItemView(item) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if layout == .list {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(mediaItems, id: \.mediaIdentity) { item in
                        selectableCard(item) { mediaItemView(item) }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(mediaItems, id: \.mediaIdentity) { item in
                            selectableCard(item) { mediaItemView(item) }
                        }
                    }
                }
            }
        }
        .fullScreenCover(item: $navigationDestination) { destination in
            MuzzaCollectionScreenCover(route: destination, playback: playback)
        }
        .muzzaConfirmation(request: $confirmation)
        .onChange(of: mediaItems) { updated in
            selectedSongIDs.formIntersection(updated.filter { $0.kind == "song" }.map(\.id))
            if !updated.contains(where: { $0.kind == "song" }) { selectingSongs = false }
        }
    }

    @ViewBuilder
    private func selectableCard<Content: View>(_ item: MuzzaLiveItem, @ViewBuilder content: () -> Content) -> some View {
        if selectingSongs && item.kind == "song" {
            Button {
                if !selectedSongIDs.insert(item.id).inserted { selectedSongIDs.remove(item.id) }
            } label: {
                content()
                    .allowsHitTesting(false)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: selectedSongIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .shadow(radius: 3)
                            .padding(8)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(item.title))
            .accessibilityAddTraits(selectedSongIDs.contains(item.id) ? .isSelected : [])
        } else {
            content()
        }
    }

    private func playSong(_ item: MuzzaLiveItem) {
        if playback.current?.id == item.id {
            if playback.isPlaying { playback.pause() } else { playback.resume() }
        } else if (homeNavigation != nil || songGridStartsRadio) && !MuzzaLocalLibrary.isLocal(item) {
            playback.startRadio(item, endpoint: item.radioEndpoint)
        } else {
            playback.play(item, in: mediaItems, queueTitle: section.title)
        }
    }

    private var titleLabel: some View {
        HStack(spacing: 10) {
            if homeNavigation != nil, let source = section.moreItem, !source.thumbnail.isEmpty {
                MuzzaArtwork(
                    item: muzzaCollectionItem(
                        id: source.id, title: section.title, subtitle: "",
                        thumbnail: source.thumbnail, kind: "artist"
                    ),
                    size: 48
                )
            }
            Text(LocalizedStringKey(section.title)).font(.title2.bold())
        }
    }

    @ViewBuilder
    private var sectionTitle: some View {
        if let navigation = effectiveHomeNavigation {
            switch navigation {
            case .disabled:
                titleLabel
            case .library:
                if let onOpenLibrary {
                    Button(action: onOpenLibrary) {
                        titleLabel.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            case .route(let route):
                NavigationLink(value: route) {
                    titleLabel.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } else {
            titleLabel
        }
    }

    @ViewBuilder
    private func seeAll(for moreItem: MuzzaLiveItem) -> some View {
        if let navigation = effectiveHomeNavigation {
            switch navigation {
            case .disabled:
                EmptyView()
            case .library:
                if let onOpenLibrary {
                    Button(action: onOpenLibrary) { seeAllLabel }
                        .buttonStyle(.plain)
                }
            case .route(let route):
                NavigationLink(value: route) { seeAllLabel }
            }
        } else if moreItem.kind == "library", let onOpenLibrary {
            Button(action: onOpenLibrary) { seeAllLabel }
                .buttonStyle(.plain)
        } else {
            let browseTitle = ["browse", "genre", "moodAndGenres", "newReleases", "artistItems"]
                .contains(moreItem.kind) ? section.title : nil
            NavigationLink(value: MuzzaCollectionRoute(item: moreItem, title: browseTitle)) {
                seeAllLabel
            }
        }
    }

    private var seeAllLabel: some View {
        HStack(spacing: 5) {
            Text("See all")
            Image(systemName: "chevron.right")
        }
        .font(.subheadline.weight(.semibold))
    }

    private var isFromLibrarySection: Bool {
        let title = section.title.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return section.moreItem?.id.hasPrefix("MPLAUC") == true
            || section.moreItem?.kind == "library"
            || title == "from your library"
            || title == "is from your library"
    }

    @ViewBuilder
    private func mediaItemView(_ item: MuzzaLiveItem) -> some View {
        let isVideo = item.isVideoSong == true
        let isGrid = layout != .horizontal
        let cardItem = displayItem(
            item,
            fallbackArtistName: fallbackArtistName,
            showsReleaseYear: !isFromLibrarySection || showsAlbumReleaseYearForLibrarySection,
            isSimilar: isSimilar
        )
        let size: CGFloat = isGrid ? 160 : (isVideo ? 164 * 16 / 9 : 164)
        let aspectRatio = isGrid
            ? (layout == .list && isVideo ? 16.0 / 9.0 : mediaAspectRatio)
            : (mediaAspectRatio == 1 && isVideo ? 16.0 / 9.0 : mediaAspectRatio)
        let nowPlaying = playback.current?.id == item.id && playback.isPlaying
        if item.kind == "song" {
            Group {
                if !isVideo, let albumID = item.album?.id {
                    NavigationLink(value: MuzzaCollectionRoute(id: albumID, kind: "album")) {
                        MuzzaMediaCard(
                            item: cardItem, size: size, aspectRatio: aspectRatio, fillsWidth: isGrid,
                            isNowPlaying: nowPlaying,
                            onPlay: { playSong(item) }
                        )
                    }
                } else {
                    Button { playSong(item) } label: {
                        MuzzaMediaCard(
                            item: cardItem, size: size, aspectRatio: aspectRatio,
                            fillsWidth: isGrid, isNowPlaying: nowPlaying
                        )
                    }
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: isGrid ? .infinity : nil, alignment: .leading)
            .contextMenu {
                if !MuzzaLocalLibrary.isLocal(item) {
                    Button {
                        playback.startRadio(item)
                    } label: {
                        Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                Button {
                    playback.enqueue(item, playNext: true)
                } label: {
                    Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button {
                    playback.enqueue(item, playNext: false)
                } label: {
                    Label("Add to queue", systemImage: "text.badge.plus")
                }
                Button {
                    muzzaToggleLike(item, playback: playback, confirmation: $confirmation)
                } label: {
                    Label(
                        playback.isLiked(item) ? "Remove like" : "Like",
                        systemImage: playback.isLiked(item) ? "heart.slash" : "heart"
                    )
                }
                .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                if !MuzzaLocalLibrary.isLocal(item) {
                    if playback.isDownloaded(item) {
                        Button(role: .destructive) {
                            muzzaConfirmDownloadRemoval(item, playback: playback, confirmation: $confirmation)
                        } label: {
                            Label("Remove download", systemImage: "arrow.down.circle")
                        }
                    } else {
                        Button {
                            playback.download(item)
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }
                    }
                }
                if !playback.playlists.isEmpty {
                    MuzzaAddToPlaylistMenuButton(item: item, playback: playback)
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
        } else {
            NavigationLink(value: MuzzaCollectionRoute(item: item)) {
                MuzzaMediaCard(
                    item: cardItem,
                    size: size,
                    aspectRatio: aspectRatio,
                    fillsWidth: isGrid,
                    isNowPlaying: playback.isPlaying && muzzaIsCollectionActive(item, playback: playback),
                    onPlay: ["album", "playlist", "localPlaylist"].contains(item.kind)
                        ? { muzzaToggleCollectionPlayback(item, playback: playback) } : nil
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: isGrid ? .infinity : nil, alignment: .leading)
            .contextMenu {
                if ["album", "artist", "playlist"].contains(item.kind) {
                    MuzzaCollectionPlaybackActions(item: item, playback: playback)
                    Button { muzzaToggleSaved(item, playback: playback, confirmation: $confirmation) } label: {
                        Label(playback.isSaved(item) ? "Remove from library" : "Save",
                              systemImage: playback.isSaved(item) ? "bookmark.slash" : "bookmark")
                    }
                    .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                    if !playback.playlists.isEmpty {
                        MuzzaAddToPlaylistMenuButton(item: item, playback: playback)
                    }
                    // Album menus keep "Go to artist" generally, but not inside
                    // Similar sections and not on the artist screen itself.
                    let navigationTargets = muzzaNavigationTargets(for: item).filter { target in
                        !(item.kind == "album" && target.item.kind == "artist" && (isSimilar || hidesArtistNavigation))
                    }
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
    }
}

private func displayItem(
    _ item: MuzzaLiveItem,
    fallbackArtistName: String?,
    showsReleaseYear: Bool,
    isSimilar: Bool
) -> MuzzaLiveItem {
    guard item.kind == "album" else { return item }
    let releaseYear: String? = {
        guard showsReleaseYear else { return nil }
        if let releaseDate = item.releaseDate, !releaseDate.isEmpty {
            let year = releaseDate.range(of: #"\b(?:19|20)\d{2}\b"#, options: .regularExpression)
                .map { String(releaseDate[$0]) }
            return year ?? releaseDate
        }
        return item.year.map(String.init)
    }()
    if let releaseYear { return item.withSubtitle(releaseYear) }
    let subtitle = item.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if isSimilar, item.hasGenericSubtitle || subtitle.isEmpty {
        let artists = item.artists?.isEmpty == false ? item.artists : item.album?.artists
        let names = artists?.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []
        let fallback = subtitle.isEmpty ? "Album" : subtitle
        return item.withSubtitle(names.isEmpty ? fallback : names.joined(separator: ", "))
    }
    if item.hasGenericSubtitle, let fallbackArtistName, !fallbackArtistName.isEmpty {
        return item.withSubtitle(fallbackArtistName)
    }
    return item.hasGenericSubtitle ? item.withSubtitle("") : item
}

struct MuzzaCollectionPlaybackActions: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback

    var body: some View {
        Button {
            playback.playCollection(item)
        } label: {
            Label("Play", systemImage: "play.fill")
        }
            .disabled(playback.isLoadingCollection)
        Button {
            playback.playCollection(item, shuffled: true)
        } label: {
            Label("Shuffle", systemImage: "shuffle")
        }
            .disabled(playback.isLoadingCollection)
        Button {
            playback.playCollection(item, radio: true)
        } label: {
            Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
        }
            .disabled(playback.isLoadingCollection)
    }
}

struct MuzzaCollectionScreenCover: View {
    let route: MuzzaCollectionRoute
    @ObservedObject var playback: MuzzaPlayback
    @Environment(\.dismiss) private var dismissScreen
    @AppStorage("muzza.accentColor") private var accentColor = MuzzaAccent.coral.rawValue

    var body: some View {
        NavigationStack {
            MuzzaCollectionView(route: route, playback: playback)
                .navigationDestination(for: MuzzaCollectionRoute.self) {
                    MuzzaCollectionView(route: $0, playback: playback)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismissScreen()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close")
                    }
                }
                .toolbar(.visible, for: .navigationBar)
        }
        .tint(MuzzaAccent.selection(rawValue: accentColor).effectiveColor)
    }
}

struct MuzzaNavigationTarget: Identifiable {
    let item: MuzzaLiveItem
    let title: String
    let systemImage: String

    var id: String { "\(item.kind):\(item.id)" }
}

func muzzaNavigationTargets(for item: MuzzaLiveItem) -> [MuzzaNavigationTarget] {
    let artists = item.artists ?? []
    switch item.kind {
    case "song":
        var targets = item.album.map {
            [MuzzaNavigationTarget(
                item: muzzaCollectionItem(
                    id: $0.id, title: $0.title, subtitle: item.subtitle,
                    thumbnail: item.thumbnail, kind: "album"
                ),
                title: $0.title,
                systemImage: "square.stack"
            )]
        } ?? []
        if let artist = artists.first, let id = artist.id {
            targets.append(MuzzaNavigationTarget(
                item: muzzaCollectionItem(
                    id: id, title: artist.name, subtitle: "Artist",
                    thumbnail: artist.thumbnail ?? "", kind: "artist"
                ),
                title: "Go to \(artist.name)",
                systemImage: "person"
            ))
        }
        if let playlistId = item.playlistId {
            targets.append(MuzzaNavigationTarget(
                item: muzzaCollectionItem(
                    id: playlistId, title: item.playlistTitle ?? "Playlist",
                    subtitle: "", thumbnail: "", kind: "playlist"
                ),
                title: "Open playlist",
                systemImage: "music.note.list"
            ))
        }
        return targets
    case "album":
        if item.subtitle.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) != nil {
            return []
        }
        guard let artist = artists.first, let id = artist.id else { return [] }
        return [
            MuzzaNavigationTarget(
                item: muzzaCollectionItem(
                    id: id, title: artist.name, subtitle: "Artist",
                    thumbnail: artist.thumbnail ?? "", kind: "artist"
                ),
                title: "Go to \(artist.name)",
                systemImage: "person"
            )
        ]
    case "playlist":
        guard let creator = artists.first(where: { $0.id != nil }),
              let creatorId = creator.id,
              !creatorId.isEmpty else { return [] }
        return [MuzzaNavigationTarget(
            item: muzzaCollectionItem(
                id: creatorId, title: creator.name, subtitle: "Artist",
                thumbnail: creator.thumbnail ?? "", kind: "artist"
            ),
            title: "Go to playlist creator",
            systemImage: "person"
        )]
    default:
        return []
    }
}

private struct MuzzaHomeExtraCard: View {
    let item: MuzzaLiveItem
    let style: MuzzaMediaSectionView.HomeExtraStyle
    @ObservedObject var playback: MuzzaPlayback
    let open: () -> Void
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var navigationDestination: MuzzaCollectionRoute?
    @State private var confirmation: MuzzaConfirmationRequest?
    @State private var communityTracks: [MuzzaLiveItem] = []
    @State private var displayedCommunityRequest: CommunityRequest?
    @State private var completedCommunityRequest: CommunityRequest?
    @State private var communityRequestID = UUID()
    @State private var communityLoading = false
    @State private var communityError: String?
    @State private var communityRetry = 0

    private struct CommunityRequest: Hashable {
        let id: String
        let kind: String
        let params: String?
        let hideExplicit: Bool
        let accountScope: String?
    }

    private struct CommunityTaskID: Hashable {
        let request: CommunityRequest
        let retry: Int
    }

    private var width: CGFloat { style == .dailyDiscover ? 260 : 320 }
    private var communityRequest: CommunityRequest {
        CommunityRequest(
            id: item.id,
            kind: item.kind,
            params: item.params,
            hideExplicit: hideExplicit,
            accountScope: playback.accountScope
        )
    }

    private var dailySubtitle: String {
        let artists = item.artists?.map(\.name).joined(separator: ", ")
        guard let artists, !artists.isEmpty else { return item.subtitle }
        return artists
    }

    var body: some View {
        Group {
            switch style {
            case .dailyDiscover:
                ZStack(alignment: .topTrailing) {
                    Button(action: activate) {
                        dailyDiscoverCard
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        dailySongMenuActions
                    }
                    MuzzaSongActionMenu(item: item, playback: playback, confirmation: $confirmation) { destination in
                        navigationDestination = destination
                    }
                    .padding(12)
                }
            case .community:
                communityCard
            }
        }
        .frame(width: width)
        .fullScreenCover(item: $navigationDestination) { destination in
            MuzzaCollectionScreenCover(route: destination, playback: playback)
        }
        .muzzaConfirmation(request: $confirmation)
    }

    private var dailySongMenuActions: some View {
        MuzzaSongMenuActions(item: item, playback: playback, confirmation: $confirmation) { destination in
            navigationDestination = destination
        }
    }

    private var communityMenuActions: some View {
        Group {
            MuzzaCollectionPlaybackActions(item: item, playback: playback)
            Button { muzzaToggleSaved(item, playback: playback, confirmation: $confirmation) } label: {
                Label(
                    playback.isSaved(item) ? "Remove from library" : "Save",
                    systemImage: playback.isSaved(item) ? "bookmark.slash" : "bookmark"
                )
            }
            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
        }
    }

    private var dailyDiscoverCard: some View {
        ZStack(alignment: .bottomLeading) {
            MuzzaArtwork(item: item, size: width, aspectRatio: 0.9)
                .frame(width: width, height: 320)
                .overlay {
                    LinearGradient(
                        colors: [.black.opacity(0.12), .clear, .black.opacity(0.9)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.title3.bold())
                    .lineLimit(2)
                    .foregroundStyle(.white)
                Text(dailySubtitle)
                    .font(.subheadline)
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.8))
                if !item.subtitle.isEmpty, item.subtitle != dailySubtitle {
                    Text(item.subtitle)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(18)
        }
        .frame(height: 320)
    }

    private var communityCard: some View {
        let request = communityRequest
        return VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack(spacing: 14) {
                    MuzzaArtwork(item: item, size: 96)
                        .overlay {
                            if muzzaIsCollectionActive(item, playback: playback) && playback.isPlaying {
                                Image(systemName: "waveform")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .padding(7)
                                    .background(.black.opacity(0.7), in: Circle())
                                    .accessibilityHidden(true)
                            }
                        }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title)
                            .font(.headline.weight(.semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(item.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Label("Community playlist", systemImage: "person.2")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                communityMenuActions
            }
            communityTrackList
        }
        .padding(16)
        .frame(width: width, alignment: .leading)
        .frame(minHeight: 152, alignment: .topLeading)
        .background {
            Button(action: open) {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(.secondarySystemFill))
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
            .contextMenu {
                communityMenuActions
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .task(id: CommunityTaskID(request: request, retry: communityRetry)) {
            await loadCommunityTracks(for: request)
        }
    }

    @ViewBuilder
    private var communityTrackList: some View {
        let request = communityRequest
        if displayedCommunityRequest == request {
            ForEach(Array(communityTracks.prefix(3).enumerated()), id: \.offset) { index, song in
                MuzzaSongRow(
                    item: song,
                    playback: playback,
                    queue: communityTracks,
                    queueIndex: index,
                    queueTitle: item.title,
                    playbackPlaylistID: item.playlistId ?? item.id,
                    compact: false,
                    onPlay: {
                        if playback.current?.id == song.id {
                            if playback.isPlaying { playback.pause() } else { playback.resume() }
                        } else {
                            playback.startRadio(song, endpoint: song.radioEndpoint)
                        }
                    }
                )
                .id(song.id)
                .padding(.vertical, 4)
            }
            if let communityError {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Could not load music", systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.medium))
                    Text(communityError)
                        .font(.caption2)
                        .lineLimit(2)
                    Button("Try again") { communityRetry += 1 }
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            } else if communityLoading || completedCommunityRequest != request {
                if communityTracks.count < 3 {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
                }
            } else if communityTracks.isEmpty {
                Text("There are no items here yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
        }
    }

    @MainActor
    private func loadCommunityTracks(for request: CommunityRequest) async {
        guard !Task.isCancelled else { return }
        if displayedCommunityRequest == request, completedCommunityRequest == request { return }
        let requestID = UUID()
        communityRequestID = requestID
        if displayedCommunityRequest != request {
            communityTracks = []
            displayedCommunityRequest = request
            completedCommunityRequest = nil
        }
        communityError = nil
        communityLoading = true
        defer {
            if communityRequestID == requestID {
                communityLoading = false
            }
        }

        let route = MuzzaCollectionRoute(id: request.id, kind: request.kind, params: request.params)
        do {
            var response = try await MuzzaAPI.collection(route, hideExplicit: request.hideExplicit)
            guard !Task.isCancelled, communityRequestID == requestID else { return }
            var tracks = playableCommunityTracks(response.items, hideExplicit: request.hideExplicit)
            communityTracks = tracks

            if let cachedAt = response.cachedAt {
                let age = Date().timeIntervalSince1970 - Double(cachedAt)
                if age < 0 || age >= 24 * 60 * 60 {
                    response = try await MuzzaAPI.collection(
                        route, hideExplicit: request.hideExplicit, forceRemote: true
                    )
                    guard !Task.isCancelled, communityRequestID == requestID else { return }
                    tracks = playableCommunityTracks(response.items, hideExplicit: request.hideExplicit)
                    communityTracks = tracks
                }
            }

            var seenContinuations = Set<String>()
            while tracks.count < 3, let continuation = response.continuation {
                guard !continuation.isEmpty, seenContinuations.insert(continuation).inserted else {
                    throw MuzzaAPIError.requestFailed("YouTube returned an invalid continuation.")
                }
                response = try await MuzzaAPI.collection(
                    route, hideExplicit: request.hideExplicit, continuation: continuation
                )
                guard !Task.isCancelled, communityRequestID == requestID else { return }
                tracks += playableCommunityTracks(response.items, hideExplicit: request.hideExplicit)
                communityTracks = tracks
            }
            completedCommunityRequest = request
        } catch {
            guard !Task.isCancelled, communityRequestID == requestID else { return }
            communityError = error.localizedDescription
        }
    }

    private func playableCommunityTracks(_ items: [MuzzaLiveItem], hideExplicit: Bool) -> [MuzzaLiveItem] {
        items.filter {
            $0.kind == "song" && !$0.id.isEmpty && (!hideExplicit || !($0.explicit ?? false))
        }
    }

    private func activate() {
        if style == .dailyDiscover {
            playback.startRadio(item, endpoint: item.radioEndpoint)
        } else {
            open()
        }
    }
}

struct MuzzaMediaCard: View {
    let item: MuzzaLiveItem
    let size: CGFloat
    let aspectRatio: CGFloat
    var fillsWidth = false
    var isNowPlaying = false
    var onPlay: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            artwork
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.bold())
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !item.subtitle.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if item.explicit == true {
                            Image(systemName: "e.square.fill").accessibilityLabel("Explicit")
                        }
                        Text(item.subtitle)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
        .frame(width: fillsWidth ? nil : size, alignment: .leading)
    }

    @ViewBuilder
    private var artwork: some View {
        if fillsWidth {
            GeometryReader { geometry in
                artworkContent(size: geometry.size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .aspectRatio(aspectRatio, contentMode: .fit)
        } else {
            artworkContent(size: size)
        }
    }

    private var playBadge: some View {
        Image(systemName: isNowPlaying ? "waveform" : "play.fill")
            .font(.caption.bold()).foregroundStyle(.white)
            .frame(width: 32, height: 32).background(.black.opacity(0.65)).clipShape(Circle())
            .padding(6)
    }

    private func artworkContent(size: CGFloat) -> some View {
        MuzzaArtwork(item: item, size: size, aspectRatio: aspectRatio)
            .overlay(alignment: item.isVideoSong == true ? .center : .bottomTrailing) {
                if let onPlay {
                    Button(action: onPlay) { playBadge }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isNowPlaying ? "Pause" : "Play")
                } else if item.kind == "song" {
                    playBadge
                }
            }
    }
}

func muzzaCollectionItem(
    id: String, title: String, subtitle: String, thumbnail: String, kind: String
) -> MuzzaLiveItem {
    MuzzaLiveItem(
        id: id, title: title, subtitle: subtitle, thumbnail: thumbnail, kind: kind,
        params: nil, explicit: false, duration: nil, entryId: nil, downloadPath: nil,
        remoteLiked: nil
    )
}

struct MuzzaSongMenuActions: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback
    var playlist: MuzzaLiveItem? = nil
    var onPlaylistChange: (([MuzzaLiveItem]) -> Void)? = nil
    var onRemoveFromQueue: (() -> Void)? = nil
    @Binding var confirmation: MuzzaConfirmationRequest?
    let onNavigate: (MuzzaCollectionRoute) -> Void

    var body: some View {
        if !MuzzaLocalLibrary.isLocal(item) {
            Button {
                playback.startRadio(item)
            } label: {
                Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
            }
        }
        Button {
            playback.enqueue(item, playNext: true)
        } label: {
            Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            playback.enqueue(item, playNext: false)
        } label: {
            Label("Add to queue", systemImage: "text.badge.plus")
        }
        Button {
            muzzaToggleLike(item, playback: playback, confirmation: $confirmation)
        } label: {
            Label(
                playback.isLiked(item) ? "Remove like" : "Like",
                systemImage: playback.isLiked(item) ? "heart.slash" : "heart"
            )
        }
        .disabled(!playback.libraryLoaded || playback.isLibraryBusy)

        if item.kind == "song" {
            Button {
                muzzaToggleSongLibrary(item, playback: playback, confirmation: $confirmation)
            } label: {
                Label(
                    playback.isInLibrary(item) ? "Remove from library" : "Add to library",
                    systemImage: playback.isInLibrary(item) ? "bookmark.slash" : "bookmark"
                )
            }
            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
        }

        let navigationTargets = muzzaNavigationTargets(for: item)
        if !navigationTargets.isEmpty {
            Section("Navigate") {
                ForEach(navigationTargets) { target in
                    Button {
                        onNavigate(MuzzaCollectionRoute(item: target.item))
                    } label: {
                        Label(target.title, systemImage: target.systemImage)
                    }
                }
            }
        }

        if !playback.playlists.isEmpty {
            MuzzaAddToPlaylistMenuButton(item: item, playback: playback)
        }
        if !MuzzaLocalLibrary.isLocal(item) {
            if playback.isDownloaded(item) {
                Button(role: .destructive) {
                    muzzaConfirmDownloadRemoval(item, playback: playback, confirmation: $confirmation)
                } label: {
                    Label("Remove download", systemImage: "arrow.down.circle")
                }
                .disabled(playback.isLibraryBusy)
            } else {
                Button {
                    playback.download(item)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(!playback.libraryLoaded || playback.isLibraryBusy || playback.downloading.contains(item.id))
            }
        }
        if let playlist {
            Button(role: .destructive) {
                confirmation = MuzzaConfirmationRequest(
                    title: "Remove from playlist?", message: Text(item.title), confirmTitle: "Remove"
                ) {
                    Task {
                        do {
                            let updated = try await playback.remove(item, from: playlist)
                            onPlaylistChange?(updated)
                        } catch {
                            playback.message = error.localizedDescription
                        }
                    }
                }
            } label: {
                Label("Remove from playlist", systemImage: "minus.circle")
            }
            .disabled(playback.isLibraryBusy)
        }
        if let onRemoveFromQueue {
            Button(role: .destructive) {
                confirmation = MuzzaConfirmationRequest(
                    title: "Remove from queue?", message: Text(item.title), confirmTitle: "Remove",
                    action: onRemoveFromQueue
                )
            } label: {
                Label("Remove from queue", systemImage: "minus.circle")
            }
        }
    }
}

private struct MuzzaSongActionMenu: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback
    var playlist: MuzzaLiveItem? = nil
    var onPlaylistChange: (([MuzzaLiveItem]) -> Void)? = nil
    var onRemoveFromQueue: (() -> Void)? = nil
    @Binding var confirmation: MuzzaConfirmationRequest?
    let onNavigate: (MuzzaCollectionRoute) -> Void

    var body: some View {
        Menu {
            MuzzaSongMenuActions(
                item: item,
                playback: playback,
                playlist: playlist,
                onPlaylistChange: onPlaylistChange,
                onRemoveFromQueue: onRemoveFromQueue,
                confirmation: $confirmation,
                onNavigate: onNavigate
            )
        } label: {
            if playback.downloading.contains(item.id) {
                ProgressView().frame(width: 36, height: 44)
            } else {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(MuzzaAccent.stored.effectiveColor)
                    .frame(width: 38, height: 38)
                    .background(Color(.secondarySystemFill))
                    .clipShape(Circle())
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Song actions")
    }
}

private struct MuzzaQueueRemovalSwipe: ViewModifier {
    let action: (() -> Void)?
    let title: String
    @Binding var confirmation: MuzzaConfirmationRequest?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let action {
            content.swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    confirmation = MuzzaConfirmationRequest(
                        title: "Remove from queue?", message: Text(title), confirmTitle: "Remove",
                        action: action
                    )
                } label: {
                    Label("Remove from queue", systemImage: "minus.circle")
                }
                .tint(.red)
            }
        } else {
            content
        }
    }
}

struct MuzzaSongRow: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback
    let queue: [MuzzaLiveItem]
    var queueIndex: Int? = nil
    var usesCurrentQueue = false
    var queueTitle: String?
    var playbackPlaylistID: String? = nil
    var playlist: MuzzaLiveItem? = nil
    var onPlaylistChange: (([MuzzaLiveItem]) -> Void)? = nil
    var compact = false
    var subtitleOverride: String? = nil
    var onRemoveFromQueue: (() -> Void)? = nil
    var trackNumber: Int? = nil
    var onPlay: (() -> Void)? = nil
    @State private var duplicatePlaylist: MuzzaLiveItem?
    @State private var showDuplicate = false
    @State private var duplicateMessage = ""
    @State private var navigationDestination: MuzzaCollectionRoute?
    @State private var confirmation: MuzzaConfirmationRequest?

    private var isCurrent: Bool {
        guard playback.current?.id == item.id else { return false }
        if usesCurrentQueue, let queueIndex { return queueIndex == playback.queueIndex }
        return true
    }

    init(
        item: MuzzaLiveItem,
        playback: MuzzaPlayback,
        queue: [MuzzaLiveItem],
        queueIndex: Int? = nil,
        usesCurrentQueue: Bool = false,
        queueTitle: String? = nil,
        playbackPlaylistID: String? = nil,
        playlist: MuzzaLiveItem? = nil,
        onPlaylistChange: (([MuzzaLiveItem]) -> Void)? = nil,
        compact: Bool = false,
        subtitleOverride: String? = nil,
        onRemoveFromQueue: (() -> Void)? = nil,
        trackNumber: Int? = nil,
        onPlay: (() -> Void)? = nil
    ) {
        self.compact = compact
        self.subtitleOverride = subtitleOverride
        self.onRemoveFromQueue = onRemoveFromQueue
        self.trackNumber = trackNumber
        self.onPlay = onPlay
        self.item = item
        self.playback = playback
        self.queue = queue
        self.queueIndex = queueIndex
        self.usesCurrentQueue = usesCurrentQueue
        self.queueTitle = queueTitle
        self.playbackPlaylistID = playbackPlaylistID
        self.playlist = playlist
        self.onPlaylistChange = onPlaylistChange
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if let onPlay {
                    onPlay()
                } else if usesCurrentQueue, let queueIndex {
                    playback.playQueued(at: queueIndex)
                } else {
                    playback.play(
                        item, in: queue, startingAt: queueIndex,
                        queueTitle: queueTitle, playlistID: playbackPlaylistID
                    )
                }
            } label: {
                HStack(spacing: 12) {
                    leadingContent
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        HStack(spacing: 4) {
                            songBadges
                            Text(subtitleOverride ?? item.subtitle)
                                .lineLimit(1)
                            if let duration = item.duration, duration > 0 {
                                Text("• \(duration / 60):\(String(format: "%02d", duration % 60))")
                                    .fixedSize()
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isCurrent ? Text("Now playing") : Text(""))

            MuzzaSongActionMenu(
                item: item,
                playback: playback,
                playlist: playlist,
                onPlaylistChange: onPlaylistChange,
                onRemoveFromQueue: onRemoveFromQueue,
                confirmation: $confirmation
            ) { destination in
                navigationDestination = destination
            }
        }
        .contextMenu {
            songMenuActions
        }
        .modifier(MuzzaQueueRemovalSwipe(
            action: onRemoveFromQueue, title: item.title, confirmation: $confirmation
        ))
        .confirmationDialog(duplicateMessage, isPresented: $showDuplicate, titleVisibility: .visible) {
            if let target = duplicatePlaylist {
                Button("Add anyway") { add(to: target, allowDuplicate: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .fullScreenCover(item: $navigationDestination) { destination in
            MuzzaCollectionScreenCover(route: destination, playback: playback)
        }
        .muzzaConfirmation(request: $confirmation)
    }

    @ViewBuilder
    private var songBadges: some View {
        if item.explicit == true {
            Image(systemName: "e.square.fill").accessibilityLabel("Explicit")
        }
        if MuzzaLocalLibrary.isLocal(item) {
            Image(systemName: "iphone").accessibilityLabel("Local")
        }
        if playback.isLiked(item) {
            Image(systemName: "heart.fill").accessibilityLabel("Liked")
        }
        if playback.isInLibrary(item) {
            Image(systemName: "books.vertical.fill").accessibilityLabel("In library")
        }
        if playback.isDownloaded(item) {
            Image(systemName: "arrow.down.circle.fill").accessibilityLabel("Downloaded")
        } else if playback.cachedSongs.contains(where: { $0.id == item.id }) {
            Image(systemName: "internaldrive.fill").accessibilityLabel("Cached")
        }
    }

    @ViewBuilder
    private var leadingContent: some View {
        let size: CGFloat = compact ? 44 : 54
        if let trackNumber {
            Group {
                if isCurrent {
                    Image(systemName: playback.isPlaying ? "waveform" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MuzzaAccent.stored.effectiveColor)
                } else {
                    Text("\(trackNumber)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .accessibilityLabel(Text("\(trackNumber)"))
        } else {
            MuzzaArtwork(item: item, size: size, aspectRatio: 1)
                .overlay {
                    if isCurrent && playback.isPlaying {
                        Image(systemName: "waveform")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(7)
                            .background(.black.opacity(0.7), in: Circle())
                            .accessibilityHidden(true)
                    }
                }
        }
    }

    private var songMenuActions: some View {
        MuzzaSongMenuActions(
            item: item,
            playback: playback,
            playlist: playlist,
            onPlaylistChange: onPlaylistChange,
            onRemoveFromQueue: onRemoveFromQueue,
            confirmation: $confirmation
        ) { destination in
            navigationDestination = destination
        }
    }

    private func add(to playlist: MuzzaLiveItem, allowDuplicate: Bool) {
        Task {
            do {
                try await playback.add(item, to: playlist, allowDuplicate: allowDuplicate)
            } catch MuzzaAPIError.duplicateSong {
                duplicatePlaylist = playlist
                duplicateMessage = NSLocalizedString("This song is already in the playlist.", comment: "")
                showDuplicate = true
            } catch MuzzaAPIError.playlistDuplicateCheckUnavailable {
                duplicatePlaylist = playlist
                duplicateMessage = NSLocalizedString(
                    "Could not check the complete original playlist for duplicates. Add this song anyway?", comment: ""
                )
                showDuplicate = true
            } catch {
                playback.message = error.localizedDescription
            }
        }
    }

}

struct MuzzaErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Could not load music", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            Button("Try again", action: retry).buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 16)
    }
}

struct MuzzaEmptyView: View {
    let symbol: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
            Text(LocalizedStringKey(message)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 50)
    }
}


struct MuzzaRecentActivity: View {
    let items: [MuzzaLiveItem]
    let name: String
    @ObservedObject var playback: MuzzaPlayback

    private var greeting: LocalizedStringKey {
        switch Calendar.current.component(.hour, from: Date()) {
        case 6...11: return "Good morning"
        case 12...17: return "Good afternoon"
        case 18...23: return "Good evening"
        default: return "Good night"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting).font(.subheadline).foregroundStyle(.secondary)
                Text(name).font(.title2.bold()).lineLimit(1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(60), spacing: 8), count: 4), spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        NavigationLink(value: MuzzaCollectionRoute(item: item)) {
                            HStack(spacing: 10) {
                                MuzzaArtwork(item: item, size: 60)
                                Text(item.title).font(.footnote.bold()).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .frame(width: max(200, (UIScreen.main.bounds.width - 48) / 2), height: 60)
                            .background(Color(.secondarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
