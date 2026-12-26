import SwiftUI
import UIKit

struct MuzzaSongRecognitionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var playback: MuzzaPlayback
    let onSearch: (String) -> Void
    @StateObject private var recognition = MuzzaSongRecognitionViewModel()

    var body: some View {
        NavigationStack {
            Group {
                switch recognition.state {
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
                    status(
                        symbol: "mic",
                        title: "Ready to listen",
                        detail: "Allow microphone access to identify the music around you.",
                        buttonTitle: "Listen",
                        action: recognition.start
                    )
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
            .onAppear { recognition.start() }
            .onDisappear { recognition.stop() }
            .onChange(of: scenePhase) { phase in
                if phase == .active, recognition.state == .permissionDenied,
                   recognition.hasMicrophonePermission {
                    recognition.start()
                }
            }
        }
    }

    private var listening: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "waveform")
                .font(.system(size: 56, weight: .medium))
                .foregroundStyle(MuzzaAccent.stored.effectiveColor)
                .scaleEffect(1 + CGFloat(recognition.inputLevel) * 0.28)
                .animation(.easeOut(duration: 0.15), value: recognition.inputLevel)
                .frame(width: 180, height: 180)
                .background(MuzzaAccent.stored.effectiveColor.opacity(0.12), in: Circle())
            Text("Listening to music nearby")
                .font(.title3.weight(.semibold))
            Text("Keep this screen open while Muzza listens.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                recognition.stop()
            } label: {
                Label("Stop listening", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered)
            Spacer()
        }
        .padding(28)
    }

    private func results(_ songs: [MuzzaRecognizedSong]) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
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

    @ViewBuilder
    private func artwork(_ song: MuzzaRecognizedSong) -> some View {
        if let rawURL = song.artworkURL, let url = URL(string: rawURL) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                artworkPlaceholder
            }
            .frame(width: 68, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            artworkPlaceholder
        }
    }

    private var artworkPlaceholder: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Color(.tertiarySystemFill))
            .overlay {
                Image(systemName: "music.note")
                    .foregroundStyle(.secondary)
            }
            .frame(width: 68, height: 68)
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
        let item = MuzzaLiveItem(
            id: videoID,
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
        playback.play(item)
        dismiss()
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
