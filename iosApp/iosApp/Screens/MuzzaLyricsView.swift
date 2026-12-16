import SwiftUI

struct MuzzaLyricsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject private var timeline: MuzzaPlaybackProgress
    @State private var rawLyrics = ""
    @State private var lines: [MuzzaLyricLine] = []
    @State private var activeLine: Int?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var requestID = UUID()
    @State private var showLyricsEditor = false
    @State private var editedLyrics = ""
    @State private var editingSongID: String?
    @State private var isSavingLyrics = false
    @State private var lyricsSaveError: String?

    init(playback: MuzzaPlayback) {
        _playback = ObservedObject(wrappedValue: playback)
        _timeline = ObservedObject(wrappedValue: playback.progress)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    MuzzaLyricsSkeleton()
                } else if let loadError {
                    MuzzaErrorView(message: loadError) { Task { await load() } }.padding()
                } else if lines.isEmpty {
                    ScrollView {
                        Text(rawLyrics).frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 22) {
                                ForEach(lines) { line in
                                    Button { playback.seek(to: line.time) } label: {
                                        Text(line.text.isEmpty ? "♪" : line.text)
                                            .font(.title2.weight(activeLine == line.id ? .bold : .medium))
                                            .foregroundStyle(activeLine == line.id ? Color.primary : Color.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .id(line.id)
                                }
                            }
                            .padding(24).padding(.vertical, 40)
                        }
                        .onChange(of: timeline.position) { _ in updateActiveLine(proxy) }
                        .onAppear { updateActiveLine(proxy) }
                    }
                }
            }
            .modifier(MuzzaPageBackground())
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if playback.current != nil {
                        Button {
                            editedLyrics = rawLyrics
                            editingSongID = playback.current?.id
                            lyricsSaveError = nil
                            showLyricsEditor = true
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .accessibilityLabel("Edit or add lyrics")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Text("Lyrics from LRCLIB or KuGou")
                    .font(.caption).foregroundStyle(.secondary).padding(8)
            }
            .task(id: playback.current?.id) { await load() }
            .sheet(isPresented: $showLyricsEditor) {
                NavigationStack {
                    VStack {
                        TextEditor(text: $editedLyrics)
                        if let lyricsSaveError {
                            Text(lyricsSaveError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                        .padding()
                        .navigationTitle("Edit Lyrics")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { showLyricsEditor = false }.disabled(isSavingLyrics)
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") { Task { await saveManualLyrics() } }
                                    .disabled(isSavingLyrics)
                            }
                        }
                        .interactiveDismissDisabled(isSavingLyrics)
                }
            }
        }
    }

    private func load() async {
        let id = UUID()
        requestID = id
        isLoading = true
        loadError = nil
        rawLyrics = ""
        lines = []
        activeLine = nil
        defer { if requestID == id { isLoading = false } }
        guard let item = playback.current else {
            loadError = "No song selected."
            return
        }
        let cacheKey = "muzza.lyrics.\(item.id)"
        do {
            if let legacy = UserDefaults.standard.string(forKey: cacheKey) {
                if !legacy.isEmpty {
                    try await MuzzaAPI.setManualLyrics(id: item.id, text: legacy, replaceExisting: false)
                }
                if UserDefaults.standard.string(forKey: cacheKey) == legacy {
                    UserDefaults.standard.removeObject(forKey: cacheKey)
                }
            }
            guard !Task.isCancelled, requestID == id, playback.current?.id == item.id else { return }
            let text = try await MuzzaAPI.lyrics(for: item, duration: timeline.duration)
            let parsed = try MuzzaLyricsParser.parse(text)
            guard !Task.isCancelled, requestID == id, playback.current?.id == item.id else { return }
            rawLyrics = text
            lines = parsed
        } catch {
            guard !Task.isCancelled, requestID == id else { return }
            loadError = error.localizedDescription
        }
    }

    private func updateActiveLine(_ proxy: ScrollViewProxy) {
        let next = lines.lastIndex { $0.time <= timeline.position }
        guard next != activeLine else { return }
        activeLine = next
        if let next {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(lines[next].id, anchor: .center)
            }
        }
    }

    private func saveManualLyrics() async {
        guard let id = editingSongID, !isSavingLyrics else { return }
        let text = editedLyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        let operationID = UUID()
        requestID = operationID
        isSavingLyrics = true
        lyricsSaveError = nil
        defer {
            isSavingLyrics = false
            if requestID == operationID { isLoading = false }
        }
        do {
            let parsed: [MuzzaLyricLine]
            if text.isEmpty {
                parsed = []
            } else {
                parsed = try MuzzaLyricsParser.parse(text)
            }
            try await MuzzaAPI.setManualLyrics(id: id, text: text, replaceExisting: true)
            UserDefaults.standard.removeObject(forKey: "muzza.lyrics.\(id)")
            if playback.current?.id == id {
                rawLyrics = text
                lines = parsed
                loadError = nil
            }
            showLyricsEditor = false
        } catch {
            lyricsSaveError = error.localizedDescription
        }
    }
}
