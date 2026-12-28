import SwiftUI
import UIKit

struct MuzzaSongRecognitionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var playback: MuzzaPlayback
    let onSearch: (String) -> Void
    @StateObject private var recognition = MuzzaSongRecognitionViewModel()
    @State private var pulse = false
    @State private var statusIndex = 0
    @State private var confirmation: MuzzaConfirmationRequest?
    @State private var navigationDestination: MuzzaCollectionRoute?
    @State private var selectingRecent = false
    @State private var selectedRecentIDs = Set<String>()

    private let searchingMessages: [LocalizedStringKey] = [
        "Listening to music nearby", "Just a little longer…",
        "Looking for a match…", "This might be a rare song…"
    ]

    var body: some View {
        NavigationStack {
            Group {
                switch recognition.state {
                case .idle:
                    ready
                case .matches(let songs):
                    results(songs)
                case .failed(let message):
                    status(
                        symbol: "mic.slash",
                        title: "Song recognition failed",
                        detail: message,
                        buttonTitle: "Try again",
                        action: recognition.start
                    )
                case .permissionDenied:
                    status(
                        symbol: "mic.slash",
                        title: "Microphone access needed",
                        detail: "Microphone access is required to recognize songs.",
                        buttonTitle: "Open Settings",
                        action: openSettings
                    )
                case .noMatch:
                    status(
                        symbol: "waveform",
                        title: "No song found",
                        detail: "Try again in a quieter place or move closer to the music.",
                        buttonTitle: "Try again",
                        action: recognition.start
                    )
                case .requestingPermission:
                    ProgressView("Requesting microphone access…")
                case .listening:
                    listening
                case .recognizing:
                    listening
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
            .navigationTitle(recognition.state.isResults ? "Song found" : "Recognize song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        recognition.stop()
                        dismiss()
                    }
                }
            }
            .onAppear { recognition.refreshRecentMetadata() }
            .onDisappear { recognition.stop() }
            .onChange(of: recognition.state) { _ in
                selectingRecent = false
                selectedRecentIDs.removeAll()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { recognition.becameActive() } else { recognition.stop() }
            }
            .muzzaConfirmation(request: $confirmation)
            .fullScreenCover(item: $navigationDestination) { destination in
                MuzzaCollectionScreenCover(route: destination, playback: playback)
            }
        }
    }

    private var ready: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    listenButton(isListening: false)
                        .padding(.top, recognition.recentSongs.isEmpty ? 0 : 48)
                    Text("Tap to recognize a song").font(.title3.weight(.semibold))
                    if !recognition.recentSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Recently recognized").font(.headline)
                                Spacer()
                                if recognition.recentSongs.contains(where: { $0.youtubeVideoID != nil }) {
                                    Button(LocalizedStringKey(selectingRecent ? "Done" : "Select")) {
                                        selectingRecent.toggle()
                                        selectedRecentIDs.removeAll()
                                    }
                                    .font(.subheadline)
                                }
                                Button("Clear") {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Clear recognized songs?",
                                        message: Text("Your recognition history will be removed."),
                                        confirmTitle: "Clear"
                                    ) {
                                        recognition.clearHistory()
                                        selectingRecent = false
                                        selectedRecentIDs.removeAll()
                                    }
                                }
                                .font(.subheadline)
                            }
                            if selectingRecent {
                                let available = recognition.recentSongs.filter { $0.youtubeVideoID != nil }
                                HStack {
                                    Button("Select all") { selectedRecentIDs = Set(available.map(\.id)) }
                                    MuzzaBatchSongActions(
                                        items: available.filter { selectedRecentIDs.contains($0.id) }.map { liveItem($0) },
                                        playback: playback
                                    ) { selectedRecentIDs.removeAll() }
                                }
                                .font(.subheadline.weight(.semibold))
                            }
                            songRows(recognition.recentSongs)
                        }
                        .padding(.top, 20)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height,
                       alignment: recognition.recentSongs.isEmpty ? .center : .top)
            }
        }
    }

    private var listening: some View {
        VStack(spacing: 24) {
            listenButton(isListening: true)
            Text(searchingMessages[statusIndex]).font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .id(statusIndex)
                .transition(.opacity)
            Text("Tap to stop listening.").font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(28)
        .task {
            statusIndex = 0
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 4_000_000_000)
                } catch {
                    return
                }
                withAnimation(.easeInOut(duration: 0.3)) {
                    statusIndex = (statusIndex + 1) % searchingMessages.count
                }
            }
        }
    }

    private func listenButton(isListening: Bool) -> some View {
        Button {
            if isListening { recognition.stop() } else { recognition.start() }
        } label: {
            Image(systemName: "waveform")
                .font(.system(size: 56, weight: .bold))
                .foregroundStyle(MuzzaAccent.stored.contrastColor)
                .frame(width: 160, height: 160)
                .background(MuzzaAccent.stored.effectiveColor, in: Circle())
                .overlay {
                    Circle()
                        .stroke(MuzzaAccent.stored.effectiveColor.opacity(0.3), lineWidth: 12)
                        .scaleEffect(isListening && pulse ? 1.3 : 1.05)
                        .opacity(isListening && pulse ? 0 : 1)
                }
                .scaleEffect(isListening ? 1 + CGFloat(recognition.inputLevel) * 0.08 : 1)
                .animation(.easeOut(duration: 0.15), value: recognition.inputLevel)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isListening ? "Stop listening" : "Recognize song")
        .onAppear {
            pulse = false
            if isListening {
                withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
            }
        }
    }

    private func results(_ songs: [MuzzaRecognizedSong]) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                if let song = songs.first {
                    MuzzaArtwork(item: liveItem(song), size: 220)
                        .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
                    VStack(spacing: 6) {
                        if let album = song.albumMetadata, !album.id.isEmpty {
                            Button {
                                navigationDestination = MuzzaCollectionRoute(id: album.id, kind: "album", title: album.title)
                            } label: {
                                Text(song.title).font(.title2.bold()).multilineTextAlignment(.center)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(song.title).font(.title2.bold()).multilineTextAlignment(.center)
                        }
                        artistLinks(song)
                        if let album = song.album, !album.isEmpty {
                            Text(album).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button { open(song) } label: {
                        Label(song.youtubeVideoID == nil ? "Search in Muzza" : "Play",
                              systemImage: song.youtubeVideoID == nil ? "magnifyingglass" : "play.fill")
                            .frame(maxWidth: .infinity)
                            .foregroundStyle(MuzzaAccent.stored.contrastColor)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(MuzzaAccent.stored.effectiveColor)
                    let item = liveItem(song)
                    Button {
                        playback.toggleSongLibrary(item)
                    } label: {
                        Label(playback.isInLibrary(item) ? "Saved on device" : "Add to library",
                              systemImage: playback.isInLibrary(item) ? "checkmark" : "plus")
                    }
                    .buttonStyle(.bordered)
                    .disabled(song.youtubeVideoID == nil || playback.isInLibrary(item) ||
                              !playback.libraryLoaded || playback.isLibraryBusy)
                    if songs.count > 1 {
                        songRows(Array(songs.dropFirst()))
                    }
                }
                Button {
                    recognition.start()
                } label: {
                    Label("Recognize another song", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .padding(.vertical, 12)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private func songRows(_ songs: [MuzzaRecognizedSong]) -> some View {
        ForEach(songs) { song in
                    MuzzaSelectableSongRow(
                        title: song.title, selecting: selectingRecent && song.youtubeVideoID != nil,
                        selected: selectedRecentIDs.contains(song.id),
                        toggle: {
                            if !selectedRecentIDs.insert(song.id).inserted { selectedRecentIDs.remove(song.id) }
                        }
                    ) {
                    Button {
                        open(song)
                    } label: {
                        HStack(spacing: 14) {
                            artwork(song)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(song.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text([song.artist, song.album].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                if let score = song.score {
                                    Text(String(
                                        format: NSLocalizedString("Match: %d%%", comment: ""),
                                        Int((score * 100).rounded())
                                    ))
                                    .font(.caption)
                                    .foregroundStyle(MuzzaAccent.stored.effectiveColor)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: song.youtubeVideoID == nil ? "magnifyingglass" : "play.fill")
                                .foregroundStyle(MuzzaAccent.stored.effectiveColor)
                        }
                        .padding(12)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if song.youtubeVideoID != nil {
                            MuzzaSongMenuActions(
                                item: liveItem(song), playback: playback, confirmation: $confirmation
                            ) { destination in
                                navigationDestination = destination
                            }
                        }
                        Button("Search in Muzza", systemImage: "magnifyingglass") {
                            onSearch(searchQuery(for: song))
                            dismiss()
                        }
                    }
                    }
        }
    }

    @ViewBuilder
    private func artistLinks(_ song: MuzzaRecognizedSong) -> some View {
        if let artists = song.artists, !artists.isEmpty {
            ViewThatFits(in: .horizontal) {
                artistRow(artists)
                ScrollView(.horizontal, showsIndicators: false) {
                    artistRow(artists)
                }
            }
        } else if let artist = song.artist {
            Text(artist).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func artistRow(_ artists: [MuzzaArtistMetadata]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                if let id = artist.id, !id.isEmpty {
                    Button(artist.name) {
                        navigationDestination = MuzzaCollectionRoute(id: id, kind: "artist", title: artist.name)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(artist.name)
                }
                if index < artists.count - 1 { Text(",") }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func artwork(_ song: MuzzaRecognizedSong) -> some View {
        MuzzaArtwork(item: liveItem(song), size: 68)
    }

    private func status(
        symbol: String,
        title: LocalizedStringKey,
        detail: String,
        buttonTitle: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 42))
                .foregroundStyle(MuzzaAccent.stored.effectiveColor)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(action: action) {
                Text(buttonTitle)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(28)
    }

    private func open(_ song: MuzzaRecognizedSong) {
        guard let videoID = song.youtubeVideoID else {
            onSearch(searchQuery(for: song))
            dismiss()
            return
        }
        playback.play(liveItem(song, videoID: videoID))
        dismiss()
    }

    private func liveItem(_ song: MuzzaRecognizedSong, videoID: String? = nil) -> MuzzaLiveItem {
        MuzzaLiveItem(
            id: videoID ?? song.youtubeVideoID ?? song.id,
            title: song.title,
            subtitle: song.artist ?? "Song",
            thumbnail: song.artworkURL ?? "",
            kind: "song",
            params: nil,
            explicit: nil,
            duration: nil,
            entryId: nil,
            downloadPath: nil,
            remoteLiked: nil,
            artists: song.artists,
            album: song.albumMetadata
        )
    }

    private func searchQuery(for song: MuzzaRecognizedSong) -> String {
        [song.title, song.artist].compactMap { $0 }.joined(separator: " ")
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

private extension MuzzaSongRecognitionViewModel.State {
    var isResults: Bool {
        if case .matches = self { return true }
        return false
    }
}
