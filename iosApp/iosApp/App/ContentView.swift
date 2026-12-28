import Foundation
import SwiftUI
import UIKit

private struct MuzzaBottomOverlayMetrics: Equatable {
    var tabBarHeight: CGFloat = 0
    var miniPlayerHeight: CGFloat = 0
}

private struct MuzzaBottomOverlayMetricsKey: PreferenceKey {
    static var defaultValue = MuzzaBottomOverlayMetrics()

    static func reduce(value: inout MuzzaBottomOverlayMetrics, nextValue: () -> MuzzaBottomOverlayMetrics) {
        let next = nextValue()
        if next.tabBarHeight > 0 { value.tabBarHeight = next.tabBarHeight }
        if next.miniPlayerHeight > 0 { value.miniPlayerHeight = next.miniPlayerHeight }
    }
}

enum MuzzaAccent: String, CaseIterable {
    case coral, blue, green, purple, orange, pink
    case adaptive = "default"

    var title: LocalizedStringKey { LocalizedStringKey(rawValue.capitalized) }

    var color: Color {
        switch self {
        case .coral: return Color(red: 237.0 / 255, green: 85.0 / 255, blue: 100.0 / 255)
        case .blue: return .blue
        case .green: return .green
        case .purple: return .purple
        case .orange: return .orange
        case .pink: return .pink
        case .adaptive: return Color(uiColor: .label)
        }
    }

    var effectiveColor: Color {
        return color
    }

    var contrastColor: Color {
        if self == .adaptive {
            return Color(uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark ? .black : .white
            })
        }

        let rgb: (Double, Double, Double)
        switch self {
        case .coral: rgb = (237.0 / 255, 85.0 / 255, 100.0 / 255)
        case .blue: rgb = (0, 0.478, 1)
        case .green: rgb = (0.204, 0.780, 0.349)
        case .purple: rgb = (0.686, 0.322, 0.871)
        case .orange: rgb = (1, 0.584, 0)
        case .pink: rgb = (1, 0.176, 0.333)
        case .adaptive: return .white
        }
        func linear(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
        return luminance > 0.179 ? .black : .white
    }

    static func selection(rawValue: String) -> MuzzaAccent {
        if rawValue == "white" || rawValue == "black" {
            UserDefaults.standard.set(adaptive.rawValue, forKey: "muzza.accentColor")
            return .adaptive
        }
        return MuzzaAccent(rawValue: rawValue) ?? .coral
    }
}

extension MuzzaAccent {
    // Sheets/covers do not reliably inherit the root tint, so presented screens
    // apply the stored accent explicitly at their root.
    static var stored: MuzzaAccent {
        selection(rawValue: UserDefaults.standard.string(forKey: "muzza.accentColor") ?? "")
    }
}

extension View {
    func muzzaTint() -> some View {
        tint(MuzzaAccent.stored.effectiveColor)
    }
}

enum MuzzaThemePreference {
    static var initialValue: String {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: "muzza.themeMode"),
           ["system", "dark", "light"].contains(stored) {
            return stored
        }
        let migrated: String
        if let legacyDark = defaults.object(forKey: "muzza.darkTheme") as? Bool {
            migrated = legacyDark ? "dark" : "light"
        } else {
            migrated = "system"
        }
        defaults.set(migrated, forKey: "muzza.themeMode")
        return migrated
    }
}

enum MuzzaCacheSettings {
    static func apply() {
        let defaults = UserDefaults.standard
        let memoryMB = min(max(defaults.object(forKey: "muzza.cacheMemoryMB") as? Int ?? 16, 0), 64)
        let diskMB = min(max(defaults.object(forKey: "muzza.cacheDiskMB") as? Int ?? 100, 0), 500)
        URLCache.shared = URLCache(
            memoryCapacity: max(0, memoryMB) * 1_024 * 1_024,
            diskCapacity: max(0, diskMB) * 1_024 * 1_024,
            diskPath: "muzza-url-cache"
        )
    }
}

struct ContentView: View {
    @State private var selectedTab = 0
    @State private var bottomOverlayInset: CGFloat = 0
    @State private var showSearch = false
    @State private var searchInitialQuery = ""
    @State private var showSettings = false
    @State private var showPlayer = false
    @StateObject private var playback = MuzzaPlayback()
    @StateObject private var account = MuzzaAccount()
    @AppStorage("muzza.themeMode") private var themeMode = MuzzaThemePreference.initialValue
    @AppStorage("muzza.accentColor") private var accentColor = MuzzaAccent.coral.rawValue

    private var accentTint: Color {
        MuzzaAccent.selection(rawValue: accentColor).effectiveColor
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                MuzzaHomeView(
                    playback: playback,
                    account: account,
                    selectedTab: $selectedTab,
                    showSearch: $showSearch,
                    searchInitialQuery: $searchInitialQuery,
                    showSettings: $showSettings
                )
                    .opacity(selectedTab == 0 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 0)
                    .accessibilityHidden(selectedTab != 0)
                MuzzaExploreView(
                    playback: playback, account: account, isActive: selectedTab == 1,
                    showSearch: $showSearch, showSettings: $showSettings
                )
                    .opacity(selectedTab == 1 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 1)
                    .accessibilityHidden(selectedTab != 1)
                MuzzaLibraryView(playback: playback, account: account, showSearch: $showSearch, showSettings: $showSettings)
                    .opacity(selectedTab == 2 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 2)
                    .accessibilityHidden(selectedTab != 2)
            }
            VStack(spacing: 6) {
                if playback.current != nil {
                    MuzzaMiniPlayer(playback: playback) {
                        showPlayer = true
                    }
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: MuzzaBottomOverlayMetricsKey.self,
                                    value: MuzzaBottomOverlayMetrics(miniPlayerHeight: geometry.size.height)
                                )
                            }
                        }
                        .padding(.horizontal, 4)
                }
                MuzzaBottomNavigation(selectedTab: $selectedTab) {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
                    )
                }
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: MuzzaBottomOverlayMetricsKey.self,
                                value: MuzzaBottomOverlayMetrics(tabBarHeight: geometry.size.height)
                            )
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .onPreferenceChange(MuzzaBottomOverlayMetricsKey.self) { metrics in
            let inset = metrics.tabBarHeight + (metrics.miniPlayerHeight > 0 ? metrics.miniPlayerHeight + 6 : 0)
            if bottomOverlayInset != inset { bottomOverlayInset = inset }
        }
        .environment(\.muzzaBottomOverlayInset, bottomOverlayInset)
        .tint(accentTint)
        .preferredColorScheme(themeMode == "dark" ? .dark : (themeMode == "light" ? .light : nil))
        .onAppear {
            MuzzaCacheSettings.apply()
            MuzzaListenTogether.shared.attach(playback)
            MuzzaDiscord.shared.attach(playback)
        }
        .fullScreenCover(isPresented: $showSearch) {
            MuzzaSearchView(playback: playback, initialQuery: searchInitialQuery).tint(accentTint)
        }
        .fullScreenCover(isPresented: $showSettings) { MuzzaSettingsView(playback: playback, account: account).tint(accentTint) }
        .fullScreenCover(isPresented: $showPlayer) {
            MuzzaPlayerView(playback: playback).tint(accentTint)
        }
        .fullScreenCover(isPresented: $playback.showAddToPlaylistDialog, onDismiss: {
            playback.dismissAddToPlaylistDialog()
        }) {
            MuzzaAddToPlaylistDialog(playback: playback).muzzaTint()
        }
        .onChange(of: account.revision) { _ in
            playback.accountDidChange(isSignedIn: account.profile != nil, cacheScope: account.cacheScope)
            Task { await playback.refreshLibrary() }
        }
        .alert("Muzza", isPresented: Binding(
            get: { playback.message != nil },
            set: { if !$0 { playback.message = nil } }
        )) {
            Button("OK", role: .cancel) { playback.message = nil }
        } message: {
            Text(NSLocalizedString(playback.message ?? "", comment: ""))
        }
    }

    private struct MuzzaBottomNavigation: View {
        @Binding var selectedTab: Int
        let onSelect: () -> Void
        @AppStorage("muzza.accentColor") private var accentRaw = MuzzaAccent.coral.rawValue

        private var accent: Color { MuzzaAccent.selection(rawValue: accentRaw).effectiveColor }

        private enum Tab: Int, CaseIterable, Identifiable {
            case home
            case explore
            case library

            var id: Int { rawValue }

            var title: String {
                switch self {
                case .home: return "Home"
                case .explore: return "Explore"
                case .library: return "Library"
                }
            }

            var icon: String {
                switch self {
                case .home: return "house.fill"
                case .explore: return "safari.fill"
                case .library: return "music.note.list"
                }
            }
        }

        var body: some View {
            HStack(spacing: 8) {
                ForEach(Tab.allCases) { tab in
                    let selected = selectedTab == tab.rawValue
                    Button {
                        onSelect()
                        selectedTab = tab.rawValue
                    } label: {
                        VStack(spacing: 3) {
                            ZStack {
                                if selected {
                                    Capsule()
                                        .fill(accent.opacity(0.16))
                                        .frame(width: 64, height: 30)
                                }
                                Image(systemName: tab.icon)
                                    .font(.system(size: 17, weight: .semibold))
                            }
                            .frame(height: 30)
                            Text(tab.title)
                                .font(.caption2.weight(selected ? .bold : .semibold))
                        }
                        .foregroundStyle(selected ? accent : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 6)
            .background(.regularMaterial, ignoresSafeAreaEdges: .bottom)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

private struct MuzzaSimilarCache: Codable {
    let signature: String
    let sections: [MuzzaLiveSection]
}

private struct MuzzaHomeView: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @Binding var selectedTab: Int
    @Binding var showSearch: Bool
    @Binding var searchInitialQuery: String
    @Binding var showSettings: Bool
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var sections: [MuzzaLiveSection] = []
    @State private var chips: [MuzzaHomeChip] = []
    @State private var recentActivity: [MuzzaLiveItem] = []
    @State private var similar: [MuzzaLiveSection] = []
    @State private var similarError: String?
    @State private var speedDialItems: [MuzzaLiveItem] = []
    @State private var quickPicksItems: [MuzzaLiveItem] = []
    @State private var forgottenFavoritesItems: [MuzzaLiveItem] = []
    @State private var dailyDiscoverItems: [MuzzaLiveItem] = []
    @State private var communityPlaylistItems: [MuzzaLiveItem] = []
    @State private var selectedParams: String?
    @State private var continuation: String?
    @State private var loadedContinuations = Set<String>()
    @State private var isLoadingMore = false
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var pageError: String?
    @State private var requestID = UUID()
    @State private var loadedParams: String?
    @State private var loadedExplicit: Bool?
    @State private var loadedAccountScope: String?
    @State private var showSongRecognition = false
    @State private var recognitionButtonVisible = true
    @State private var isRandomizing = false
    @State private var randomRoute: MuzzaCollectionRoute?
    @Environment(\.muzzaBottomOverlayInset) private var bottomOverlayInset

    init(
        playback: MuzzaPlayback,
        account: MuzzaAccount,
        selectedTab: Binding<Int>,
        showSearch: Binding<Bool>,
        searchInitialQuery: Binding<String>,
        showSettings: Binding<Bool>
    ) {
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
        _selectedTab = selectedTab
        _showSearch = showSearch
        _searchInitialQuery = searchInitialQuery
        _showSettings = showSettings
    }

    private var visibleSimilarSections: [MuzzaLiveSection] {
        let feedKeys = Set(sections.map(\.stableIdentity))
        let feedItemKeys = Set(sections.flatMap(\.items).map { "\($0.kind):\($0.id)" })
        let uniqueSimilar = mergeHomeSections([], similar)
        return uniqueSimilar.compactMap { section in
            if feedKeys.contains(section.stableIdentity) { return nil }
            let items = section.items.filter { !feedItemKeys.contains("\($0.kind):\($0.id)") }
            guard !items.isEmpty else { return nil }
            return MuzzaLiveSection(
                title: section.title,
                items: items,
                moreItem: section.moreItem,
                sourceKey: section.sourceKey,
                watchEndpoint: section.watchEndpoint
            )
        }
    }

    private var localRecommendationScope: String {
        account.cacheScope ?? playback.accountScope ?? "local"
    }

    private var localRecommendationCacheKey: String {
        "muzza.similar.\(localRecommendationScope).\(hideExplicit)"
    }

    private var localRecommendationRefreshKey: String {
        "\(localRecommendationScope)|\(hideExplicit)|\(playback.libraryLoaded)|" +
            "\(playback.libraryChangeToken)|\(playback.listeningHistoryVersion)"
    }

    private var localRecommendationSignature: String {
        func field(_ value: String) -> String { "\(value.utf8.count):\(value)" }

        func itemSignature(_ item: MuzzaLiveItem) -> String {
            let artists = (item.artists ?? []).map { $0.id ?? $0.name }.sorted()
            let fields = [
                item.id,
                item.title,
                item.subtitle,
                item.thumbnail,
                item.album?.id ?? "",
                item.explicit == true ? "1" : "0",
            ] + artists
            return fields.map(field).joined()
        }

        var fields = [
            localRecommendationScope,
            hideExplicit ? "1" : "0",
            String(playback.libraryChangeToken),
            String(playback.listeningHistoryVersion),
        ]
        fields += playback.librarySongs.sorted { $0.id < $1.id }.map { "L" + field(itemSignature($0)) }
        fields += playback.liked.sorted { $0.id < $1.id }.map { "K" + field(itemSignature($0)) }
        fields += playback.recent.map {
            "H" + field(itemSignature($0)) + field($0.playedAt ?? "")
        }
        return fields.map(field).joined()
    }

    private var visibleDailyDiscoverItems: [MuzzaLiveItem] {
        itemsNotInHomeFeed(dailyDiscoverItems)
    }

    private var visibleCommunityPlaylistItems: [MuzzaLiveItem] {
        itemsNotInHomeFeed(communityPlaylistItems)
    }

    private func itemsNotInHomeFeed(_ items: [MuzzaLiveItem]) -> [MuzzaLiveItem] {
        let feedItemKeys = Set(sections.flatMap(\.items).map { "\($0.kind):\($0.id)" })
        return items.filter { !feedItemKeys.contains("\($0.kind):\($0.id)") }
    }

    private func homeNavigation(for section: MuzzaLiveSection) -> MuzzaMediaSectionView.HomeNavigation {
        guard let endpoint = section.moreItem else { return .disabled }
        let id = endpoint.id
        let params = endpoint.params
        if !id.isEmpty && endpoint.kind == "artist" {
            return .route(MuzzaCollectionRoute(id: id, kind: "artist"))
        }
        if params != nil {
            if id.hasPrefix("FEmusic_new_releases") {
                return .route(MuzzaCollectionRoute(
                    id: id, kind: "newReleases", params: params,
                    title: NSLocalizedString("New releases", comment: "")
                ))
            }
            if id.hasPrefix("FEmusic_library") { return .library }
            if ["FEmusic_mixed_for_you", "FEmusic_charts", "FEmusic_listen_again"]
                .contains(where: { id.hasPrefix($0) }) {
                return .route(MuzzaCollectionRoute(
                    id: id, kind: "browse", params: params, title: section.title
                ))
            }
            if !section.items.isEmpty && section.items.allSatisfy({
                $0.kind == "playlist" && $0.id.hasPrefix("RDCLAK5")
            }) {
                return .route(moodAndGenresRoute)
            }
        }
        return .route(MuzzaCollectionRoute(id: id, kind: "youtubeBrowse", params: params))
    }

    private var moodAndGenresRoute: MuzzaCollectionRoute {
        MuzzaCollectionRoute(
            id: "moodAndGenres", kind: "moodAndGenres",
            title: NSLocalizedString("Moods and genres", comment: "")
        )
    }

    private func refreshSpeedDialItems() {
        // Mirrors Android: API items plus a "keep listening" mix of library songs, albums, playlists and artists.
        let kinds = ["song", "album", "playlist", "artist"]
        // Android Speed dial filler: quick picks first, then API items and the local mix.
        let homeSections = (selectedParams == nil ? visibleSimilarSections : []) + sections
        let home = (quickPicksItems + homeSections.flatMap(\.items)).filter { kinds.contains($0.kind) }
        let local: [[MuzzaLiveItem]] = [
            playback.recent.filter { !hideExplicit || !($0.explicit ?? false) },
            playback.albums, playback.playlists.filter { $0.kind == "playlist" }, playback.artists,
        ]
        var mix: [MuzzaLiveItem] = []
        for index in 0..<(local.map(\.count).max() ?? 0) {
            for list in local where index < list.count { mix.append(list[index]) }
        }
        var seen = Set<String>()
        speedDialItems = (home + mix)
            .filter { seen.insert("\($0.kind):\($0.id)").inserted }
            .prefix(26)
            .map { $0 }
    }

    private func randomizeSpeedDial() {
        guard !isRandomizing, !speedDialItems.isEmpty else { return }
        let together = MuzzaListenTogether.shared
        guard !together.isActive || together.isHost else {
            playback.message = "Only the Listen Together host can start playback."
            return
        }
        isRandomizing = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            defer { isRandomizing = false }
            guard !together.isActive || together.isHost else {
                playback.message = "Only the Listen Together host can start playback."
                return
            }
            let allSongs = speedDialItems.filter { $0.kind == "song" }
            let others = speedDialItems.filter { ["album", "artist", "playlist"].contains($0.kind) }
            let preferredSongs = allSongs.filter { $0.isVideoSong != true }
            let songs = preferredSongs.isEmpty && others.isEmpty ? allSongs : preferredSongs
            let fromSongs = !songs.isEmpty && (others.isEmpty || Double.random(in: 0..<1) < 0.8)
            guard let pick = (fromSongs ? songs : others).randomElement() else { return }
            if pick.kind == "song" {
                if MuzzaLocalLibrary.isLocal(pick) { playback.play(pick) }
                else { playback.startRadio(pick, endpoint: pick.radioEndpoint) }
            } else {
                randomRoute = MuzzaCollectionRoute(item: pick)
            }
        }
    }

    var body: some View {
        NavigationStack {
            MuzzaCollapsingScrollView(
                title: "Home",
                playback: playback,
                account: account,
                search: {
                    searchInitialQuery = ""
                    showSearch = true
                },
                settings: { showSettings = true },
                onRefresh: { await reload() },
                onScrollVisibilityChange: { recognitionButtonVisible = $0 }
            ) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if !chips.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(chips) { chip in
                                    let isSelected = selectedParams == chip.params
                                    Button {
                                        selectedParams = selectedParams == chip.params ? nil : chip.params
                                    } label: {
                                        Text(chip.title)
                                            .font(.subheadline.weight(.semibold))
                                            .padding(.horizontal, 16).padding(.vertical, 10)
                                            .foregroundStyle(isSelected ? MuzzaAccent.stored.contrastColor : Color.primary)
                                            .background(isSelected ? MuzzaAccent.stored.effectiveColor : Color(.secondarySystemFill))
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    if selectedParams == nil, let profile = account.profile, !recentActivity.isEmpty {
                        MuzzaRecentActivity(items: recentActivity, name: profile.name, playback: playback)
                    }
                    if !speedDialItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Speed dial").font(.title2.bold())
                            MuzzaSpeedDial(
                                items: speedDialItems, playback: playback,
                                isRandomizing: $isRandomizing, randomize: randomizeSpeedDial
                            )
                        }
                    }
                    if selectedParams == nil, !forgottenFavoritesItems.isEmpty {
                        MuzzaMediaSectionView(
                            section: MuzzaLiveSection(
                                title: "Forgotten favorites", items: forgottenFavoritesItems, moreItem: nil
                            ),
                            playback: playback,
                            usesSongGrid: true,
                            songGridStartsRadio: true
                        )
                    }
                    if selectedParams == nil, !visibleDailyDiscoverItems.isEmpty {
                        MuzzaMediaSectionView(
                            section: MuzzaLiveSection(
                                title: "Your daily discover", items: visibleDailyDiscoverItems, moreItem: nil
                            ),
                            playback: playback,
                            homeExtraStyle: .dailyDiscover
                        )
                    }
                    if selectedParams == nil, !visibleCommunityPlaylistItems.isEmpty {
                        MuzzaMediaSectionView(
                            section: MuzzaLiveSection(
                                title: "From the community", items: visibleCommunityPlaylistItems, moreItem: nil
                            ),
                            playback: playback,
                            homeExtraStyle: .community
                        )
                    }
                    if selectedParams == nil {
                        ForEach(visibleSimilarSections, id: \.stableIdentity) { section in
                            MuzzaMediaSectionView(section: section, playback: playback, isSimilar: true)
                        }
                        if let similarError {
                            MuzzaErrorView(message: similarError) {
                                Task { await loadSimilar(request: requestID) }
                            }
                        }
                    }
                    ForEach(sections, id: \.stableIdentity) { section in
                        MuzzaMediaSectionView(
                            section: section,
                            playback: playback,
                            homeNavigation: homeNavigation(for: section),
                            onOpenLibrary: { selectedTab = 2 }
                        )
                    }
                    if let pageError {
                        MuzzaErrorView(message: pageError) {
                            Task {
                                if continuation != nil { await loadMore() } else { await reload() }
                            }
                        }
                    } else if continuation != nil && !isLoadingMore && !sections.isEmpty {
                        MuzzaSectionsSkeleton(count: 1)
                            .onAppear { Task { await loadMore() } }
                    }
                    if isLoading && sections.isEmpty {
                        MuzzaSectionsSkeleton()
                    } else if let loadError {
                        MuzzaErrorView(message: loadError) { Task { await reload() } }
                    } else if sections.isEmpty {
                        MuzzaEmptyView(symbol: "music.note", message: "No recommendations are available.")
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12)
            }
            .overlay(alignment: .bottomTrailing) {
                if recognitionButtonVisible {
                    VStack(spacing: 12) {
                        Button {
                            showSongRecognition = true
                        } label: {
                            Image(systemName: "waveform")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(MuzzaAccent.stored.contrastColor)
                                .frame(width: 56, height: 56)
                                .background(MuzzaAccent.stored.effectiveColor, in: Circle())
                                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                        }
                        .accessibilityLabel("Recognize song")
                        if !speedDialItems.isEmpty {
                            Button(action: randomizeSpeedDial) {
                                Image(systemName: "dice.fill")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(MuzzaAccent.stored.contrastColor)
                                    .frame(width: 56, height: 56)
                                    .background(MuzzaAccent.stored.effectiveColor, in: Circle())
                                    .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                            }
                            .accessibilityLabel("Random")
                            .disabled(isRandomizing)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 20)
                    .padding(.bottom, bottomOverlayInset + 16)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: recognitionButtonVisible)
            .modifier(MuzzaPageBackground())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MuzzaCollectionRoute.self) { MuzzaCollectionView(route: $0, playback: playback) }
            .navigationDestination(isPresented: Binding(
                get: { randomRoute != nil }, set: { if !$0 { randomRoute = nil } }
            )) {
                if let randomRoute { MuzzaCollectionView(route: randomRoute, playback: playback) }
            }
            .fullScreenCover(isPresented: $showSongRecognition) {
                MuzzaSongRecognitionView(playback: playback) { query in
                    searchInitialQuery = query
                    showSongRecognition = false
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        showSearch = true
                    }
                }
                .muzzaTint()
            }
            .task(id: "\(hideExplicit)-\(selectedParams ?? "")-\(account.hasRestoredSession)-\(account.cacheScope ?? "")") {
                guard account.hasRestoredSession else { return }
                if loadedAccountScope != account.cacheScope {
                    sections = []
                    chips = []
                    similar = []
                    recentActivity = []
                    quickPicksItems = []
                    forgottenFavoritesItems = []
                    dailyDiscoverItems = []
                    communityPlaylistItems = []
                    continuation = nil
                    loadedContinuations.removeAll()
                }
                if sections.isEmpty || loadedParams != selectedParams || loadedExplicit != hideExplicit
                    || loadedAccountScope != account.cacheScope {
                    await reload()
                }
            }
            .onChange(of: selectedParams) { _ in
                requestID = UUID()
                sections = []
                continuation = nil
                loadedContinuations.removeAll()
                loadedParams = nil
                isLoading = true
                isLoadingMore = false
                pageError = nil
                similar = []
                similarError = nil
                recentActivity = []
                forgottenFavoritesItems = []
                dailyDiscoverItems = []
                communityPlaylistItems = []
                refreshSpeedDialItems()
            }
            .onChange(of: playback.recent) { _ in refreshSpeedDialItems() }
            .onChange(of: playback.albums) { _ in refreshSpeedDialItems() }
            .onChange(of: playback.playlists) { _ in refreshSpeedDialItems() }
            .onChange(of: playback.artists) { _ in refreshSpeedDialItems() }
            .onChange(of: localRecommendationRefreshKey) { _ in
                guard selectedParams == nil, !sections.isEmpty, playback.libraryLoaded else { return }
                Task { await loadSimilar(request: requestID) }
            }
        }
    }

    private func reload() async {
        let id = UUID()
        let params = selectedParams
        let explicit = hideExplicit
        requestID = id
        isLoading = true
        loadError = nil
        pageError = nil
        defer { if requestID == id { isLoading = false } }
        do {
            let response = try await MuzzaAPI.home(hideExplicit: explicit, params: params, continuation: nil)
            guard !Task.isCancelled, requestID == id, selectedParams == params, hideExplicit == explicit else { return }
            sections = mergeHomeSections([], response.sections)
            chips = response.chips
            continuation = response.continuation
            loadedContinuations.removeAll()
            loadedParams = params
            loadedExplicit = explicit
            loadedAccountScope = account.cacheScope
            refreshSpeedDialItems()
            if params == nil {
                Task { await loadSimilar(request: id) }
                if account.profile != nil, let r = try? await MuzzaAPI.recentActivity(hideExplicit: explicit) {
                    guard !Task.isCancelled, requestID == id, selectedParams == params else { return }
                    recentActivity = r.items
                }
                guard !Task.isCancelled, requestID == id, selectedParams == params else { return }
                // Android loads daily discover / community playlists in parallel after the
                // main feed; keep them off the reload path the same way.
                Task { await loadHomeExtras(request: id, hideExplicit: explicit) }
            }
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            loadError = error.localizedDescription
        }
    }

    private func loadSimilar(request: UUID) async {
        guard requestID == request, selectedParams == nil, playback.libraryLoaded else { return }
        similarError = nil
        let defaults = UserDefaults.standard
        let cacheKey = localRecommendationCacheKey
        let signature = localRecommendationSignature
        if let data = defaults.data(forKey: cacheKey) {
            if let cache = try? JSONDecoder().decode(MuzzaSimilarCache.self, from: data) {
                if cache.signature == signature {
                    similar = mergeHomeSections([], cache.sections)
                    refreshSpeedDialItems()
                    return
                }
            } else {
                defaults.removeObject(forKey: cacheKey)
            }
        }
        do {
            let response = try await MuzzaAPI.similar(hideExplicit: hideExplicit)
            guard !Task.isCancelled, requestID == request, selectedParams == nil,
                  signature == localRecommendationSignature else { return }
            similar = mergeHomeSections([], response.sections)
            refreshSpeedDialItems()
            let cache = MuzzaSimilarCache(signature: signature, sections: similar)
            if let data = try? JSONEncoder().encode(cache) {
                defaults.set(data, forKey: cacheKey)
            }
        } catch {
            guard !Task.isCancelled, requestID == request, selectedParams == nil else { return }
            similarError = error.localizedDescription
        }
    }

    // Android HomeViewModel extras: quick picks (Speed dial filler), forgotten favorites,
    // daily discover and community playlists.
    private func loadHomeExtras(request: UUID, hideExplicit: Bool) async {
        async let quickPicksResult = try? MuzzaAPI.quickPicks(hideExplicit: hideExplicit)
        async let forgottenResult = try? MuzzaAPI.forgottenFavorites(hideExplicit: hideExplicit)
        async let dailyResult = try? MuzzaAPI.dailyDiscover(hideExplicit: hideExplicit)
        async let communityResult = try? MuzzaAPI.communityPlaylists(hideExplicit: hideExplicit)
        let quickPicks = await quickPicksResult
        let forgotten = await forgottenResult
        let daily = await dailyResult
        let community = await communityResult
        guard !Task.isCancelled, requestID == request, selectedParams == nil,
              self.hideExplicit == hideExplicit else { return }
        if let quickPicks { quickPicksItems = quickPicks.items }
        if let forgotten { forgottenFavoritesItems = forgotten.items }
        if let daily { dailyDiscoverItems = daily.items }
        if let community { communityPlaylistItems = community.items }
        refreshSpeedDialItems()
    }

    // Android loadMoreYouTubeItems: append the next page as returned, guarded against
    // requesting the same continuation token twice.
    private func loadMore() async {
        guard !isLoading, !isLoadingMore, let token = continuation, !loadedContinuations.contains(token) else { return }
        let id = requestID
        let params = selectedParams
        let explicit = hideExplicit
        isLoadingMore = true
        pageError = nil
        defer { if requestID == id { isLoadingMore = false } }
        do {
            let response = try await MuzzaAPI.home(hideExplicit: explicit, params: params, continuation: token)
            guard !Task.isCancelled, requestID == id, selectedParams == params, hideExplicit == explicit else { return }
            loadedContinuations.insert(token)
            sections = mergeHomeSections(sections, response.sections)
            refreshSpeedDialItems()
            if response.continuation == token || response.continuation.map({ loadedContinuations.contains($0) }) == true {
                pageError = NSLocalizedString("YouTube returned an invalid continuation.", comment: "")
                continuation = nil
            } else {
                continuation = response.continuation
            }
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            pageError = error.localizedDescription
        }
    }

    private func mergeHomeSections(
        _ existing: [MuzzaLiveSection],
        _ incoming: [MuzzaLiveSection]
    ) -> [MuzzaLiveSection] {
        var merged: [MuzzaLiveSection] = []
        var indicesByIdentity: [String: Int] = [:]
        for section in existing + incoming {
            let key = section.stableIdentity
            var seenItems = Set<MuzzaMediaIdentity>()
            let uniqueItems = section.items.filter { seenItems.insert($0.mediaIdentity).inserted }
            if let index = indicesByIdentity[key] {
                let current = merged[index]
                seenItems = Set(current.items.map(\.mediaIdentity))
                let newItems = uniqueItems.filter { seenItems.insert($0.mediaIdentity).inserted }
                merged[index] = MuzzaLiveSection(
                    title: current.title,
                    items: current.items + newItems,
                    moreItem: current.moreItem ?? section.moreItem,
                    sourceKey: current.sourceKey ?? section.sourceKey,
                    watchEndpoint: current.watchEndpoint ?? section.watchEndpoint
                )
            } else {
                indicesByIdentity[key] = merged.count
                merged.append(MuzzaLiveSection(
                    title: section.title,
                    items: uniqueItems,
                    moreItem: section.moreItem,
                    sourceKey: section.sourceKey,
                    watchEndpoint: section.watchEndpoint
                ))
            }
        }
        return merged
    }

}

private struct MuzzaExploreView: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    let isActive: Bool
    @Binding var showSearch: Bool
    @Binding var showSettings: Bool
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var sections: [MuzzaLiveSection] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var requestID = UUID()
    @State private var loadedExplicit: Bool?
    @State private var loadedAccountScope: String?
    @State private var appearRevision = 0

    init(
        playback: MuzzaPlayback, account: MuzzaAccount, isActive: Bool,
        showSearch: Binding<Bool>, showSettings: Binding<Bool>
    ) {
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
        self.isActive = isActive
        _showSearch = showSearch
        _showSettings = showSettings
    }

    var body: some View {
        NavigationStack {
            MuzzaCollapsingScrollView(title: "Explore", playback: playback, account: account, search: { showSearch = true }, settings: { showSettings = true }, onRefresh: { await reload() }) {
                // Not lazy: with only a few sections, LazyVStack cell teardown on
                // navigation push/pop can leave sections collapsed to a single item.
                VStack(alignment: .leading, spacing: 26) {
                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        MuzzaMediaSectionView(
                            section: section,
                            playback: playback,
                            layout: .horizontal
                        )
                    }
                    if isLoading && sections.isEmpty {
                        MuzzaSectionsSkeleton()
                    } else if let loadError {
                        MuzzaErrorView(message: loadError) { Task { await reload() } }
                    } else if sections.isEmpty {
                        MuzzaEmptyView(symbol: "safari", message: "No music is available to explore.")
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12)
                // Rebuild the stack on re-appear (pop back from a pushed page) so lazily
                // measured section cells from the navigation transition cannot stay
                // collapsed to a single item.
                .id(appearRevision)
            }
            .modifier(MuzzaPageBackground())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MuzzaCollectionRoute.self) { MuzzaCollectionView(route: $0, playback: playback) }
            .task(id: "\(hideExplicit)-\(account.hasRestoredSession)-\(account.cacheScope ?? "")-\(isActive)") {
                guard isActive, account.hasRestoredSession else { return }
                if loadedAccountScope != account.cacheScope { sections = [] }
                if sections.isEmpty || loadedExplicit != hideExplicit || loadedAccountScope != account.cacheScope {
                    await reload()
                }
            }
            .onAppear { appearRevision += 1 }
        }
    }

    private func reload() async {
        let id = UUID()
        requestID = id
        isLoading = true
        loadError = nil
        defer { if requestID == id { isLoading = false } }
        do {
            let response = try await MuzzaAPI.explore(hideExplicit: hideExplicit)
            guard !Task.isCancelled, requestID == id else { return }
            sections = response.sections
            loadedExplicit = hideExplicit
            loadedAccountScope = account.cacheScope
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            loadError = error.localizedDescription
        }
    }
}
