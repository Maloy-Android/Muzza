import SwiftUI

struct MuzzaPlaylistEditorView: View {
    private struct Row: Identifiable {
        let id = UUID()
        let item: MuzzaLiveItem
    }

    @Environment(\.dismiss) private var dismiss
    let playlist: MuzzaLiveItem
    @ObservedObject var playback: MuzzaPlayback
    let onSave: ([MuzzaLiveItem]) -> Void
    @State private var rows: [Row]
    @State private var isSaving = false
    @State private var saveError: String?

    init(
        playlist: MuzzaLiveItem,
        playback: MuzzaPlayback,
        items: [MuzzaLiveItem],
        onSave: @escaping ([MuzzaLiveItem]) -> Void
    ) {
        self.playlist = playlist
        _playback = ObservedObject(wrappedValue: playback)
        _rows = State(initialValue: items.map { Row(item: $0) })
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                if playlist.kind != "localPlaylist" || playlist.isEditable != true {
                    Text("This playlist cannot be reordered.").foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    let item = row.item
                    HStack(spacing: 12) {
                        MuzzaArtwork(item: item, size: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
                .moveDisabled(isSaving || playlist.kind != "localPlaylist" || playlist.isEditable != true)
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        isSaving = true
                        Task {
                            do {
                                let updated = try await playback.reorder(playlist, items: rows.map(\.item))
                                onSave(updated)
                                dismiss()
                            } catch {
                                saveError = error.localizedDescription
                                isSaving = false
                            }
                        }
                    }
                    .disabled(isSaving || playlist.kind != "localPlaylist" || playlist.isEditable != true)
                }
            }
            .alert("Could not save playlist", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
        .interactiveDismissDisabled(isSaving)
    }
}
