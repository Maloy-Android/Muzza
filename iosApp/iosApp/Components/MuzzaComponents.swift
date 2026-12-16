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
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: MuzzaPlayback
    @State private var errorMessage: String?
    @State private var isAdding = false

    private var playlists: [MuzzaLiveItem] {
        playback.playlists.filter {
            $0.kind == "localPlaylist" ||
                ($0.kind == "playlist" && $0.isEditable == true && playback.canSyncPlaylists)
        }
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
                            add(to: playlist)
                        } label: {
                            HStack(spacing: 12) {
                                MuzzaArtwork(item: playlist, size: 48)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.title)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    if !playlist.subtitle.isEmpty && !playlist.hasGenericSubtitle {
                                        Text(playlist.subtitle)
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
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
                    Button("Cancel") { dismiss() }
                }
            }
            .overlay {
                if isAdding { ProgressView() }
            }
        }
    }

    private func add(to playlist: MuzzaLiveItem) {
        guard !isAdding else { return }
        isAdding = true
        errorMessage = nil
        Task {
            do {
                for item in playback.addToPlaylistItems {
                    try await playback.add(item, to: playlist, allowDuplicate: false)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isAdding = false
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
    @State private var page = 0
    @State private var isRandomizing = false
    @State private var randomRoute: MuzzaCollectionRoute?
    private let columns = 3
    private let rows = 3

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
    }

    @ViewBuilder
    private func tile(_ item: MuzzaLiveItem, side: CGFloat) -> some View {
        let active = playback.current?.id == item.id
            || muzzaIsCollectionActive(item, playback: playback)
        if item.kind == "song" {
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
            Button { playback.toggleLike(item) } label: {
                Label(playback.isLiked(item) ? "Remove like" : "Like",
                      systemImage: playback.isLiked(item) ? "heart.slash" : "heart")
            }
            .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
            if !MuzzaLocalLibrary.isLocal(item) {
                Button {
                    if playback.isDownloaded(item) { Task { _ = await playback.removeDownload(item) } }
                    else { playback.download(item) }
                } label: {
                    Label(playback.isDownloaded(item) ? "Remove download" : "Download", systemImage: "arrow.down.circle")
                }
            }
            if playback.playlists.contains(where: {
                $0.kind == "localPlaylist" ||
                    ($0.kind == "playlist" && $0.isEditable == true && playback.canSyncPlaylists)
            }) {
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
        .accessibilityLabel("Random")
    }

    private func play(_ item: MuzzaLiveItem) {
        if playback.current?.id == item.id {
            if playback.isPlaying { playback.pause() } else { playback.resume() }
        } else {
            playback.play(item, in: [item], queueTitle: item.title)
        }
    }

    private func randomize() {
        guard !isRandomizing else { return }
        isRandomizing = true
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            defer { isRandomizing = false }
            let songs = items.filter { $0.kind == "song" && $0.isVideoSong != true }
            let others = items.filter { $0.kind != "song" }
            let fromSongs = !songs.isEmpty && (others.isEmpty || Double.random(in: 0..<1) < 0.8)
            guard let pick = (fromSongs ? songs : (others.isEmpty ? items : others)).randomElement() else { return }
            if pick.kind == "song" { play(pick) } else { randomRoute = MuzzaCollectionRoute(item: pick) }
        }
    }
}

// Compact 4-row horizontally paged song list used by the library and artist screens.
struct MuzzaSongGrid: View {
    let items: [MuzzaLiveItem]
    @ObservedObject var playback: MuzzaPlayback
    let queueTitle: String?

    var body: some View {
        let columns = stride(from: 0, to: items.count, by: 4).map { Array(items[$0..<min($0 + 4, items.count)]) }
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(Array(columns.enumerated()), id: \.offset) { columnIndex, column in
                    VStack(spacing: 0) {
                        ForEach(Array(column.enumerated()), id: \.element.id) { offset, item in
                            MuzzaSongRow(
                                item: item, playback: playback, queue: items,
                                queueIndex: columnIndex * 4 + offset, queueTitle: queueTitle,
                                compact: true
                            )
                            .padding(.vertical, 4)
                        }
                    }
                    .frame(width: UIScreen.main.bounds.width - 72)
                }
            }
        }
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

struct MuzzaArtwork: View {
    let item: MuzzaLiveItem
    let size: CGFloat
    var aspectRatio: CGFloat = 1
    @State private var modelImage: UIImage?
    @State private var isLoadingImage = false
    private static let imageCache = NSCache<NSURL, UIImage>()

    var body: some View {
        Group {
            if let modelImage {
                Image(uiImage: modelImage).resizable().scaledToFill()
            } else if isLoadingImage {
                placeholder.muzzaShimmer()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size / max(aspectRatio, 0.1))
        .modifier(MuzzaArtworkClip(kind: item.kind, size: size))
        .task(id: item.thumbnail) {
            modelImage = nil
            isLoadingImage = false
            var rawURL = item.thumbnail.hasPrefix("//") ? "https:\(item.thumbnail)" : item.thumbnail
            if item.kind == "artist" || item.kind == "artistBanner" {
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
                await loadImage(from: url, cacheKey: key)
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

    private func loadImage(from url: URL, cacheKey: NSURL) async {
        do {
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            request.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw MuzzaAPIError.requestFailed("The artwork image could not be loaded.")
            }
            guard !Task.isCancelled, let image = UIImage(data: data) else { return }
            Self.imageCache.setObject(image, forKey: cacheKey)
            Self.writeDisk(data, for: url)
            modelImage = image
        } catch {
            if !Task.isCancelled { modelImage = nil }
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
    @AppStorage("muzza.accentColor") private var accentRaw = MuzzaAccent.coral.rawValue

    private var accent: Color { MuzzaAccent.selection(rawValue: accentRaw).effectiveColor }

    init(playback: MuzzaPlayback) {
        _playback = ObservedObject(wrappedValue: playback)
        _timeline = ObservedObject(wrappedValue: playback.progress)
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
                        .fill(Color.secondary.opacity(0.24))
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
            .foregroundStyle(.secondary)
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
    var layout: Layout = .horizontal
    var mediaAspectRatio: CGFloat = 1
    var showsTitle = true
    var showsSeeAll = true
    var hidesArtistNavigation = false
    var usesSongGrid = false
    var isSimilar = false
    var homeExtraStyle: HomeExtraStyle? = nil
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
            } else if (showsTitle && !section.title.isEmpty) || (showsSeeAll && section.moreItem != nil) {
                HStack {
                    if showsTitle && !section.title.isEmpty {
                        Text(LocalizedStringKey(section.title)).font(.title2.bold())
                    }
                    Spacer()
                    if showsSeeAll, let moreItem = section.moreItem {
                        if moreItem.kind == "library", let onOpenLibrary {
                            Button(action: onOpenLibrary) {
                                seeAllLabel
                            }
                            .buttonStyle(.plain)
                        } else {
                            let browseTitle = ["browse", "genre", "moodAndGenres", "newReleases", "artistItems"]
                                .contains(moreItem.kind) ? section.title : nil
                            NavigationLink(value: MuzzaCollectionRoute(item: moreItem, title: browseTitle)) {
                                seeAllLabel
                            }
                        }
                    }
                }
            }
            if let homeExtraStyle {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(section.items) { item in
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
            } else if section.items.allSatisfy({ $0.kind == "genre" }) {
                if layout == .grid {
                    // Chunked rows instead of LazyVGrid: inside the collection page's
                    // LazyVStack, popping back from a pushed genre page could otherwise
                    // leave the grid collapsed to a single chip per section.
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(stride(from: 0, to: section.items.count, by: 2)), id: \.self) { start in
                            HStack(spacing: 8) {
                                ForEach(start..<min(start + 2, section.items.count), id: \.self) { index in
                                    let item = section.items[index]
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
                                if section.items.count - start == 1 {
                                    Color.clear.frame(maxWidth: .infinity)
                                }
                            }
                        }
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 8) {
                            ForEach(Array(stride(from: 0, to: section.items.count, by: 4)), id: \.self) { start in
                                VStack(spacing: 8) {
                                    ForEach(start..<min(start + 4, section.items.count), id: \.self) { index in
                                        let item = section.items[index]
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
            } else if usesSongGrid && layout == .horizontal
                        && section.items.allSatisfy({ $0.kind == "song" && $0.isVideoSong != true })
                        && !(section.moreItem?.id.hasPrefix("MPLAUC") ?? false) {
                MuzzaSongGrid(items: section.items, playback: playback, queueTitle: section.title)
            } else if layout == .grid {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    alignment: .leading,
                    spacing: 12
                ) {
                    ForEach(section.items) { item in
                        mediaItemView(item)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if layout == .list {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(section.items) { item in
                        mediaItemView(item).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(section.items) { item in mediaItemView(item) }
                    }
                }
            }
        }
        .fullScreenCover(item: $navigationDestination) { destination in
            MuzzaCollectionScreenCover(route: destination, playback: playback)
        }
    }

    private func playSong(_ item: MuzzaLiveItem) {
        if playback.current?.id == item.id {
            if playback.isPlaying { playback.pause() } else { playback.resume() }
        } else {
            playback.play(item, in: section.items, queueTitle: section.title)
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
            showsReleaseYear: !isFromLibrarySection || showsAlbumReleaseYearForLibrarySection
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
                    playback.toggleLike(item)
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
                            Task { _ = await playback.removeDownload(item) }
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
                if playback.playlists.contains(where: {
                    $0.kind == "localPlaylist" ||
                        ($0.kind == "playlist" && $0.isEditable == true && playback.canSyncPlaylists)
                }) {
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
                    Button { playback.toggleSaved(item) } label: {
                        Label(playback.isSaved(item) ? "Remove from library" : "Save",
                              systemImage: playback.isSaved(item) ? "bookmark.slash" : "bookmark")
                    }
                    .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                    if playback.playlists.contains(where: {
                        $0.kind == "localPlaylist" ||
                            ($0.kind == "playlist" && $0.isEditable == true && playback.canSyncPlaylists)
                    }) {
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
    showsReleaseYear: Bool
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
    @Environment(\.dismiss) private var dismiss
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
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close")
                    }
                }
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

    private var width: CGFloat { style == .dailyDiscover ? 260 : 320 }
    private var dailySubtitle: String {
        let artists = item.artists?.map(\.name).joined(separator: ", ")
        guard let artists, !artists.isEmpty else { return item.subtitle }
        return artists
    }

    var body: some View {
        Button(action: activate) {
            Group {
                switch style {
                case .dailyDiscover:
                    dailyDiscoverCard
                case .community:
                    communityCard
                }
            }
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            MuzzaAddToPlaylistMenuButton(item: item, playback: playback)
            Button { playback.enqueue(item, playNext: false) } label: {
                Label("Add to queue", systemImage: "text.badge.plus")
            }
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
        HStack(spacing: 14) {
            MuzzaArtwork(item: item, size: 96)
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
        .padding(16)
        .frame(height: 152)
        .background(Color(.secondarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func activate() {
        if style == .dailyDiscover {
            playback.play(item, in: [item], startingAt: 0, queueTitle: item.title)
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
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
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
    id: String, title: String, subtitle: String, thumbnail: String, kind: String,
    radioEndpoint: MuzzaRadioEndpoint? = nil
) -> MuzzaLiveItem {
    MuzzaLiveItem(
        id: id, title: title, subtitle: subtitle, thumbnail: thumbnail, kind: kind,
        params: nil, explicit: false, duration: nil, entryId: nil, downloadPath: nil,
        remoteLiked: nil, radioEndpoint: radioEndpoint
    )
}

struct MuzzaSongRow: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback
    let queue: [MuzzaLiveItem]
    var queueIndex: Int? = nil
    var usesCurrentQueue = false
    var queueTitle: String?
    var playlist: MuzzaLiveItem? = nil
    var onPlaylistChange: (([MuzzaLiveItem]) -> Void)? = nil
    var compact = false
    var subtitleOverride: String? = nil
    @State private var duplicatePlaylist: MuzzaLiveItem?
    @State private var showDuplicate = false
    @State private var navigationDestination: MuzzaCollectionRoute?

    private var navigationTargets: [MuzzaNavigationTarget] {
        muzzaNavigationTargets(for: item)
    }

    init(
        item: MuzzaLiveItem,
        playback: MuzzaPlayback,
        queue: [MuzzaLiveItem],
        queueIndex: Int? = nil,
        usesCurrentQueue: Bool = false,
        queueTitle: String? = nil,
        playlist: MuzzaLiveItem? = nil,
        onPlaylistChange: (([MuzzaLiveItem]) -> Void)? = nil,
        compact: Bool = false,
        subtitleOverride: String? = nil
    ) {
        self.compact = compact
        self.subtitleOverride = subtitleOverride
        self.item = item
        self.playback = playback
        self.queue = queue
        self.queueIndex = queueIndex
        self.usesCurrentQueue = usesCurrentQueue
        self.queueTitle = queueTitle
        self.playlist = playlist
        self.onPlaylistChange = onPlaylistChange
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if usesCurrentQueue, let queueIndex {
                    playback.playQueued(at: queueIndex)
                } else {
                    playback.play(item, in: queue, startingAt: queueIndex, queueTitle: queueTitle)
                }
            } label: {
                HStack(spacing: 12) {
                    MuzzaArtwork(
                        item: item,
                        size: compact ? 44 : 54,
                        aspectRatio: 1
                    )
                        .overlay {
                            if playback.current?.id == item.id && playback.isPlaying {
                                Image(systemName: "waveform")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                                    .padding(7)
                                    .background(.black.opacity(0.7), in: Circle())
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(subtitleOverride ?? item.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                songMenuActions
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
        .contextMenu {
            songMenuActions
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                playback.enqueue(item, playNext: false)
            } label: {
                Label("Queue", systemImage: "text.badge.plus")
            }
            .tint(.accentColor)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                playback.enqueue(item, playNext: true)
            } label: {
                Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .tint(.accentColor)
        }
        .confirmationDialog("This song is already in the playlist.", isPresented: $showDuplicate, titleVisibility: .visible) {
            if let target = duplicatePlaylist {
                Button("Add anyway") { add(to: target, allowDuplicate: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .fullScreenCover(item: $navigationDestination) { destination in
            MuzzaCollectionScreenCover(route: destination, playback: playback)
        }
    }

    @ViewBuilder
    private var songMenuActions: some View {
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
            playback.toggleLike(item)
        } label: {
            Label(
                playback.isLiked(item) ? "Remove like" : "Like",
                systemImage: playback.isLiked(item) ? "heart.slash" : "heart"
            )
        }
        .disabled(!playback.libraryLoaded || playback.isLibraryBusy)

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

        if playback.playlists.contains(where: {
            $0.kind == "localPlaylist" ||
                ($0.kind == "playlist" && $0.isEditable == true && playback.canSyncPlaylists)
        }) {
            MuzzaAddToPlaylistMenuButton(item: item, playback: playback)
        }
        if !MuzzaLocalLibrary.isLocal(item) {
            if playback.isDownloaded(item) {
                Button(role: .destructive) {
                    Task { _ = await playback.removeDownload(item) }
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
                Task {
                    do {
                        let updated = try await playback.remove(item, from: playlist)
                        onPlaylistChange?(updated)
                    } catch {
                        playback.message = error.localizedDescription
                    }
                }
            } label: {
                Label("Remove from playlist", systemImage: "minus.circle")
            }
            .disabled(playback.isLibraryBusy)
        }
    }

    private func add(to playlist: MuzzaLiveItem, allowDuplicate: Bool) {
        Task {
            do {
                try await playback.add(item, to: playlist, allowDuplicate: allowDuplicate)
            } catch MuzzaAPIError.duplicateSong {
                duplicatePlaylist = playlist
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
