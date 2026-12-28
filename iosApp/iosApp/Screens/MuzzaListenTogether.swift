import Combine
import Foundation
import Shared
import SwiftUI

struct LtTrack: Codable, Hashable {
    var id = ""
    var title = ""
    var artist = ""
    var album = ""
    var duration: Int64 = 0
    var thumbnail = ""
    var suggestedBy = ""
}

struct LtUser: Codable, Hashable, Identifiable {
    let userId: String
    let username: String
    var isHost = false
    var isConnected = true
    var id: String { userId }
}

struct LtSuggestion: Codable, Hashable, Identifiable {
    let suggestionId: String
    let fromUserId: String
    let fromUsername: String
    let track: LtTrack
    var id: String { suggestionId }
}

struct LtSnapshot: Codable {
    var connection = "disconnected"
    var role = "none"
    var userId: String?
    var roomCode: String?
    var hostId: String?
    var users: [LtUser] = []
    var currentTrack: LtTrack?
    var isPlaying = false
    var position: Int64 = 0
    var queue: [LtTrack] = []
    var queueTitle: String?
    var pendingJoins: [LtUser] = []
    var pendingSuggestions: [LtSuggestion] = []
    var bufferingUsers: [String] = []
    var message: String?
    var messageSeq = 0
    var syncSeq = 0
    var trackSeq = 0
    var reconnectSeq = 0
    var volume: Float = 1
    var kicked = false
}

@MainActor
final class MuzzaListenTogether: ObservableObject {
    static let shared = MuzzaListenTogether()

    @Published private(set) var state = LtSnapshot()
    @Published var notice: String?
    @AppStorage("muzza.lt.server") var serverURL = "wss://metroserverx.meowery.eu/ws" { willSet { objectWillChange.send() } }
    @AppStorage("muzza.lt.username") var username = "" { willSet { objectWillChange.send() } }
    @AppStorage("muzza.lt.autoApprove") var autoApprove = false { didSet { sendConfig() } }
    @AppStorage("muzza.lt.autoApproveSuggestions") var autoApproveSuggestions = false { didSet { sendConfig() } }

    var isActive: Bool { state.role != "none" }
    var isHost: Bool { state.role == "host" }

    private weak var playback: MuzzaPlayback?
    private var bag = Set<AnyCancellable>()
    private var lastSyncSeq = 0
    private var lastTrackSeq = 0
    private var lastReconnectSeq = 0
    private var lastMessageSeq = 0
    private var heartbeat: Task<Void, Never>?
    private var pendingBufferTrackId: String?
    private var stateReceivedAt = Date()
    private var lastHostCurrentEntryID: UUID?
    private var lastHostPlaying = false
    private var lastHostPosition = 0.0
    private var lastHostCheck = Date()
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    private init() {
        IosListenTogetherKt.setIosListenTogetherListener { [weak self] raw in
            Task { @MainActor in self?.receive(raw) }
        }
        sendConfig()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.command(["cmd": "ensureConnected"])
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if !self.isHost { self.requestSync() }
            }
        }
    }

    func attach(_ playback: MuzzaPlayback) {
        guard self.playback !== playback else { return }
        self.playback = playback
        bag.removeAll()
        playback.$current.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.hostTrackChanged() }
        }.store(in: &bag)
        playback.$queue.dropFirst().debounce(for: .milliseconds(600), scheduler: DispatchQueue.main).sink { [weak self] _ in
            Task { @MainActor in self?.hostQueueChanged() }
        }.store(in: &bag)
        playback.$queueIndex.dropFirst().debounce(for: .milliseconds(600), scheduler: DispatchQueue.main).sink { [weak self] _ in
            Task { @MainActor in
                self?.hostTrackChanged()
                self?.hostQueueChanged()
            }
        }.store(in: &bag)
        playback.$isLoadingAudio.dropFirst().filter { !$0 }.sink { [weak self] _ in
            Task { @MainActor in self?.guestAudioReady() }
        }.store(in: &bag)
        playback.$isPlaying.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.hostPlayStateChanged() }
        }.store(in: &bag)
    }

    private func command(_ fields: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields),
              let text = String(data: data, encoding: .utf8) else { return }
        IosListenTogetherKt.iosListenTogetherCommand(json: text)
    }

    private func sendConfig() {
        command(["cmd": "config", "autoApprove": autoApprove, "autoApproveSuggestions": autoApproveSuggestions])
    }

    private func receive(_ raw: String) {
        guard let value = try? decoder.decode(LtSnapshot.self, from: Data(raw.utf8)) else { return }
        let wasActive = isActive
        let previousUsers = state.users.count
        let wasHost = isHost
        let previousTrackId = state.currentTrack?.id
        let isNewTrackAction = value.role == "guest" && wasActive && !wasHost && value.trackSeq != lastTrackSeq
        let didReconnect = value.reconnectSeq != lastReconnectSeq
        lastTrackSeq = value.trackSeq
        lastReconnectSeq = value.reconnectSeq
        state = value
        stateReceivedAt = Date()
        if value.role != "guest" { pendingBufferTrackId = nil }
        else if !wasActive || wasHost || isNewTrackAction || previousTrackId != value.currentTrack?.id {
            pendingBufferTrackId = value.currentTrack?.id
        }
        if value.messageSeq != lastMessageSeq {
            lastMessageSeq = value.messageSeq
            notice = value.message
        }
        if isHost && !wasActive || (isHost && heartbeat == nil) { startHeartbeat() }
        if !isHost { stopHeartbeat() }
        // A new room or newcomer has no track on the server yet, so push the full local state.
        if isHost && (!wasHost || value.users.count > previousUsers || didReconnect) { pushHostState() }
        if value.role == "guest" && !wasActive {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 800_000_000)
                self?.requestSync()
            }
        }
        if value.syncSeq != lastSyncSeq {
            lastSyncSeq = value.syncSeq
            if value.role == "guest" {
                applyAsGuest(forceRestart: isNewTrackAction)
                guestAudioReady()
            }
        }
    }

    // MARK: Actions

    func create() {
        guard !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notice = "Enter the Listen Together server URL."
            return
        }
        command(["cmd": "create", "url": serverURL, "username": effectiveName])
    }

    func join(code: String) {
        let roomCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !roomCode.isEmpty else {
            notice = "Enter a room code."
            return
        }
        guard !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notice = "Enter the Listen Together server URL."
            return
        }
        command(["cmd": "join", "url": serverURL, "username": effectiveName, "roomCode": roomCode])
    }

    func leave() {
        stopHeartbeat()
        command(["cmd": "leave"])
    }

    func approve(_ user: LtUser) { command(["cmd": "approve", "userId": user.userId]) }
    func reject(_ user: LtUser) { command(["cmd": "reject", "userId": user.userId]) }
    func kick(_ user: LtUser) { command(["cmd": "kick", "userId": user.userId]) }
    func transfer(_ user: LtUser) { command(["cmd": "transfer", "userId": user.userId]) }
    func approve(_ s: LtSuggestion) { command(["cmd": "approveSuggestion", "suggestionId": s.suggestionId]) }
    func reject(_ s: LtSuggestion) { command(["cmd": "rejectSuggestion", "suggestionId": s.suggestionId]) }
    func requestSync() { command(["cmd": "requestSync"]) }

    func suggestCurrent() {
        guard let item = playback?.current,
              let data = try? encoder.encode(track(from: item)),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return }
        command(["cmd": "suggest", "track": obj])
    }

    var effectiveName: String {
        let name = username.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? NSLocalizedString("Muzza user", comment: "") : name
    }

    // MARK: Host

    private func track(from item: MuzzaLiveItem) -> LtTrack {
        LtTrack(
            id: item.id,
            title: item.title,
            artist: item.artists?.map(\.name).joined(separator: ", ").nilIfEmpty ?? item.subtitle,
            album: item.album?.title ?? "",
            duration: Int64((item.duration ?? 180) * 1000),
            thumbnail: item.thumbnail
        )
    }

    private func item(from track: LtTrack) -> MuzzaLiveItem {
        MuzzaLiveItem(
            id: track.id,
            title: track.title,
            subtitle: track.artist,
            thumbnail: track.thumbnail,
            kind: "song",
            params: nil,
            explicit: nil,
            duration: track.duration > 0 ? Int(track.duration / 1000) : nil,
            entryId: nil,
            downloadPath: nil,
            remoteLiked: nil
        )
    }

    private func sendPlayback(_ fields: [String: Any]) {
        guard isHost else { return }
        var f = fields
        f["cmd"] = "playback"
        command(f)
    }

    private func upcomingTracks() -> [LtTrack] {
        guard let playback else { return [] }
        let start = playback.current == nil ? playback.queueIndex : playback.queueIndex + 1
        return playback.queue.dropFirst(start).prefix(50).map { track(from: $0) }
    }

    private func hostQueueChanged() {
        guard isHost, let playback, let queueObj = encodeObject(upcomingTracks()) else { return }
        var fields: [String: Any] = ["action": "sync_queue", "queue": queueObj]
        if let title = playback.queueTitle { fields["queueTitle"] = title }
        sendPlayback(fields)
    }

    private func pushHostState() {
        guard isHost, let playback else { return }
        guard playback.current != nil else {
            hostQueueChanged()
            return
        }
        lastHostCurrentEntryID = nil
        hostTrackChanged(force: true)
    }

    private func hostTrackChanged(force: Bool = false) {
        guard isHost, let playback, let current = playback.current else { return }
        let currentEntryID = playback.currentQueueEntryID
        guard force || currentEntryID != lastHostCurrentEntryID else { return }
        lastHostCurrentEntryID = currentEntryID
        let upcoming = upcomingTracks()
        guard let trackObj = encodeObject(track(from: current)),
              let queueObj = encodeObject(upcoming) else { return }
        var f: [String: Any] = [
            "action": "change_track",
            "trackId": current.id,
            "track": trackObj,
            "queue": queueObj,
            "position": Int64(playback.position * 1000),
        ]
        if let title = playback.queueTitle { f["queueTitle"] = title }
        sendPlayback(f)
        lastHostPosition = playback.position
        lastHostCheck = Date()
        hostPlayStateChanged(force: true)
    }

    private func hostPlayStateChanged(force: Bool = false) {
        guard isHost, let playback else { return }
        if !force && playback.isPlaying == lastHostPlaying { return }
        lastHostPlaying = playback.isPlaying
        sendPlayback([
            "action": playback.isPlaying ? "play" : "pause",
            "trackId": playback.current?.id ?? "",
            "position": Int64(playback.position * 1000),
        ])
        lastHostPosition = playback.position
        lastHostCheck = Date()
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        lastHostCurrentEntryID = playback?.currentQueueEntryID
        lastHostPlaying = playback?.isPlaying ?? false
        heartbeat = Task { @MainActor [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.isHost, let playback = self.playback else { continue }
                ticks += 1
                let now = Date()
                if playback.isPlaying {
                    let expected = self.lastHostPosition + now.timeIntervalSince(self.lastHostCheck)
                    if abs(playback.position - expected) > 2.5 {
                        self.sendPlayback([
                            "action": "seek",
                            "trackId": playback.current?.id ?? "",
                            "position": Int64(playback.position * 1000),
                        ])
                    } else if ticks % 8 == 0 {
                        self.sendPlayback([
                            "action": "play",
                            "trackId": playback.current?.id ?? "",
                            "position": Int64(playback.position * 1000),
                        ])
                    }
                }
                self.lastHostPosition = playback.position
                self.lastHostCheck = now
            }
        }
    }

    private func stopHeartbeat() {
        heartbeat?.cancel()
        heartbeat = nil
    }

    private func encodeObject<T: Encodable>(_ value: T) -> Any? {
        guard let data = try? encoder.encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    // MARK: Guest

    private func guestAudioReady() {
        guard state.role == "guest", let playback,
              let trackId = pendingBufferTrackId,
              !playback.isLoadingAudio, playback.playbackError == nil,
              playback.current?.id == trackId, state.currentTrack?.id == trackId else { return }
        pendingBufferTrackId = nil
        command(["cmd": "bufferReady", "trackId": trackId])
        requestSync()
        applyAsGuest()
    }

    private func applyAsGuest(forceRestart: Bool = false) {
        guard let playback else { return }
        let snap = state
        guard let track = snap.currentTrack, !track.id.isEmpty else {
            pendingBufferTrackId = nil
            playback.replaceQueueWithoutCurrent(
                with: snap.queue.map { item(from: $0) },
                title: snap.queueTitle
            )
            if playback.isPlaying { playback.pause() }
            return
        }
        let target = Double(snap.position) / 1000
            + (snap.isPlaying ? max(0, Date().timeIntervalSince(stateReceivedAt)) : 0)
        if forceRestart || playback.current?.id != track.id {
            let queueItems = [item(from: track)] + snap.queue.map { item(from: $0) }
            pendingBufferTrackId = track.id
            playback.play(queueItems[0], in: queueItems, startingAt: 0, queueTitle: snap.queueTitle)
            playback.replaceUpcoming(with: snap.queue.map { item(from: $0) }, title: snap.queueTitle)
            return
        }
        playback.replaceUpcoming(with: snap.queue.map { item(from: $0) }, title: snap.queueTitle)
        if playback.isLoadingAudio { return }
        if abs(playback.position - target) > 1.5 {
            playback.seek(to: target)
        }
        if snap.isPlaying && !playback.isPlaying {
            playback.resume()
        } else if !snap.isPlaying && playback.isPlaying {
            playback.pause()
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

struct MuzzaListenTogetherView: View {
    @Environment(\.dismiss) private var dismissScreen
    @ObservedObject var manager = MuzzaListenTogether.shared
    @ObservedObject var playback: MuzzaPlayback
    @ObservedObject var account: MuzzaAccount
    @State private var code = ""
    @State private var confirmation: MuzzaConfirmationRequest?

    var body: some View {
        NavigationStack {
            Form {
                if let notice = manager.notice {
                    Section { Text(NSLocalizedString(notice, comment: "")).foregroundStyle(.orange) }
                }
                if manager.isActive { room } else { lobby }
            }
            .muzzaConfirmation(request: $confirmation)
            .navigationTitle("Listen Together")
            .toolbar(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismissScreen() } } }
            .onAppear {
                if manager.username.isEmpty, let name = account.profile?.name { manager.username = name }
            }
        }
    }

    private var lobby: some View {
        Group {
            Section("Username") {
                TextField("Username", text: $manager.username)
                    .textInputAutocapitalization(.never)
            }
            Section("Server") {
                TextField("Server", text: $manager.serverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text(LocalizedStringKey(manager.state.connection.capitalized))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Create room") {
                Button("Create room") { manager.create() }
                Toggle("Auto-approve join requests", isOn: $manager.autoApprove)
                Toggle("Auto-approve suggestions", isOn: $manager.autoApproveSuggestions)
            }
            Section("Join room") {
                TextField("Room code", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("Join room") { manager.join(code: code.trimmingCharacters(in: .whitespaces)) }
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var room: some View {
        Group {
            Section("Room") {
                HStack {
                    Text(displayRoomCode == "Waiting for room code…"
                         ? NSLocalizedString("Waiting for room code…", comment: "")
                         : displayRoomCode)
                        .font(.title2.monospaced().bold())
                    Spacer()
                    Button {
                        UIPasteboard.general.string = manager.state.roomCode
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .disabled(displayRoomCode == "Waiting for room code…")
                }
                Text(LocalizedStringKey(manager.isHost ? "You are the host" : "You are a guest"))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(LocalizedStringKey(manager.state.connection.capitalized))
                    .font(.footnote).foregroundStyle(.secondary)
                if let track = manager.state.currentTrack {
                    VStack(alignment: .leading) {
                        Text(track.title).font(.headline)
                        Text(track.artist).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if !manager.state.bufferingUsers.isEmpty {
                    Text("Waiting for buffering…").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if manager.isHost, !manager.state.pendingJoins.isEmpty {
                Section("Join requests") {
                    ForEach(manager.state.pendingJoins) { user in
                        HStack {
                            Text(user.username)
                            Spacer()
                            Button { manager.approve(user) } label: { Image(systemName: "checkmark") }
                                .buttonStyle(.borderless)
                            Button(role: .destructive) {
                                confirmation = MuzzaConfirmationRequest(
                                    title: "Reject join request?",
                                    message: Text(user.username),
                                    confirmTitle: "Reject"
                                ) {
                                    manager.reject(user)
                                }
                            } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            if manager.isHost, !manager.state.pendingSuggestions.isEmpty {
                Section("Suggestions") {
                    ForEach(manager.state.pendingSuggestions) { s in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(s.track.title)
                                Text(s.fromUsername).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { manager.approve(s) } label: { Image(systemName: "checkmark") }
                                .buttonStyle(.borderless)
                            Button(role: .destructive) {
                                confirmation = MuzzaConfirmationRequest(
                                    title: "Reject suggestion?",
                                    message: Text(s.track.title),
                                    confirmTitle: "Reject"
                                ) {
                                    manager.reject(s)
                                }
                            } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless)
                        }
                    }
                }

            }
            Section("Participants") {
                ForEach(manager.state.users) { user in
                    HStack {
                        Image(systemName: user.isHost ? "crown.fill" : "person.fill")
                        Text(user.username)
                        if user.userId == manager.state.userId { Text("(you)").foregroundStyle(.secondary) }
                        Spacer()
                        if !user.isConnected { Text("offline").font(.footnote).foregroundStyle(.secondary) }
                        if manager.isHost && user.userId != manager.state.userId {
                            Menu {
                                Button("Make host") { manager.transfer(user) }
                                Button("Remove", role: .destructive) {
                                    confirmation = MuzzaConfirmationRequest(
                                        title: "Remove participant?",
                                        message: Text(user.username),
                                        confirmTitle: "Remove"
                                    ) {
                                        manager.kick(user)
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            Section {
                if !manager.isHost {
                    Button("Suggest current track") { manager.suggestCurrent() }
                        .disabled(playback.current == nil)
                    Button("Sync now") { manager.requestSync() }
                }
                Button("Leave room", role: .destructive) {
                    confirmation = MuzzaConfirmationRequest(
                        title: "Leave room?",
                        message: Text("You can rejoin later."),
                        confirmTitle: "Leave room"
                    ) {
                        manager.leave()
                    }
                }
            }
        }
    }

    private var displayRoomCode: String {
        let code = manager.state.roomCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return code.isEmpty ? "Waiting for room code…" : code
    }
}
