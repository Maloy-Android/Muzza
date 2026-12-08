import Foundation
import SwiftUI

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

    var title: LocalizedStringKey { LocalizedStringKey(rawValue.capitalized) }

    var color: Color {
        switch self {
        case .coral: return Color(red: 237.0 / 255, green: 85.0 / 255, blue: 100.0 / 255)
        case .blue: return .blue
        case .green: return .green
        case .purple: return .purple
        case .orange: return .orange
        case .pink: return .pink
        }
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
        .tint(MuzzaAccent(rawValue: accentColor)?.color ?? MuzzaAccent.coral.color)
        .preferredColorScheme(themeMode == "dark" ? .dark : (themeMode == "light" ? .light : nil))
        .onAppear { MuzzaCacheSettings.apply(); MuzzaListenTogether.shared.attach(playback) }
        .sheet(isPresented: $showSearch) { MuzzaSearchView(playback: playback) }
        .sheet(isPresented: $showSettings) { MuzzaSettingsView(playback: playback, account: account) }
        .fullScreenCover(isPresented: $showPlayer) { MuzzaPlayerView(playback: playback) }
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
                                        .fill(Color.accentColor.opacity(0.16))
                                        .frame(width: 64, height: 30)
                                }
                                Image(systemName: tab.icon)
                                    .font(.system(size: 17, weight: .semibold))
                            }
                            .frame(height: 30)
                            Text(tab.title)
                                .font(.caption2.weight(selected ? .bold : .semibold))
                        }
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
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
    @State private var selectedParams: String?
    @State private var continuation: String?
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

    private var speedDialItems: [MuzzaLiveItem] {
        // Mirrors Android: API items plus a "keep listening" mix of library songs, albums, playlists and artists.
        let kinds = ["song", "album", "playlist", "artist"]
        let home = (similar + sections).flatMap(\.items).filter { kinds.contains($0.kind) }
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
        return pool.filter { seen.insert("\($0.kind):\($0.id)").inserted }.prefix(26).map { $0 }
    }

    private var orderedSections: [MuzzaLiveSection] {
        let visibleSimilar = selectedParams == nil ? orderedSimilarSections : []
        var accepted: [MuzzaLiveSection] = []
        for section in sections {
            guard canonicalSectionTitle(section.title) != "speed dial",
                  !visibleSimilar.contains(where: { sectionsAreDuplicates(section, $0) }),
                  !accepted.contains(where: { sectionsAreDuplicates(section, $0) }) else { continue }
            accepted.append(section)
        }
        let all = accepted
        guard selectedParams == nil else { return all }
        let keep = all.filter { canonicalSectionTitle($0.title) == "keep listening" }
        return keep + all.filter { section in canonicalSectionTitle(section.title) != "keep listening" }
    }

    private func normalizedSectionTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func canonicalSectionTitle(_ title: String) -> String {
        let normalized = normalizedSectionTitle(title)
        if ["keep listening", "continue listening", "продолжить слушать"]
            .contains(normalized) {
            return "keep listening"
        }
        if normalized == "similar" || normalized.hasPrefix("similar to ")
            || normalized == "похожие" || normalized.hasPrefix("похожие ") {
            return "similar"
        }
        return normalized
    }

    private var orderedSimilarSections: [MuzzaLiveSection] {
        var accepted: [MuzzaLiveSection] = []
        for section in similar {
            guard !isDuplicateSimilarSection(section),
                  !accepted.contains(where: { sectionsAreDuplicates(section, $0) }) else { continue }
            accepted.append(section)
        }
        return accepted
    }

    private func isDuplicateSimilarSection(_ candidate: MuzzaLiveSection) -> Bool {
        sections.contains { sectionsAreDuplicates(candidate, $0) }
    }

    private func sectionsAreDuplicates(_ lhs: MuzzaLiveSection, _ rhs: MuzzaLiveSection) -> Bool {
        if canonicalSectionTitle(lhs.title) == canonicalSectionTitle(rhs.title) { return true }
        let leftItems = Set(lhs.items.map { "\($0.kind):\($0.id)" })
        let rightItems = Set(rhs.items.map { "\($0.kind):\($0.id)" })
        guard !leftItems.isEmpty, !rightItems.isEmpty else { return false }
        return leftItems.intersection(rightItems).count == min(leftItems.count, rightItems.count)
    }

    private func mergedSections(_ fresh: [MuzzaLiveSection], preserving old: [MuzzaLiveSection]) -> [MuzzaLiveSection] {
        var merged = fresh
        for oldSection in old {
            if let index = merged.firstIndex(where: {
                $0.title == oldSection.title && $0.moreItem?.id == oldSection.moreItem?.id
            }) {
                let current = merged[index]
                var seen = Set<String>()
                let items = (current.items + oldSection.items).filter {
                    seen.insert("\($0.kind):\($0.id)").inserted
                }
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

    var body: some View {
        NavigationStack {
            MuzzaCollapsingScrollView(title: "Home", playback: playback, account: account, search: { showSearch = true }, settings: { showSettings = true }, onRefresh: { await reload() }) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if !chips.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(chips) { chip in
                                    Button {
                                        selectedParams = selectedParams == chip.params ? nil : chip.params
                                    } label: {
                                        Text(chip.title)
                                            .font(.subheadline.weight(.semibold))
                                            .padding(.horizontal, 16).padding(.vertical, 10)
                                            .background(selectedParams == chip.params ? Color.accentColor : Color(.secondarySystemFill))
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
                    if selectedParams == nil {
                        ForEach(Array(orderedSimilarSections.enumerated()), id: \.offset) { _, section in
                            MuzzaMediaSectionView(section: section, playback: playback, isSimilar: true)
                        }
                    }
                    ForEach(Array(orderedSections.enumerated()), id: \.offset) { _, section in
                        MuzzaMediaSectionView(
                            section: section,
                            playback: playback,
                            onOpenLibrary: { selectedTab = 2 }
                        )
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
            .onChange(of: account.profile?.name) { _ in Task { await reload() } }
        }
    }

    private func reload() async {
        let id = UUID()
        requestID = id
        isLoading = true
        loadError = nil
        defer { if requestID == id { isLoading = false } }
        do {
            let response = try await MuzzaAPI.home(hideExplicit: hideExplicit, params: selectedParams, continuation: nil)
            guard !Task.isCancelled, requestID == id else { return }
            var fresh = response.sections
            var token = response.continuation
            var seen = Set<String>()
            // Pull a few continuation pages so refresh brings the whole feed at once.
            for _ in 0..<3 {
                guard let current = token, seen.insert(current).inserted,
                      let page = try? await MuzzaAPI.home(hideExplicit: hideExplicit, params: selectedParams, continuation: current),
                      !Task.isCancelled, requestID == id else { break }
                fresh = mergedSections(fresh, preserving: page.sections)
                token = page.continuation
            }
            sections = fresh
            chips = response.chips
            loadedParams = selectedParams
            loadedExplicit = hideExplicit
            if selectedParams == nil {
                if account.profile != nil, let r = try? await MuzzaAPI.recentActivity(hideExplicit: hideExplicit) {
                    recentActivity = r.items
                }
                if let r = try? await MuzzaAPI.similar(hideExplicit: hideExplicit) { similar = r.sections }
            }
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            loadError = error.localizedDescription
        }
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

    init(playback: MuzzaPlayback, account: MuzzaAccount, showSearch: Binding<Bool>, showSettings: Binding<Bool>) {
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
        _showSearch = showSearch
        _showSettings = showSettings
    }

    var body: some View {
        NavigationStack {
            MuzzaCollapsingScrollView(title: "Explore", playback: playback, account: account, search: { showSearch = true }, settings: { showSettings = true }, onRefresh: { await reload() }) {
                LazyVStack(alignment: .leading, spacing: 26) {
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
            }
            .modifier(MuzzaPageBackground())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MuzzaCollectionRoute.self) { MuzzaCollectionView(route: $0, playback: playback) }
            .task(id: "\(hideExplicit)") { if sections.isEmpty || loadedExplicit != hideExplicit { await reload() } }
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
