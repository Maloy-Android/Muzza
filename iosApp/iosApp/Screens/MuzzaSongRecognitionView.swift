import SwiftUI
import UIKit

struct MuzzaSongRecognitionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var playback: MuzzaPlayback
    let onSearch: (String) -> Void
    @StateObject private var recognition = MuzzaSongRecognitionViewModel()
    @State private var pulse = false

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
                    ProgressView("Searching for the song…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            .onChange(of: scenePhase) { phase in
                if phase == .active { recognition.becameActive() } else { recognition.stop() }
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
                            Text("Recently recognized").font(.headline)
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
            Text("Listening to music nearby").font(.title3.weight(.semibold))
            Text("Tap to stop listening.").font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(28)
    }

    private func listenButton(isListening: Bool) -> some View {
        Button {
            if isListening { recognition.stop() } else { recognition.start() }
        } label: {
            Image(systemName: isListening ? "stop.fill" : "waveform")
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
            LazyVStack(spacing: 12) {
                songRows(songs)
                Button {
                    recognition.start()
                } label: {
                    Label("Recognize another song", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .padding(.vertical, 12)
            }
            .padding(16)
        }
    }

    private func songRows(_ songs: [MuzzaRecognizedSong]) -> some View {
        ForEach(songs) { song in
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
                        Button("Search in Muzza", systemImage: "magnifyingglass") {
                            onSearch(searchQuery(for: song))
                            dismiss()
                        }
                    }
        }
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
            remoteLiked: nil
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
