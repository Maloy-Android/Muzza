import Foundation
import Shared
import SwiftUI
import UniformTypeIdentifiers
import UIKit

private struct MuzzaAlbumArtGradient: View {
    let accent: Color

    var body: some View {
        ZStack {
            Color.black
            LinearGradient(
                colors: [accent.opacity(0.45), .black],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

private struct MuzzaBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    static var writableContentTypes: [UTType] { [.json] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct MuzzaMiniPlayer: View {
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject private var timeline: MuzzaPlaybackProgress
    let open: () -> Void
    @GestureState private var dismissalDrag: CGFloat = 0
    @State private var isClearingQueue = false
    @AppStorage("muzza.accentColor") private var accentRaw = MuzzaAccent.coral.rawValue

    private var accent: Color { MuzzaAccent.selection(rawValue: accentRaw).effectiveColor }

    init(playback: MuzzaPlayback, open: @escaping () -> Void) {
        _playback = ObservedObject(wrappedValue: playback)
        _timeline = ObservedObject(wrappedValue: playback.progress)
        self.open = open
    }

    private var progress: CGFloat {
        guard timeline.duration > 0 else { return 0 }
        return min(max(CGFloat(timeline.position / timeline.duration), 0), 1)
    }

    var body: some View {
        if let item = playback.current {
            ZStack(alignment: .bottom) {
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        MuzzaArtwork(item: item, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                    .accessibilityAddTraits(.isButton)
                    Button { playback.toggleLike(item) } label: {
                        Image(systemName: playback.isLiked(item) ? "heart.fill" : "heart")
                    }
                    .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                    .accessibilityLabel(playback.isLiked(item) ? "Remove like" : "Like")
                    Button { playback.toggle() } label: {
                        if playback.isLoadingAudio {
                            ProgressView().frame(width: 24, height: 24)
                        } else {
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                .frame(width: 24, height: 24)
                        }
                    }
                    .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                    Button { playback.next() } label: {
                        Image(systemName: "forward.end.fill")
                            .frame(width: 24, height: 24)
                    }
                    .disabled(!playback.canAdvance)
                    .accessibilityLabel("Next")
                }
                .padding(10)
                .padding(.bottom, 2)

                GeometryReader { geometry in
                    Rectangle()
                        .fill(accent)
                        .frame(width: geometry.size.width * progress, height: 2)
                }
                .frame(height: 2)
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .offset(y: isClearingQueue ? 92 : dismissalDrag)
            .scaleEffect(1 - min(dismissalDrag, 100) / 1200)
            .opacity(isClearingQueue ? 0 : 1)
            .animation(.interactiveSpring(response: 0.32, dampingFraction: 0.84), value: dismissalDrag)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isClearingQueue)
            .padding(.horizontal)
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .updating($dismissalDrag) { value, state, _ in
                        guard value.translation.height > 0,
                              value.translation.height > abs(value.translation.width) else { return }
                        state = value.translation.height
                    }
                    .onEnded { value in
                        guard value.translation.height > 64,
                              value.translation.height > abs(value.translation.width) else { return }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            isClearingQueue = true
                        }
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 180_000_000)
                            if playback.current?.id == item.id {
                                playback.clearQueue()
                            }
                        }
                    }
            )
            .accessibilityAction(named: "Clear player") { playback.clearQueue() }
            .onChange(of: playback.current?.id) { _ in
                isClearingQueue = false
            }
        }
    }
}

struct MuzzaPlayerView: View {
    @Environment(\.dismiss) private var dismissScreen
    @ObservedObject var playback: MuzzaPlayback
    @State private var navigationDestination: MuzzaCollectionRoute?
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showSleepTimerOptions = false
    @State private var showPlayerMenu = false
    @State private var rotationAngle: Double = 0
    @AppStorage("muzza.accentColor") private var accentRaw = MuzzaAccent.coral.rawValue
    @AppStorage("muzza.playerBackgroundStyle") private var playerBackgroundStyle = "default"

    private var usesArtworkBackground: Bool {
        ["gradient", "blur", "blurMotion"].contains(playerBackgroundStyle)
    }
    private var accent: Color {
        usesArtworkBackground && MuzzaAccent.selection(rawValue: accentRaw) == .adaptive
            ? .white : MuzzaAccent.selection(rawValue: accentRaw).effectiveColor
    }
    private var playerForeground: Color { usesArtworkBackground ? .white : .primary }
    private var playerSecondaryForeground: Color { usesArtworkBackground ? .white.opacity(0.7) : .secondary }
    private var playerContainer: Color { usesArtworkBackground ? .white.opacity(0.15) : Color(.secondarySystemFill) }

    init(playback: MuzzaPlayback) {
        _playback = ObservedObject(wrappedValue: playback)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 28) {
                        HStack {
                            Button { dismissScreen() } label: { Image(systemName: "chevron.down").font(.title3.bold()) }
                                .accessibilityLabel("Close player")
                            Spacer()
                            Text(LocalizedStringKey(playback.queueTitle ?? "Now playing"))
                                .font(.headline).lineLimit(1)
                            Spacer()
                            Button { showQueue = true } label: {
                                Image(systemName: "list.bullet").font(.title3)
                                    .foregroundStyle(accent)
                            }
                            .accessibilityLabel("Queue")
                        }
                        if let item = playback.current {
                            MuzzaArtwork(item: item, size: max(0, min(geometry.size.width - 48, 420)))
                                .padding(.vertical, 12)
                                .accessibilityAction(named: "Previous track") { playback.previous() }
                                .accessibilityAction(named: "Next track") {
                                    if playback.canAdvance { playback.next() }
                                }
                            HStack(alignment: .center) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if let album = item.album {
                                        Button {
                                            navigationDestination = MuzzaCollectionRoute(item: collectionItem(
                                                id: album.id, title: album.title, subtitle: item.subtitle,
                                                thumbnail: item.thumbnail, kind: "album"
                                            ))
                                        } label: {
                                            Text(item.title).font(.title2.bold()).lineLimit(2)
                                                .foregroundStyle(playerForeground)
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        Text(item.title).font(.title2.bold()).lineLimit(2)
                                    }
                                    artistLinks(for: item)
                                }
                                Spacer()
                                Button { playback.toggleLike(item) } label: {
                                    Image(systemName: playback.isLiked(item) ? "heart.fill" : "heart")
                                        .font(.title2)
                                }
                                .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                                .accessibilityLabel(playback.isLiked(item) ? "Remove like" : "Like")
                                Button { showPlayerMenu = true } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.title2)
                                        .foregroundStyle(accent)
                                        .frame(width: 36, height: 36)
                                        .background(playerContainer)
                                        .clipShape(Circle())
                                }
                                .accessibilityLabel("Player menu")
                            }
                            if let playbackError = playback.playbackError {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("Playback error", systemImage: "exclamationmark.triangle.fill")
                                        .font(.subheadline.weight(.semibold))
                                    Text(playbackError)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    HStack {
                                        Button("Retry") { playback.retryCurrentPlayback() }
                                        Spacer()
                                        Button("Dismiss") { playback.playbackError = nil }
                                    }
                                    .font(.footnote.weight(.semibold))
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(playerContainer, in: RoundedRectangle(cornerRadius: 12))
                            }
                            MuzzaPlayerSlider(playback: playback, accent: accent, secondary: playerSecondaryForeground)
                            HStack {
                                Button { playback.toggleShuffle() } label: {
                                    Image(systemName: "shuffle").font(.title3)
                                        .foregroundStyle(playback.isShuffling ? accent : playerSecondaryForeground)
                                }
                                .accessibilityLabel("Shuffle")
                                .accessibilityValue(playback.isShuffling ? "On" : "Off")
                                Spacer(minLength: 12)
                                Button { playback.previous() } label: {
                                    Image(systemName: "backward.end.fill").font(.title2)
                                }
                                .accessibilityLabel("Previous")
                                Spacer(minLength: 12)
                                Button { playback.toggle() } label: {
                                    Group {
                                        if playback.isLoadingAudio {
                                            ProgressView()
                                        } else {
                                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                                                .font(.title)
                                        }
                                    }
                                    .frame(width: 72, height: 72)
                                    .background(playerContainer).clipShape(Circle())
                                }
                                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                                Spacer(minLength: 12)
                                Button { playback.next() } label: {
                                    if playback.isLoadingRadio && playback.queueIndex == playback.queue.count - 1 {
                                        ProgressView().frame(width: 24, height: 24)
                                    } else {
                                        Image(systemName: "forward.end.fill").font(.title2)
                                    }
                                }
                                .disabled(!playback.canAdvance)
                                .accessibilityLabel("Next")
                                Spacer(minLength: 12)
                                Button { playback.cycleRepeat() } label: {
                                    Image(systemName: playback.repeatMode == .one ? "repeat.1" : "repeat")
                                        .font(.title3)
                                        .foregroundStyle(playback.repeatMode == .off ? playerSecondaryForeground : accent)
                                }
                                .accessibilityLabel("Repeat")
                                .accessibilityValue(Text(LocalizedStringKey(playback.repeatMode.rawValue.capitalized)))
                            }
                            HStack(spacing: 16) {
                                Button { showQueue = true } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: "list.bullet")
                                        Text("Queue").font(.caption2)
                                    }
                                    .foregroundStyle(accent)
                                }
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(playerContainer)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .buttonStyle(.plain)
                                .accessibilityLabel("Queue")
                                Button { showSleepTimerOptions = true } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: "moon.zzz")
                                        Text(playback.sleepTimerActive
                                             ? timeText(playback.sleepTimerRemaining) : "Sleep timer")
                                            .font(.caption2)
                                    }
                                    .foregroundStyle(accent)
                                }
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(playerContainer)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .buttonStyle(.plain)
                                .accessibilityLabel("Sleep timer")
                                Button { showLyrics = true } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: "text.alignleft")
                                        Text("Lyrics").font(.caption2)
                                    }
                                    .foregroundStyle(accent)
                                }
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(playerContainer)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .buttonStyle(.plain)
                                .accessibilityLabel("Lyrics")
                            }
                        } else {
                            MuzzaEmptyView(symbol: "music.note", message: "No song selected.")
                        }
                    }
                    .padding(24)
                    .foregroundStyle(playerForeground)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                }
                .background(
                    Group {
                        if playerBackgroundStyle == "gradient", playback.current != nil {
                            MuzzaAlbumArtGradient(accent: accent)
                        } else if playerBackgroundStyle == "blur", let item = playback.current, let url = URL(string: item.thumbnail) {
                            ZStack {
                                AsyncImage(url: url) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Color(.secondarySystemBackground)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .blur(radius: 60)
                                .ignoresSafeArea()
                                Color.black.opacity(0.55).ignoresSafeArea()
                                LinearGradient(
                                    colors: [MuzzaAccent.stored.effectiveColor.opacity(0.35), .clear],
                                    startPoint: .top, endPoint: .bottom
                                )
                                .ignoresSafeArea()
                            }
                        } else if playerBackgroundStyle == "blurMotion", let item = playback.current, let url = URL(string: item.thumbnail) {
                            ZStack {
                                AsyncImage(url: url) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Color(.secondarySystemBackground)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .blur(radius: 60)
                                .rotationEffect(.degrees(rotationAngle))
                                .animation(.linear(duration: 100).repeatForever(autoreverses: false), value: rotationAngle)
                                .onAppear { rotationAngle = 360 }
                                .ignoresSafeArea()
                                Color.black.opacity(0.55).ignoresSafeArea()
                                LinearGradient(
                                    colors: [MuzzaAccent.stored.effectiveColor.opacity(0.35), .clear],
                                    startPoint: .top, endPoint: .bottom
                                )
                                .ignoresSafeArea()
                            }
                        } else if usesArtworkBackground {
                            Color.black.ignoresSafeArea()
                        } else {
                            LinearGradient(
                                colors: [Color(.secondarySystemBackground), Color(.systemBackground)],
                                startPoint: .top, endPoint: .bottom
                            )
                        }
                    }
                )
            }
            .toolbar(.hidden, for: .navigationBar)
            .tint(accent)
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    guard value.translation.height > 120,
                          value.translation.height > abs(value.translation.width) else { return }
                    dismissScreen()
                }
        )
        .fullScreenCover(isPresented: $showQueue) { MuzzaQueueView(playback: playback).muzzaTint() }
        .fullScreenCover(isPresented: $showLyrics) { MuzzaLyricsView(playback: playback).muzzaTint() }
        .fullScreenCover(item: $navigationDestination) { destination in
            MuzzaCollectionScreenCover(route: destination, playback: playback).muzzaTint()
        }
        .confirmationDialog("Sleep timer", isPresented: $showSleepTimerOptions) {
            Button("15 minutes") { playback.startSleepTimer(minutes: 15) }
            Button("30 minutes") { playback.startSleepTimer(minutes: 30) }
            Button("45 minutes") { playback.startSleepTimer(minutes: 45) }
            Button("60 minutes") { playback.startSleepTimer(minutes: 60) }
            Button("End of current song") { playback.startSleepTimerAtEndOfSong() }
            if playback.sleepTimerActive {
                Button("Cancel timer", role: .destructive) { playback.cancelSleepTimer() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showPlayerMenu) {
            MuzzaCurrentPlayerActionsView(playback: playback).muzzaTint()
        }
    }

    private func timeText(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0:00" }
        let seconds = Int(value)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    @ViewBuilder
    private func artistLinks(for item: MuzzaLiveItem) -> some View {
        let artists = item.artists ?? []
        if artists.isEmpty {
            Text(item.subtitle).foregroundStyle(playerSecondaryForeground).lineLimit(1)
        } else {
            HStack(spacing: 4) {
                ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                    if let id = artist.id {
                        Button {
                            navigationDestination = MuzzaCollectionRoute(item: collectionItem(
                                id: id, title: artist.name, subtitle: "Artist",
                                thumbnail: artist.thumbnail ?? "", kind: "artist"
                            ))
                        } label: {
                            Text(artist.name).foregroundStyle(playerSecondaryForeground)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(artist.name).foregroundStyle(playerSecondaryForeground)
                    }
                    if index < artists.count - 1 { Text(", ").foregroundStyle(playerSecondaryForeground) }
                }
            }
            .lineLimit(1)
        }
    }

    private func collectionItem(
        id: String, title: String, subtitle: String, thumbnail: String, kind: String
    ) -> MuzzaLiveItem {
        MuzzaLiveItem(
            id: id, title: title, subtitle: subtitle, thumbnail: thumbnail, kind: kind,
            params: nil, explicit: false, duration: nil, entryId: nil, downloadPath: nil,
            remoteLiked: nil
        )
    }
}

private struct MuzzaCurrentPlayerActionsView: View {
    @Environment(\.dismiss) private var dismissScreen
    @ObservedObject var playback: MuzzaPlayback

    var body: some View {
        Group {
            if let item = playback.current {
                MuzzaPlayerActionsView(item: item, playback: playback)
            } else {
                Color.clear.onAppear { dismissScreen() }
            }
        }
    }
}

private struct MuzzaPlayerActionsView: View {
    let item: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback
    @State private var showSleepTimerOptions = false
    @State private var confirmation: MuzzaConfirmationRequest?
    @State private var navigationDestination: MuzzaCollectionRoute?
    @AppStorage("muzza.accentColor") private var accentRaw = MuzzaAccent.coral.rawValue

    private var accent: Color { MuzzaAccent.selection(rawValue: accentRaw).effectiveColor }

    var body: some View {
        NavigationStack {
            List {
                Section("Queue") {
                    NavigationLink {
                        MuzzaQueueView(playback: playback)
                    } label: {
                        Label("Queue", systemImage: "list.bullet")
                            .foregroundStyle(accent)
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
                }

                Section("Playback") {
                    HStack {
                        Label("Playback speed", systemImage: "speedometer")
                        Spacer()
                        Slider(
                            value: Binding(
                                get: { playback.playbackRate },
                                set: { playback.setPlaybackRate($0) }
                            ),
                            in: 0.5...2.0,
                            step: 0.05
                        )
                        .frame(width: 150)
                        Text(String(format: "%.2gx", playback.playbackRate))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        showSleepTimerOptions = true
                    } label: {
                        HStack {
                            Label("Sleep timer", systemImage: "moon.zzz")
                            Spacer()
                            if playback.sleepTimerActive {
                                Text(timeText(playback.sleepTimerRemaining))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack {
                        Label("Volume", systemImage: playback.volume == 0 ? "speaker.slash" : "speaker.wave.2")
                        Slider(
                            value: Binding(
                                get: { playback.volume },
                                set: { playback.setVolume($0) }
                            ),
                            in: 0...1
                        )
                        .accessibilityLabel("Volume")
                    }
                }

                if !MuzzaLocalLibrary.isLocal(item) {
                    Section("Track") {
                        Button {
                            playback.startRadio(item)
                        } label: {
                            Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
                        }
                        if let url = URL(string: "https://music.youtube.com/watch?v=\(item.id)") {
                            ShareLink(item: url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button {
                            if playback.isInLibrary(item) {
                                confirmation = MuzzaConfirmationRequest(
                                    title: "Remove from library?",
                                    message: Text(item.title),
                                    confirmTitle: "Remove"
                                ) {
                                    if playback.isInLibrary(item) { playback.toggleSongLibrary(item) }
                                }
                            } else {
                                playback.toggleSongLibrary(item)
                            }
                        } label: {
                            Label(
                                playback.isInLibrary(item) ? "Remove from library" : "Add to library",
                                systemImage: playback.isInLibrary(item) ? "bookmark.slash" : "bookmark"
                            )
                        }
                        .disabled(!playback.libraryLoaded || playback.isLibraryBusy)
                        if playback.isDownloaded(item) {
                            Button(role: .destructive) {
                                confirmation = MuzzaConfirmationRequest(
                                    title: "Remove download?",
                                    message: Text(item.title),
                                    confirmTitle: "Remove"
                                ) {
                                    Task { _ = await playback.removeDownload(item) }
                                }
                            } label: {
                                Label("Remove download", systemImage: "arrow.down.circle")
                            }
                            .disabled(playback.isLibraryBusy)
                        } else {
                            Button {
                                playback.download(item)
                            } label: {
                                Label(
                                    playback.downloading.contains(item.id) ? "Downloading…" : "Download / cache",
                                    systemImage: "arrow.down.circle"
                                )
                            }
                            .disabled(!playback.libraryLoaded || playback.isLibraryBusy || playback.downloading.contains(item.id))
                        }
                    }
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

                if !playback.playlists.isEmpty {
                    Section("Playlist") {
                        Button {
                            playback.presentAddToPlaylist(for: [item])
                        } label: {
                            Label("Add to playlist", systemImage: "text.badge.plus")
                        }
                        .disabled(playback.isLibraryBusy)
                    }
                }
            }
            .fullScreenCover(item: $navigationDestination) { destination in
                MuzzaCollectionScreenCover(route: destination, playback: playback)
            }
            .navigationTitle("Player menu")
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismissScreen() }
                }
            }
            .confirmationDialog("Sleep timer", isPresented: $showSleepTimerOptions) {
                Button("15 minutes") { playback.startSleepTimer(minutes: 15) }
                Button("30 minutes") { playback.startSleepTimer(minutes: 30) }
                Button("45 minutes") { playback.startSleepTimer(minutes: 45) }
                Button("60 minutes") { playback.startSleepTimer(minutes: 60) }
                Button("End of current song") { playback.startSleepTimerAtEndOfSong() }
                if playback.sleepTimerActive {
                    Button("Cancel timer", role: .destructive) { playback.cancelSleepTimer() }
                }
                Button("Cancel", role: .cancel) {}
            }
            .muzzaConfirmation(request: $confirmation)
        }
    }

    @Environment(\.dismiss) private var dismissScreen

    private func collectionItem(
        id: String, title: String, subtitle: String, thumbnail: String, kind: String
    ) -> MuzzaLiveItem {
        MuzzaLiveItem(
            id: id, title: title, subtitle: subtitle, thumbnail: thumbnail, kind: kind,
            params: nil, explicit: false, duration: nil, entryId: nil, downloadPath: nil,
            remoteLiked: nil
        )
    }

    private func timeText(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0:00" }
        let seconds = Int(value)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct MuzzaQueueView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: MuzzaPlayback
    @State private var confirmation: MuzzaConfirmationRequest?
    @State private var draggedEntry: UUID?

    var body: some View {
        ScrollViewReader { proxy in
            NavigationStack {
                List {
                    ForEach(playback.queueEntries) { entry in
                        MuzzaSongRow(
                            item: entry.item, playback: playback, queue: playback.queue,
                            queueIndex: entry.index, usesCurrentQueue: true
                        )
                        .padding(.trailing, entry.index == playback.queueIndex ? 24 : 0)
                        .overlay(alignment: .trailing) {
                            if entry.index == playback.queueIndex {
                                Image(systemName: "speaker.wave.2.fill").foregroundStyle(MuzzaAccent.stored.effectiveColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .onAppear { playback.loadMoreRadioIfNeeded(appearingAt: entry.index) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if entry.index != playback.queueIndex {
                                Button(role: .destructive) {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Remove from queue?",
                                        message: Text("Remove “\(entry.item.title)” from the queue?"),
                                        confirmTitle: "Remove"
                                    ) {
                                        DispatchQueue.main.async {
                                            playback.removeQueuedEntryUnlessCurrent(id: entry.id)
                                        }
                                    }
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if entry.index != playback.queueIndex && entry.index != playback.queueIndex + 1 {
                                Button {
                                    playback.promoteQueueEntry(id: entry.id)
                                } label: {
                                    Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward")
                                }
                                .tint(MuzzaAccent.stored.effectiveColor)
                            }
                        }
                        .onDrag {
                            draggedEntry = entry.id
                            return NSItemProvider(object: entry.id.uuidString as NSString)
                        }
                        .onDrop(
                            of: [UTType.text],
                            delegate: MuzzaQueueDropDelegate(
                                targetID: entry.id, draggedID: $draggedEntry, playback: playback
                            )
                        )
                    }
                    if playback.isLoadingRadio {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .navigationTitle(LocalizedStringKey(playback.queueTitle ?? "Queue"))
                .toolbar(.visible, for: .navigationBar)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        if !playback.queue.isEmpty {
                            Menu {
                                Button("Remove Played") {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Remove played tracks?",
                                        message: Text("Played tracks will be removed from the queue."),
                                        confirmTitle: "Remove"
                                    ) {
                                        playback.removePlayedFromQueue()
                                    }
                                }
                                .disabled(playback.queueIndex == 0)
                                Button("Remove Upcoming") {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Remove upcoming tracks?",
                                        message: Text("Upcoming tracks will be removed from the queue."),
                                        confirmTitle: "Remove"
                                    ) {
                                        playback.removeUpcomingFromQueue()
                                    }
                                }
                                .disabled(playback.queueIndex + 1 >= playback.queue.count)
                                Button("Clear Queue", role: .destructive) {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Clear the queue?",
                                        message: Text("Playback will stop and all queued tracks will be removed."),
                                        confirmTitle: "Clear Queue"
                                    ) {
                                        playback.clearQueue()
                                        dismiss()
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .foregroundStyle(MuzzaAccent.stored.effectiveColor)
                            }
                        }
                    }
                }
                .task {
                    await Task.yield()
                    if let currentEntry = playback.queueEntries.first(where: { $0.index == playback.queueIndex }) {
                        proxy.scrollTo(currentEntry.id, anchor: .top)
                    }
                }
            }
        }
        .muzzaConfirmation(request: $confirmation)
    }

    private struct MuzzaQueueDropDelegate: DropDelegate {
        let targetID: UUID
        @Binding var draggedID: UUID?
        let playback: MuzzaPlayback

        func validateDrop(info: DropInfo) -> Bool {
            draggedID != nil
        }

        func dropEntered(info: DropInfo) {
            guard let draggedID, draggedID != targetID else { return }
            let entries = playback.queueEntries
            guard let source = entries.firstIndex(where: { $0.id == draggedID }),
                  let target = entries.firstIndex(where: { $0.id == targetID }) else { return }
            withAnimation {
                playback.moveQueue(from: IndexSet(integer: source), to: source < target ? target + 1 : target)
            }
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: .move)
        }

        func performDrop(info: DropInfo) -> Bool {
            draggedID = nil
            return true
        }
    }

}

private struct MuzzaArtworkCacheSettingsSection: View {
    private enum Action {
        case refresh
        case setLimit(Int)
        case clear
    }

    @Binding var confirmation: MuzzaConfirmationRequest?
    @State private var limitMB = -1
    @State private var sizeBytes: Int64?
    @State private var isBusy = false
    @State private var errorMessage: String?

    init(confirmation: Binding<MuzzaConfirmationRequest?>) {
        _confirmation = confirmation
    }

    var body: some View {
        Section("Artwork cache") {
            Picker("Artwork disk cache limit", selection: Binding(
                get: { limitMB },
                set: { value in Task { await update(.setLimit(value)) } }
            )) {
                Text("Off").tag(0)
                Text("Unlimited").tag(-1)
                Text("100 MB").tag(100)
                Text("250 MB").tag(250)
                Text("500 MB").tag(500)
                Text("1 GB").tag(1024)
            }
            .disabled(isBusy || sizeBytes == nil)
            if let sizeBytes {
                LabeledContent(
                    "Cached artwork size",
                    value: ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .memory)
                )
            } else if isBusy {
                ProgressView()
            } else {
                Button("Retry") { Task { await update(.refresh) } }
            }
            Button("Clear cached artwork", role: .destructive) {
                confirmation = MuzzaConfirmationRequest(
                    title: "Clear cached artwork?",
                    message: Text("Custom playlist covers and downloaded songs will be kept."),
                    confirmTitle: "Clear cached artwork"
                ) {
                    Task { await update(.clear) }
                }
            }
            .disabled(isBusy || sizeBytes == nil)
            Text("Only cached artwork is removed. Custom playlist covers and downloaded songs are kept. Artwork may be cached again as you browse.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .task { await update(.refresh) }
        .alert("Artwork cache error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @MainActor
    private func update(_ action: Action) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let (limit, size) = try await Task.detached(priority: .utility) {
                let cache = MuzzaArtworkDiskCache.shared
                switch action {
                case .refresh:
                    break
                case .setLimit(let megabytes):
                    let limit = megabytes < 0 ? Int64.max : Int64(megabytes) * 1024 * 1024
                    try cache.setLimitBytes(limit)
                case .clear:
                    try cache.clear()
                }
                return (cache.limitBytes, try cache.sizeBytes())
            }.value
            if case .clear = action {
                MuzzaArtwork.clearMemoryCache()
                MuzzaPlayback.clearNowPlayingArtworkCache()
            }
            limitMB = limit == Int64.max ? -1 : Int(limit / (1024 * 1024))
            sizeBytes = size
        } catch {
            sizeBytes = nil
            errorMessage = error.localizedDescription
        }
    }
}

struct MuzzaSettingsView: View {
    @Environment(\.dismiss) private var dismissScreen
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @AppStorage("muzza.themeMode") private var themeMode = MuzzaThemePreference.initialValue
    @AppStorage("muzza.accentColor") private var accentColor = MuzzaAccent.coral.rawValue
    @AppStorage("muzza.pureBlack") private var pureBlack = false
    @AppStorage("muzza.playerBackgroundStyle") private var playerBackgroundStyle = "default"
    @AppStorage("muzza.hideExplicit") private var hideExplicit = false
    @AppStorage("muzza.persistentQueue") private var persistentQueue = true
    @AppStorage("muzza.contentLanguage") private var contentLanguage = ""
    @AppStorage("muzza.contentCountry") private var contentCountry = ""
    @AppStorage("muzza.audioQuality") private var audioQuality = "auto"
    @AppStorage("muzza.normalizeAudio") private var normalizeAudio = false
    @AppStorage("muzza.skipSilence") private var skipSilence = false
    @AppStorage("muzza.autoplay") private var autoplay = true
    @AppStorage("muzza.autoplayBluetooth") private var autoplayBluetooth = false
    @AppStorage("muzza.autoSkipError") private var autoSkipError = false
    @AppStorage("muzza.pauseListenHistory") private var pauseListenHistory = false
    @AppStorage("muzza.pauseSearchHistory") private var pauseSearchHistory = false
    @AppStorage("muzza.cacheMemoryMB") private var cacheMemoryMB = 16
    @AppStorage("muzza.cacheDiskMB") private var cacheDiskMB = 100
    @AppStorage("muzza.audioCacheMB") private var audioCacheMB = 512
    @AppStorage("muzza.crossfadeSeconds") private var crossfadeSeconds = 0
    @State private var showListenTogether = false
    @State private var showBackupExporter = false
    @State private var showBackupImporter = false
    @State private var backupData = Data()
    @State private var backupError: String?
    @State private var isBackupBusy = false
    @State private var importPlaylistName = ""
    @State private var importSyncPlaylist = false
    @State private var confirmation: MuzzaConfirmationRequest?

    init(playback: MuzzaPlayback, account: MuzzaAccount) {
        _playback = ObservedObject(wrappedValue: playback)
        _account = ObservedObject(wrappedValue: account)
    }

    private var cachedAudioSize: String {
        ByteCountFormatter.string(
            fromByteCount: MuzzaAudioCache.totalSize,
            countStyle: .file
        )
    }

    private var cacheRemainingPercent: Int? {
        let limit = MuzzaAudioCache.limitBytes
        guard limit > 0 else { return nil }
        let remaining = max(0, limit - MuzzaAudioCache.totalSize)
        return Int((Double(remaining) / Double(limit) * 100).rounded())
    }

    private func applyContentLocale() {
        let country = contentCountry.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let language = contentLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        IosBridgeKt.configureIosLocale(
            gl: country.isEmpty ? "US" : country,
            hl: language.isEmpty ? "en" : language
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        MuzzaAccountView(account: account, playback: playback)
                    } label: {
                        Label(account.profile?.name ?? NSLocalizedString("Sign in", comment: ""), systemImage: "person.crop.circle")
                    }
                }
                Section {
                NavigationLink {
                    Form {
                    Section("Appearance") {
                        Picker("Accent color", selection: $accentColor) {
                            ForEach(MuzzaAccent.allCases, id: \.rawValue) { accent in
                                HStack {
                                    Circle().fill(accent.effectiveColor).frame(width: 12, height: 12)
                                    Text(accent.title)
                                }
                                .tag(accent.rawValue)
                            }
                        }
                        Picker("Theme", selection: $themeMode) {
                            Text("Follow system").tag("system")
                            Text("Dark").tag("dark")
                            Text("Light").tag("light")
                        }
                        Toggle("Pure black", isOn: $pureBlack)
                        Picker("Player background", selection: $playerBackgroundStyle) {
                            Text("Default").tag("default")
                            Text("Gradient").tag("gradient")
                            Text("Blur").tag("blur")
                            Text("Blur (Motion)").tag("blurMotion")
                        }
                    }
                    }
                    .navigationTitle("Appearance")
                    .toolbar(.visible, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Appearance", systemImage: "paintbrush")
                }
                NavigationLink {
                    Form {
                    Section("Content") {
                        Toggle("Hide explicit content", isOn: $hideExplicit)
                        TextField("Content language", text: $contentLanguage)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Content country", text: $contentCountry)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Text("Changes apply to content requests immediately.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .onChange(of: contentLanguage) { _ in applyContentLocale() }
                    .onChange(of: contentCountry) { _ in applyContentLocale() }
                    }
                    .navigationTitle("Content")
                    .toolbar(.visible, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Content", systemImage: "globe")
                }
                NavigationLink {
                    Form {
                    Section("Playback") {
                        Toggle("Persistent queue", isOn: $persistentQueue)
                            .onChange(of: persistentQueue) { playback.queuePreferenceChanged($0) }
                        Picker("Audio quality", selection: $audioQuality) {
                            Text("Auto").tag("auto")
                            Text("High").tag("high")
                            Text("Standard").tag("standard")
                            Text("Low").tag("low")
                        }
                        Toggle("Normalize audio", isOn: $normalizeAudio)
                        Toggle("Skip silence", isOn: $skipSilence)
                        Toggle("Autoplay", isOn: $autoplay)
                            .onChange(of: autoplay) { playback.autoplayPreferenceChanged($0) }
                        Toggle("Autoplay on Bluetooth", isOn: $autoplayBluetooth)
                        Toggle("Skip playback errors", isOn: $autoSkipError)
                        Text("Quality applies to streamed songs. Normalization uses per-track loudness; silence skipping applies to downloaded and cached songs.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Picker("Playback speed", selection: Binding(
                            get: { playback.playbackRate },
                            set: { playback.setPlaybackRate($0) }
                        )) {
                            Text("0.5x").tag(0.5)
                            Text("0.75x").tag(0.75)
                            Text("1x").tag(1.0)
                            Text("1.25x").tag(1.25)
                            Text("1.5x").tag(1.5)
                            Text("1.75x").tag(1.75)
                            Text("2x").tag(2.0)
                        }
                        Picker("Crossfade", selection: $crossfadeSeconds) {
                            Text("Off").tag(0)
                            Text("3 seconds").tag(3)
                            Text("5 seconds").tag(5)
                            Text("8 seconds").tag(8)
                            Text("12 seconds").tag(12)
                        }
                        Text("Blend the end of one song into the next.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("Recommendations") {
                        Button("Reset local recommendation state", role: .destructive) {
                            confirmation = MuzzaConfirmationRequest(
                                title: "Reset local recommendation state?",
                                message: Text("This clears the queue and local radio state. YouTube recommendations are not affected."),
                                confirmTitle: "Reset"
                            ) {
                                UserDefaults.standard.removeObject(forKey: "muzza.queue")
                                UserDefaults.standard.removeObject(forKey: "muzza.shuffle")
                                playback.clearQueue()
                                playback.message = "Local recommendation state was reset. Refresh Home to load a fresh feed."
                            }
                        }
                        Text("Resets Muzza's local radio/queue state. Account-side YouTube recommendations are controlled by YouTube Music.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    }
                    .navigationTitle("Player and audio")
                    .toolbar(.visible, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Player and audio", systemImage: "play.circle")
                }
                NavigationLink {
                    Form {
                    Section("Cache") {
                        Picker("Memory cache", selection: $cacheMemoryMB) {
                            Text("Off").tag(0)
                            Text("16 MB").tag(16)
                            Text("32 MB").tag(32)
                            Text("64 MB").tag(64)
                        }
                        Picker("Disk cache", selection: $cacheDiskMB) {
                            Text("Off").tag(0)
                            Text("100 MB").tag(100)
                            Text("250 MB").tag(250)
                            Text("500 MB").tag(500)
                        }
                        Button("Clear cached web responses", role: .destructive) {
                            confirmation = MuzzaConfirmationRequest(
                                title: "Clear cached web responses?",
                                message: Text("Downloaded songs will be kept."),
                                confirmTitle: "Clear"
                            ) {
                                URLCache.shared.removeAllCachedResponses()
                            }
                        }
                        Text("This cache is separate from songs you explicitly download.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    MuzzaArtworkCacheSettingsSection(confirmation: $confirmation)
                    Section("Audio cache") {
                        Picker("Cached songs limit", selection: $audioCacheMB) {
                            Text("Off").tag(0)
                            Text("256 MB").tag(256)
                            Text("512 MB").tag(512)
                            Text("1 GB").tag(1024)
                            Text("2 GB").tag(2048)
                        }
                        LabeledContent("Cached songs", value: "\(playback.cachedSongs.count)")
                        LabeledContent("Cached audio size", value: cachedAudioSize)
                        if let cacheRemainingPercent {
                            LabeledContent("Cache remaining", value: "\(cacheRemainingPercent)%")
                            ProgressView(value: Double(cacheRemainingPercent), total: 100)
                        } else {
                            LabeledContent("Cache remaining", value: NSLocalizedString("Off", comment: ""))
                        }
                        Button("Clear cached songs", role: .destructive) {
                            confirmation = MuzzaConfirmationRequest(
                                title: "Clear cached songs?",
                                message: Text("Downloaded songs will be kept."),
                                confirmTitle: "Clear cached songs"
                            ) {
                                MuzzaAudioCache.clear()
                            }
                        }
                        Text("Songs you play are kept on disk so they replay without a connection. They appear in the Cached auto playlist.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("Downloads") {
                        Text("Keep Muzza open while a song is downloading.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    }
                    .navigationTitle("Storage")
                    .toolbar(.visible, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Storage", systemImage: "internaldrive")
                }
                NavigationLink {
                    Form {
                    Section("Privacy") {
                        Toggle("Pause listening history", isOn: $pauseListenHistory)
                        Toggle("Pause search history", isOn: $pauseSearchHistory)
                        Button("Clear listening history", role: .destructive) {
                            confirmation = MuzzaConfirmationRequest(
                                title: "Clear listening history?",
                                message: Text("Your local listening history and statistics will be removed."),
                                confirmTitle: "Clear history"
                            ) {
                                Task { _ = await playback.clearHistory() }
                            }
                        }
                        Button("Clear search history", role: .destructive) {
                            confirmation = MuzzaConfirmationRequest(
                                title: "Clear search history?",
                                message: Text("Your saved searches will be removed."),
                                confirmTitle: "Clear history"
                            ) {
                                Task { await MuzzaAPI.deleteSearchHistory(id: "") }
                            }
                        }
                    }
                    }
                    .navigationTitle("Privacy")
                    .toolbar(.visible, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Privacy", systemImage: "lock")
                }
                NavigationLink {
                    Form {
                    Section("Backup & Import") {
                        Button("Export library backup") {
                            guard !isBackupBusy else { return }
                            isBackupBusy = true
                            Task {
                                defer { isBackupBusy = false }
                                do {
                                    backupData = try await playback.exportBackup()
                                    showBackupExporter = true
                                } catch {
                                    backupError = error.localizedDescription
                                }
                            }
                        }
                        .disabled(isBackupBusy)
                        Button("Import backup, M3U or Spotify export") {
                            showBackupImporter = true
                        }
                        .disabled(isBackupBusy)
                        Text("Backup includes queue, preferences and cached library metadata. Spotify imports support exported JSON/CSV track metadata and match tracks through Muzza.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    }
                    .navigationTitle("Backup & Import")
                    .toolbar(.visible, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Backup & Import", systemImage: "arrow.up.arrow.down.circle")
                }
                    Button { showListenTogether = true } label: {
                        Label("Listen Together", systemImage: "person.2.wave.2")
                    }
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Link("GitHub", destination: URL(string: "https://github.com/Maloy-Android/Muzza")!)
                    NavigationLink {
                        MuzzaAboutView()
                    } label: {
                        Label("About", systemImage: "info.circle")
                    }
                }
            }
            .onChange(of: cacheMemoryMB) { _ in MuzzaCacheSettings.apply() }
            .onChange(of: cacheDiskMB) { _ in MuzzaCacheSettings.apply() }
            .onChange(of: crossfadeSeconds) { _ in playback.crossfadeSettingChanged() }
            .onChange(of: normalizeAudio) { _ in playback.normalizationPreferenceChanged() }
            .fullScreenCover(isPresented: $showListenTogether) { MuzzaListenTogetherView(playback: playback, account: account).muzzaTint() }
            .navigationTitle("Settings")
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismissScreen() }
                        .disabled(isBackupBusy)
                }
            }
            .fileExporter(
                isPresented: $showBackupExporter,
                document: MuzzaBackupDocument(data: backupData),
                contentType: .json,
                defaultFilename: "Muzza-Backup-\(Self.dateStamp).muzza.json"
            ) { _ in }
            .fileImporter(
                isPresented: $showBackupImporter,
                allowedContentTypes: [.json, .plainText, .commaSeparatedText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first,
                          url.startAccessingSecurityScopedResource() else {
                        backupError = "The selected file could not be accessed."
                        return
                    }
                    defer { url.stopAccessingSecurityScopedResource() }
                    guard let data = try? Data(contentsOf: url) else {
                        backupError = "The selected file could not be read."
                        return
                    }
                    isBackupBusy = true
                    Task {
                        defer { isBackupBusy = false }
                        let restored: Bool
                        if url.pathExtension.lowercased() == "m3u"
                            || url.pathExtension.lowercased() == "m3u8" {
                            restored = await playback.importM3U(data)
                        } else if url.pathExtension.lowercased() == "csv" {
                            restored = await playback.importPlaylistExport(data)
                        } else if url.pathExtension.lowercased() == "json" {
                            let jsonObject = try? JSONSerialization.jsonObject(with: data)
                            var isBackup = false
                            if let object = jsonObject as? [String: Any],
                               let formatVersion = object["formatVersion"] as? Int {
                                isBackup = formatVersion == 1
                            }
                            if isBackup {
                                restored = await playback.importBackup(data)
                            } else {
                                restored = await playback.importPlaylistExport(data)
                            }
                        } else {
                            restored = await playback.importBackup(data)
                        }
                        if !restored && playback.message == nil {
                            backupError = "The selected backup or M3U file could not be imported."
                        }
                    }
                case .failure(let error):
                    backupError = error.localizedDescription
                }
            }
            .alert("Import or export failed", isPresented: Binding(
                get: { backupError != nil },
                set: { if !$0 { backupError = nil } }
            )) {
                Button("OK", role: .cancel) { backupError = nil }
            } message: {
                Text(backupError ?? "")
            }
            .fullScreenCover(isPresented: $playback.showImportPlaylistDialog, onDismiss: {
                importPlaylistName = ""
                importSyncPlaylist = false
            }) {
                MuzzaImportPlaylistDialog(
                    playback: playback,
                    account: account,
                    songs: playback.importedM3USongs,
                    playlistName: $importPlaylistName,
                    syncPlaylist: $importSyncPlaylist,
                    onDismiss: {
                        playback.showImportPlaylistDialog = false
                        importPlaylistName = ""
                        importSyncPlaylist = false
                    }
                )
            }
        }
        .interactiveDismissDisabled(isBackupBusy)
        .muzzaConfirmation(request: $confirmation)
    }

    private struct MuzzaAboutView: View {
        private var appIcon: UIImage? {
            guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
                  let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let names = primary["CFBundleIconFiles"] as? [String],
                  let name = names.last else { return nil }
            return UIImage(named: name)
        }

        var body: some View {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Group {
                            if let appIcon {
                                Image(uiImage: appIcon)
                                    .resizable()
                                    .scaledToFit()
                            } else {
                                Image(systemName: "music.note")
                                    .resizable()
                                    .scaledToFit()
                                    .padding(22)
                                    .foregroundStyle(Color.accentColor)
                                    .background(Color.accentColor.opacity(0.12))
                            }
                        }
                        .frame(width: 90, height: 90)
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .accessibilityHidden(true)
                        Text("Muzza").font(.title2.bold())
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !version.isEmpty {
                            Text(version).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text("A music app for listening, discovering and collecting songs.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }

                Section {
                    aboutLink("My Telegram channel", subtitle: "A channel about my life", icon: "person.crop.circle", url: "https://t.me/maloybegoniadev")
                    aboutLink("Website", subtitle: "Official website", icon: "globe", url: "https://muzza.infinityfreeapp.com")
                    aboutLink("Official channel", subtitle: "Muzza news and development", icon: "paperplane", url: "https://t.me/appmuzzaupdatesnews")
                }

                Section {
                    DisclosureGroup {
                        aboutLink("Boosty", subtitle: "Support Muzza development", icon: "heart", url: "https://boosty.to/maloybegonia/donate")
                        aboutLink("T-BANK", subtitle: "Support Muzza development", icon: "creditcard", url: "https://www.tbank.ru/cf/1WDQfqCFiNn")
                    } label: {
                        aboutLabel("Donate", subtitle: "Support Muzza development", icon: "heart")
                    }
                    aboutLink("Source code", subtitle: "Explore the app's source code", icon: "chevron.left.forwardslash.chevron.right", url: "https://github.com/Maloy-Android/Muzza")
                    aboutLink("Issues", subtitle: "Report bugs or problems", icon: "ladybug", url: "https://github.com/Maloy-Android/Muzza/issues")
                    DisclosureGroup {
                        aboutLink("Telegram", subtitle: "Contact the developer", icon: "paperplane", url: "https://t.me/MaloyBegonia")
                        aboutLink("WhatsApp", subtitle: "Contact the developer", icon: "message", url: "https://wa.me/9022340312")
                    } label: {
                        aboutLabel("Help", subtitle: "Contact the developer", icon: "questionmark.circle")
                    }
                }

                Section("Developer") {
                    Link(destination: URL(string: "https://github.com/Maloy-Android")!) {
                        HStack(spacing: 16) {
                            AsyncImage(url: URL(string: "https://avatars.githubusercontent.com/u/177887593?s=400&u=f142ae1721c32c43c955bb53a46ab0e97e717148&v=4")) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Image(systemName: "person.crop.circle.fill")
                                    .resizable()
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 60, height: 60)
                            .clipShape(Circle())
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Maloy-Android (@MaloyBegonia)")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("Beginner developer from Russia working with Java, Kotlin, Makefile, Linux, web design and ROM builds.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }

                Section {
                    aboutLink("Contribute", subtitle: "Help improve Muzza", icon: "puzzlepiece.extension", url: "https://github.com/Maloy-Android/Muzza/pulls")
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
        }

        private func aboutLink(_ title: LocalizedStringKey, subtitle: LocalizedStringKey, icon: String, url: String) -> some View {
            Link(destination: URL(string: url)!) {
                aboutLabel(title, subtitle: subtitle, icon: icon)
            }
        }

        private func aboutLabel(_ title: LocalizedStringKey, subtitle: LocalizedStringKey, icon: String) -> some View {
            HStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private static var dateStamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}

struct MuzzaImportPlaylistDialog: View {
    @Environment(\.dismiss) private var dismissScreen
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    let songs: [MuzzaLiveItem]
    @Binding var playlistName: String
    @Binding var syncPlaylist: Bool
    let onDismiss: () -> Void
    @State private var showCreateDialog = false
    @State private var isSaving = false
    @State private var selectedPlaylist: MuzzaLiveItem?
    @State private var nextSongIndex = 0
    @State private var activeScope: String?
    @State private var showAddConfirmation = false
    @State private var confirmationMessage = ""

    var addablePlaylists: [MuzzaLiveItem] {
        playback.playlists
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showCreateDialog = true
                    } label: {
                        HStack {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(Color.accentColor)
                            Text("Create playlist")
                        }
                    }
                    .disabled(isSaving || playback.isLibraryBusy)
                }

                Section("Playlists") {
                    if addablePlaylists.isEmpty {
                        Text("No playlists available.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(addablePlaylists) { playlist in
                            Button {
                                guard !isSaving else { return }
                                selectedPlaylist = playlist
                                nextSongIndex = 0
                                activeScope = playback.accountScope
                                addSongs(allowFirstDuplicate: false)
                            } label: {
                                HStack {
                                    MuzzaArtwork(item: playlist, size: 32)
                                        .frame(width: 32, height: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        Text(playlist.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isSaving || playback.isLibraryBusy)
                        }
                    }
                }
            }
            .navigationTitle("Add to playlist")
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismissScreen()
                        onDismiss()
                    }
                    .disabled(isSaving)
                }
            }
            .fullScreenCover(isPresented: $showCreateDialog) {
                MuzzaCreatePlaylistDialog(
                    playback: playback,
                    account: account,
                    songs: songs,
                    playlistName: $playlistName,
                    syncPlaylist: $syncPlaylist,
                    onDismiss: {
                        showCreateDialog = false
                        playback.showImportPlaylistDialog = false
                        onDismiss()
                    }
                )
            }
            .confirmationDialog(confirmationMessage, isPresented: $showAddConfirmation, titleVisibility: .visible) {
                Button("Add anyway") { addSongs(allowFirstDuplicate: true) }
                Button("Cancel", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func addSongs(allowFirstDuplicate: Bool) {
        guard let playlist = selectedPlaylist, !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            var allowDuplicate = allowFirstDuplicate
            do {
                while nextSongIndex < songs.count {
                    guard playback.accountScope == activeScope else {
                        throw MuzzaAPIError.requestFailed("The account changed while updating the playlist.")
                    }
                    try await playback.add(songs[nextSongIndex], to: playlist, allowDuplicate: allowDuplicate)
                    nextSongIndex += 1
                    allowDuplicate = false
                }
                dismissScreen()
                onDismiss()
            } catch MuzzaAPIError.duplicateSong {
                confirmationMessage = NSLocalizedString("This song is already in the playlist.", comment: "")
                showAddConfirmation = true
            } catch MuzzaAPIError.playlistDuplicateCheckUnavailable {
                confirmationMessage = NSLocalizedString(
                    "Could not check the complete original playlist for duplicates. Add this song anyway?", comment: ""
                )
                showAddConfirmation = true
            } catch {
                playback.message = error.localizedDescription
            }
        }
    }
}

private struct MuzzaCreatePlaylistDialog: View {
    @Environment(\.dismiss) private var dismissScreen
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    let songs: [MuzzaLiveItem]
    @Binding var playlistName: String
    @Binding var syncPlaylist: Bool
    let onDismiss: () -> Void
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Playlist name", text: $playlistName)
                    .textInputAutocapitalization(.words)
                if account.profile != nil {
                    Toggle("Sync with YouTube Music", isOn: $syncPlaylist)
                    Text(syncPlaylist
                         ? "This playlist will be created in your YouTube Music account."
                         : "The playlist is stored on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(isSaving)
            .navigationTitle("Create playlist")
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismissScreen()
                        onDismiss()
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        guard !isSaving else { return }
                        let name = playlistName
                        let shouldSync = syncPlaylist && account.profile != nil
                        isSaving = true
                        Task {
                            defer { isSaving = false }
                            let succeeded = await playback.createPlaylist(name, syncToYouTube: shouldSync)
                            if succeeded {
                                if let newPlaylist = playback.playlists.first(where: { $0.title == name }) {
                                    do {
                                        for song in songs {
                                            try await playback.add(song, to: newPlaylist, allowDuplicate: false)
                                        }
                                    } catch {
                                        playback.message = error.localizedDescription
                                    }
                                }
                                dismissScreen()
                                onDismiss()
                            }
                        }
                    }
                    .disabled(isSaving || playback.isLibraryBusy
                              || playlistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }
}
