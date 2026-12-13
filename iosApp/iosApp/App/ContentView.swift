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
        if UserDefaults.standard.bool(forKey: "muzza.dynamicColorsFromCover"),
           let hex = UserDefaults.standard.string(forKey: "muzza.dominantCoverColor"),
           !hex.isEmpty,
           let color = Color(hex: hex),
           let vibrantColor = Self.vibrantCoverColor(color) {
            return vibrantColor
        }
        return color
    }

    private static func vibrantCoverColor(_ color: Color) -> Color? {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha),
              saturation >= 0.06 else { return nil }
        return Color(
            hue: Double(hue),
            saturation: Double(min(1, max(0.58, saturation * 1.65))),
            brightness: Double(min(0.58, max(0.48, brightness)))
        )
    }

    var contrastColor: Color {
        let defaults = UserDefaults.standard
        let hasCoverColor = defaults.bool(forKey: "muzza.dynamicColorsFromCover")
            && Self.vibrantCoverColor(Color(hex: defaults.string(forKey: "muzza.dominantCoverColor") ?? "") ?? .clear) != nil
        if self == .adaptive && !hasCoverColor {
            return Color(uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark ? .black : .white
            })
        }

        let rgb: (Double, Double, Double)
        if hasCoverColor {
            let accent = effectiveColor
            let uiColor = UIColor(accent)
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var alpha: CGFloat = 0
            uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            rgb = (Double(red), Double(green), Double(blue))
        } else {
            switch self {
            case .coral: rgb = (237.0 / 255, 85.0 / 255, 100.0 / 255)
            case .blue: rgb = (0, 0.478, 1)
            case .green: rgb = (0.204, 0.780, 0.349)
            case .purple: rgb = (0.686, 0.322, 0.871)
            case .orange: rgb = (1, 0.584, 0)
            case .pink: rgb = (1, 0.176, 0.333)
            case .adaptive: return .white
            }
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

extension Color {
    init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard hex.count == 6 else { return nil }
        var rgb: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&rgb)
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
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
    @State private var showSettings = false
    @State private var showPlayer = false
    @StateObject private var playback = MuzzaPlayback()
    @StateObject private var account = MuzzaAccount()
    @AppStorage("muzza.themeMode") private var themeMode = MuzzaThemePreference.initialValue
    @AppStorage("muzza.accentColor") private var accentColor = MuzzaAccent.coral.rawValue
    @AppStorage("muzza.dynamicColorsFromCover") private var dynamicColorsFromCover = false
    @AppStorage("muzza.dominantCoverColor") private var dominantCoverColor = ""

    private var accentTint: Color {
        let selection = MuzzaAccent.selection(rawValue: accentColor)
        if dynamicColorsFromCover, Color(hex: dominantCoverColor) != nil {
            return selection.effectiveColor
        }
        return selection.color
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                MuzzaHomeView(
                    playback: playback,
                    account: account,
                    selectedTab: $selectedTab,
                    showSearch: $showSearch,
                    showSettings: $showSettings
                )
                    .opacity(selectedTab == 0 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 0)
                MuzzaExploreView(playback: playback, account: account, showSearch: $showSearch, showSettings: $showSettings)
                    .opacity(selectedTab == 1 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 1)
                MuzzaLibraryView(playback: playback, account: account, showSearch: $showSearch, showSettings: $showSettings)
                    .opacity(selectedTab == 2 ? 1 : 0)
                    .allowsHitTesting(selectedTab == 2)
            }
            MuzzaBottomNavigation(selectedTab: $selectedTab)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: MuzzaBottomOverlayMetricsKey.self,
                            value: MuzzaBottomOverlayMetrics(tabBarHeight: geometry.size.height)
                        )
                    }
                }
            if playback.current != nil {
                MuzzaMiniPlayer(playback: playback) { showPlayer = true }
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: MuzzaBottomOverlayMetricsKey.self,
                                value: MuzzaBottomOverlayMetrics(miniPlayerHeight: geometry.size.height)
                            )
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 72)
            }
        }
        .onPreferenceChange(MuzzaBottomOverlayMetricsKey.self) { metrics in
            let inset = max(metrics.tabBarHeight, metrics.miniPlayerHeight > 0 ? metrics.miniPlayerHeight + 72 : 0)
            if bottomOverlayInset != inset { bottomOverlayInset = inset }
        }
        .environment(\.muzzaBottomOverlayInset, bottomOverlayInset)
        .tint(accentTint)
        .preferredColorScheme(themeMode == "dark" ? .dark : (themeMode == "light" ? .light : nil))
        .onAppear { MuzzaCacheSettings.apply(); MuzzaListenTogether.shared.attach(playback) }
        .fullScreenCover(isPresented: $showSearch) { MuzzaSearchView(playback: playback).tint(accentTint) }
        .fullScreenCover(isPresented: $showSettings) { MuzzaSettingsView(playback: playback, account: account).tint(accentTint) }
        .fullScreenCover(isPresented: $showPlayer) { MuzzaPlayerView(playback: playback).tint(accentTint) }
        .onChange(of: account.revision) { _ in
            playback.accountDidChange(isSignedIn: account.profile != nil)
            Task { await playback.refreshLibrary() }
        }
        .alert("Muzza", isPresented: Binding(
            get: { playback.message != nil },
            set: { if !$0 { playback.message = nil } }
        )) {
            Button("OK", role: .cancel) { playback.message = nil }
        } message: {
            Text(playback.message ?? "")
        }
    }

    private struct MuzzaBottomNavigation: View {
        @Binding var selectedTab: Int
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

private struct MuzzaHomeView: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @Binding var selectedTab: Int
    @Binding var showSearch: Bool
    @Binding var showSettings: Bool
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var sections: [MuzzaLiveSection] = []
    @State private var chips: [MuzzaHomeChip] = []
    @State private var recentActivity: [MuzzaLiveItem] = []
    @State private var similar: [MuzzaLiveSection] = []
    @State private var visibleSimilarSections: [MuzzaLiveSection] = []
    @State private var similarError: String?
    @State private var visibleSections: [MuzzaLiveSection] = []
    @State private var speedDialItems: [MuzzaLiveItem] = []
    @State private var quickPicksItems: [MuzzaLiveItem] = []
    @State private var forgottenFavoritesItems: [MuzzaLiveItem] = []
    @State private var dailyDiscoverItems: [MuzzaLiveItem] = []
    @State private var communityPlaylistItems: [MuzzaLiveItem] = []
    @State private var selectedParams: String?
    @State private var hasExpandedRecommendations = false
    @State private var continuation: String?
    @State private var loadedContinuations = Set<String>()
    @State private var isLoadingMore = false
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var pageError: String?
    @State private var requestID = UUID()
    @State private var loadedParams: String?
    @State private var loadedExplicit: Bool?

    init(
        playback: MuzzaPlayback,
        account: MuzzaAccount,
        selectedTab: Binding<Int>,
        showSearch: Binding<Bool>,
        showSettings: Binding<Bool>
    ) {
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
        _selectedTab = selectedTab
        _showSearch = showSearch
        _showSettings = showSettings
    }

    private func homeItemKey(_ item: MuzzaLiveItem) -> String { "\(item.kind):\(item.id)" }
    private func homeSectionKey(_ section: MuzzaLiveSection) -> String {
        if let sourceKey = section.sourceKey {
            return sourceKey
        }
        if let target = section.moreItem {
            return "browse:\(target.id):\(target.params ?? "")"
        }
        return "title:\(section.title)"
    }

    // Blocks above the feed (forgotten/daily/community, then similar) win over repeated
    // feed items. Within a block, only repeated items in the same logical section merge.
    private func dedupHomeSections(
        _ input: [MuzzaLiveSection], excluding excluded: Set<String>
    ) -> [MuzzaLiveSection] {
        var seenSectionContents = Set<Set<String>>()
        return mergeSections([], input).compactMap { section in
            var seen = Set<String>()
            let items = section.items.filter {
                !excluded.contains(homeItemKey($0)) && seen.insert(homeItemKey($0)).inserted
            }
            guard !items.isEmpty else { return nil }
            let contentKey = Set(items.map(homeItemKey))
            guard seenSectionContents.insert(contentKey).inserted else { return nil }
            return MuzzaLiveSection(
                title: section.title,
                items: items,
                moreItem: section.moreItem,
                sourceKey: section.sourceKey
            )
        }
    }

    private func refreshHomeSections() {
        guard selectedParams == nil else {
            visibleSimilarSections = []
            visibleSections = dedupHomeSections(sections, excluding: [])
            refreshSpeedDialItems()
            return
        }
        let similarKeys = Set(similar.map(homeSectionKey))
        let matchingFeedSections = sections.filter { similarKeys.contains(homeSectionKey($0)) }
        visibleSimilarSections = dedupHomeSections(
            mergeSections(similar, matchingFeedSections),
            excluding: Set((forgottenFavoritesItems + dailyDiscoverItems + communityPlaylistItems).map(homeItemKey))
        )

        var excluded = Set((forgottenFavoritesItems + dailyDiscoverItems + communityPlaylistItems).map(homeItemKey))
        for section in visibleSimilarSections {
            excluded.formUnion(section.items.map(homeItemKey))
        }
        visibleSections = dedupHomeSections(
            sections.filter { !similarKeys.contains(homeSectionKey($0)) },
            excluding: excluded
        )
        refreshSpeedDialItems()
    }

    private func refreshSpeedDialItems() {
        // Mirrors Android: API items plus a "keep listening" mix of library songs, albums, playlists and artists.
        let kinds = ["song", "album", "playlist", "artist"]
        // Android Speed dial filler: quick picks first, then API items and the local mix.
        let home = (quickPicksItems + (visibleSimilarSections + visibleSections).flatMap(\.items)).filter { kinds.contains($0.kind) }
        let local: [[MuzzaLiveItem]] = [
            playback.recent.filter { !hideExplicit || !($0.explicit ?? false) },
            playback.albums, playback.playlists.filter { $0.kind == "playlist" }, playback.artists,
        ]
        var mix: [MuzzaLiveItem] = []
        for index in 0..<(local.map(\.count).max() ?? 0) {
            for list in local where index < list.count { mix.append(list[index]) }
        }
        var pool: [MuzzaLiveItem] = []
        for index in 0..<max(home.count, mix.count) {
            if index < home.count { pool.append(home[index]) }
            if index < mix.count { pool.append(mix[index]) }
        }
        var seen = Set<String>()
        speedDialItems = pool.filter { seen.insert("\($0.kind):\($0.id)").inserted }.prefix(26).map { $0 }
    }

    var body: some View {
        NavigationStack {
            MuzzaCollapsingScrollView(title: "Home", playback: playback, account: account, search: { showSearch = true }, settings: { showSettings = true }, onRefresh: { await reload() }) {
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
                            MuzzaSpeedDial(items: speedDialItems, playback: playback)
                        }
                    }
                    if selectedParams == nil, !forgottenFavoritesItems.isEmpty {
                        MuzzaMediaSectionView(
                            section: MuzzaLiveSection(
                                title: "Forgotten favorites", items: forgottenFavoritesItems, moreItem: nil
                            ),
                            playback: playback,
                            usesSongGrid: true
                        )
                    }
                    if selectedParams == nil, !dailyDiscoverItems.isEmpty {
                        MuzzaMediaSectionView(
                            section: MuzzaLiveSection(
                                title: "Your daily discover", items: dailyDiscoverItems, moreItem: nil
                            ),
                            playback: playback
                        )
                    }
                    if selectedParams == nil, !communityPlaylistItems.isEmpty {
                        MuzzaMediaSectionView(
                            section: MuzzaLiveSection(
                                title: "From the community", items: communityPlaylistItems, moreItem: nil
                            ),
                            playback: playback
                        )
                    }
                    if selectedParams == nil && !hasExpandedRecommendations {
                        Button {
                            hasExpandedRecommendations = true
                            let request = requestID
                            Task { await loadSimilar(request: request) }
                        } label: {
                            HStack {
                                Text("Load more recommendations")
                                    .font(.title3.bold())
                                Spacer()
                                Image(systemName: "chevron.down")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    if selectedParams != nil || hasExpandedRecommendations {
                        if selectedParams == nil {
                            ForEach(Array(visibleSimilarSections.enumerated()), id: \.offset) { _, section in
                                MuzzaMediaSectionView(section: section, playback: playback, isSimilar: true)
                            }
                            if let similarError {
                                MuzzaErrorView(message: similarError) {
                                    Task { await loadSimilar(request: requestID) }
                                }
                            }
                        }
                        ForEach(Array(visibleSections.enumerated()), id: \.offset) { _, section in
                            MuzzaMediaSectionView(
                                section: section,
                                playback: playback,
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
            .modifier(MuzzaPageBackground())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MuzzaCollectionRoute.self) { MuzzaCollectionView(route: $0, playback: playback) }
            .task(id: "\(hideExplicit)-\(selectedParams ?? "")") {
                if sections.isEmpty || loadedParams != selectedParams || loadedExplicit != hideExplicit { await reload() }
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
                hasExpandedRecommendations = false
                recentActivity = []
                forgottenFavoritesItems = []
                dailyDiscoverItems = []
                communityPlaylistItems = []
                refreshHomeSections()
            }
            .onChange(of: account.profile?.name) { _ in Task { await reload() } }
            .onChange(of: playback.recent) { _ in refreshSpeedDialItems() }
            .onChange(of: playback.albums) { _ in refreshSpeedDialItems() }
            .onChange(of: playback.playlists) { _ in refreshSpeedDialItems() }
            .onChange(of: playback.artists) { _ in refreshSpeedDialItems() }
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
            sections = dedupSections(response.sections)
            chips = response.chips
            continuation = response.continuation
            loadedContinuations.removeAll()
            loadedParams = params
            loadedExplicit = explicit
            refreshHomeSections()
            if params == nil {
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
        guard requestID == request, selectedParams == nil else { return }
        similarError = nil
        do {
            let response = try await MuzzaAPI.similar(hideExplicit: hideExplicit)
            guard !Task.isCancelled, requestID == request, selectedParams == nil else { return }
            similar = response.sections
            refreshHomeSections()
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
        refreshHomeSections()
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
            mergeLoadedSections(response.sections)
            refreshHomeSections()
            if response.continuation == token || response.continuation.map({ loadedContinuations.contains($0) }) == true {
                pageError = "YouTube returned an invalid continuation."
                continuation = nil
            } else {
                continuation = response.continuation
            }
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            pageError = error.localizedDescription
        }
    }

    private func dedupSections(_ incoming: [MuzzaLiveSection]) -> [MuzzaLiveSection] {
        mergeSections([], incoming)
    }

    private func mergeLoadedSections(_ incoming: [MuzzaLiveSection]) {
        sections = mergeSections(sections, incoming)
    }

    private func mergeSections(
        _ existing: [MuzzaLiveSection], _ incoming: [MuzzaLiveSection]
    ) -> [MuzzaLiveSection] {
        var result = existing
        var indicesByKey: [String: Int] = [:]
        for (index, section) in result.enumerated() where indicesByKey[homeSectionKey(section)] == nil {
            indicesByKey[homeSectionKey(section)] = index
        }

        for section in incoming {
            let key = homeSectionKey(section)
            if let index = indicesByKey[key] {
                let current = result[index]
                var seen = Set(current.items.map(homeItemKey))
                let items = current.items + section.items.filter { seen.insert(homeItemKey($0)).inserted }
                result[index] = MuzzaLiveSection(
                    title: current.title,
                    items: items,
                    moreItem: section.moreItem ?? current.moreItem,
                    sourceKey: current.sourceKey ?? section.sourceKey
                )
                indicesByKey[key] = index
            } else {
                var seen = Set<String>()
                let items = section.items.filter { seen.insert(homeItemKey($0)).inserted }
                indicesByKey[key] = result.count
                result.append(MuzzaLiveSection(
                    title: section.title,
                    items: items,
                    moreItem: section.moreItem,
                    sourceKey: section.sourceKey
                ))
            }
        }
        return result
    }
}

private struct MuzzaExploreView: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @Binding var showSearch: Bool
    @Binding var showSettings: Bool
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @State private var sections: [MuzzaLiveSection] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var requestID = UUID()
    @State private var loadedExplicit: Bool?
    @State private var appearRevision = 0

    init(playback: MuzzaPlayback, account: MuzzaAccount, showSearch: Binding<Bool>, showSettings: Binding<Bool>) {
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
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
            .task(id: "\(hideExplicit)") { if sections.isEmpty || loadedExplicit != hideExplicit { await reload() } }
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
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            loadError = error.localizedDescription
        }
    }
}
