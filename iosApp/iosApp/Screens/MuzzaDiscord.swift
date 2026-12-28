import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class MuzzaDiscord: ObservableObject {
    static let shared = MuzzaDiscord()

    @Published private(set) var hasToken = false
    @Published private(set) var status = "Disconnected"
    @Published var error: String?
    @Published var enabled = UserDefaults.standard.bool(forKey: "muzza.discord.enabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "muzza.discord.enabled")
            if enabled { configureConnection() } else { disconnect(clearPresence: true) }
        }
    }
    @Published var useDetails = UserDefaults.standard.bool(forKey: "muzza.discord.useDetails") {
        didSet {
            UserDefaults.standard.set(useDetails, forKey: "muzza.discord.useDetails")
            schedulePresence()
        }
    }

    private let service = "discord-token"
    private let applicationID = "1411019391843172514"
    private weak var playback: MuzzaPlayback?
    private var subscriptions = Set<AnyCancellable>()
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var reconnect: Task<Void, Never>?
    private var presenceUpdate: Task<Void, Never>?
    private var token: String?
    private var ready = false
    private var sequence: Int?
    private var awaitingHeartbeat = false
    private var authenticationRejected = false
    private var retrySeconds: UInt64 = 1
    private var sentTrackID: String?
    private var sentPosition = 0.0
    private var sentAt = Date()

    private init() {
        do {
            if let data = try MuzzaSecretStore.load(service: service) {
                guard let value = String(data: data, encoding: .utf8), !value.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                token = value
                hasToken = true
                authenticationRejected = false
            }
        } catch {
            self.error = error.localizedDescription
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.enabled, self.hasToken else { return }
                self.disconnect()
                self.configureConnection()
            }
        }
    }

    func attach(_ playback: MuzzaPlayback) {
        guard self.playback !== playback else { return }
        self.playback = playback
        subscriptions.removeAll()
        playback.$current.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.configureConnection(); self?.schedulePresence() }
        }.store(in: &subscriptions)
        playback.$isPlaying.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.configureConnection(); self?.schedulePresence() }
        }.store(in: &subscriptions)
        playback.$playbackRate.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.schedulePresence() }
        }.store(in: &subscriptions)
        playback.progress.$position.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.checkPosition() }
        }.store(in: &subscriptions)
        configureConnection()
    }

    func saveToken(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            error = NSLocalizedString("Enter a Discord token.", comment: "")
            return
        }
        do {
            try MuzzaSecretStore.save(Data(value.utf8), service: service)
            disconnect()
            token = value
            hasToken = true
            authenticationRejected = false
            retrySeconds = 1
            error = nil
            configureConnection()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func removeToken() {
        do {
            try MuzzaSecretStore.delete(service: service)
            disconnect(clearPresence: true)
            token = nil
            hasToken = false
            authenticationRejected = false
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func configureConnection() {
        guard enabled, token != nil, !authenticationRejected else {
            disconnect()
            return
        }
        guard playback?.isPlaying == true || socket != nil else { return }
        if socket == nil && reconnect == nil { connect() }
    }

    private func connect() {
        guard enabled, token != nil, socket == nil else { return }
        reconnect?.cancel()
        reconnect = nil
        ready = false
        sequence = nil
        status = "Connecting"
        var request = URLRequest(url: URL(string: "wss://gateway.discord.gg/?v=9&encoding=json")!)
        request.setValue("Discord-Android/314013;RNA", forHTTPHeaderField: "User-Agent")
        let connection = URLSession.shared.webSocketTask(with: request)
        socket = connection
        connection.resume()
        reader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let frame = try await connection.receive()
                    guard let self, self.socket === connection else { return }
                    switch frame {
                    case .string(let text):
                        try await self.receive(Data(text.utf8), from: connection)
                    case .data(let data):
                        try await self.receive(data, from: connection)
                    @unknown default:
                        break
                    }
                }
            } catch is CancellationError {
            } catch {
                guard let self, self.socket === connection else { return }
                self.connectionFailed(error.localizedDescription, connection: connection)
            }
        }
    }

    private func receive(_ data: Data, from connection: URLSessionWebSocketTask) async throws {
        guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = payload["op"] as? Int else { throw URLError(.cannotParseResponse) }
        if let value = payload["s"] as? Int { sequence = value }
        switch op {
        case 0:
            if payload["t"] as? String == "READY" || payload["t"] as? String == "RESUMED" {
                ready = true
                retrySeconds = 1
                status = "Connected"
                error = nil
                schedulePresence()
            }
        case 1:
            try await sendHeartbeat(on: connection)
        case 7, 9:
            connectionFailed(NSLocalizedString("Discord requested a reconnect.", comment: ""), connection: connection)
        case 10:
            guard let body = payload["d"] as? [String: Any],
                  let interval = body["heartbeat_interval"] as? Double, interval > 0,
                  let token else { throw URLError(.cannotParseResponse) }
            try await send([
                "op": 2,
                "d": [
                    "token": token,
                    "capabilities": 16381,
                    "compress": false,
                    "largeThreshold": 100,
                    "properties": ["os": "Android", "browser": "Discord Android", "device": "Generic Android Device"],
                    "presence": ["status": "online", "since": 0, "activities": [], "afk": false],
                    "shard": [0, 1],
                    "client_state": [
                        "guild_versions": [:], "highest_last_message_id": "0", "read_state_version": 0,
                        "user_guild_settings_version": -1, "user_settings_version": -1,
                        "private_channels_version": "0", "api_code_version": 0,
                    ],
                ],
            ], on: connection)
            startHeartbeat(interval: interval, connection: connection)
        case 11:
            awaitingHeartbeat = false
        default:
            break
        }
    }

    private func startHeartbeat(interval: Double, connection: URLSessionWebSocketTask) {
        heartbeat?.cancel()
        awaitingHeartbeat = false
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000))
                    guard let self, self.socket === connection else { return }
                    if self.awaitingHeartbeat {
                        self.connectionFailed(
                            NSLocalizedString("Discord heartbeat timed out.", comment: ""), connection: connection
                        )
                        return
                    }
                    try await self.sendHeartbeat(on: connection)
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, self.socket === connection else { return }
                    self.connectionFailed(error.localizedDescription, connection: connection)
                    return
                }
            }
        }
    }

    private func sendHeartbeat(on connection: URLSessionWebSocketTask) async throws {
        awaitingHeartbeat = true
        try await send(["op": 1, "d": sequence.map { $0 as Any } ?? NSNull()], on: connection)
    }

    private func send(_ payload: [String: Any], on connection: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotEncodeContentData) }
        try await connection.send(.string(text))
    }

    private func schedulePresence() {
        presenceUpdate?.cancel()
        guard enabled, ready, let connection = socket else { return }
        presenceUpdate = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 750_000_000)
                guard let self, self.socket === connection else { return }
                self.presenceUpdate = nil
                try await self.sendPresence(on: connection)
            } catch is CancellationError {
            } catch {
                guard let self, self.socket === connection else { return }
                self.connectionFailed(error.localizedDescription, connection: connection)
            }
        }
    }

    private func sendPresence(on connection: URLSessionWebSocketTask) async throws {
        var activities: [[String: Any]] = []
        if let playback, playback.isPlaying, let song = playback.current {
            let now = Date().timeIntervalSince1970 * 1000
            let rate = playback.playbackRate.isFinite ? max(playback.playbackRate, 0.1) : 1
            let position = playback.position.isFinite ? max(playback.position, 0) : 0
            let title = rate == 1 ? song.title : "\(song.title) [\(String(format: "%.2fx", rate))]"
            var timestamps: [String: Any] = ["start": Int64(now - position / rate * 1000)]
            if playback.duration.isFinite && playback.duration > 0 {
                timestamps["end"] = Int64(now + max(0, playback.duration - position) / rate * 1000)
            }
            let url = "https://music.youtube.com/watch?v=\(song.id)"
            var activity: [String: Any] = [
                "name": "Muzza",
                "type": 2,
                "details": title,
                "state": song.artists?.map(\.name).joined(separator: ", ") ?? song.subtitle,
                "status_display_type": useDetails ? 2 : 1,
                "timestamps": timestamps,
                "application_id": applicationID,
            ]
            if !MuzzaLocalLibrary.isLocal(song) {
                activity["details_url"] = url
                activity["buttons"] = ["Listen on YouTube Music", "Visit Muzza"]
                activity["metadata"] = ["button_urls": [url, "https://github.com/Maloy-Android/Muzza"]]
            }
            activities = [activity]
            sentTrackID = song.id
            sentPosition = position
            sentAt = Date()
        } else {
            sentTrackID = nil
        }
        try await send([
            "op": 3,
            "d": ["activities": activities, "afk": true, "since": 0, "status": "online"],
        ], on: connection)
    }

    private func checkPosition() {
        guard ready, presenceUpdate == nil, let playback, playback.isPlaying, playback.current?.id == sentTrackID else { return }
        let expected = sentPosition + Date().timeIntervalSince(sentAt) * playback.playbackRate
        if abs(playback.position - expected) > 3 { schedulePresence() }
    }

    private func connectionFailed(_ message: String, connection: URLSessionWebSocketTask) {
        guard socket === connection else { return }
        let code = connection.closeCode.rawValue
        disconnect()
        error = message
        status = "Disconnected"
        guard enabled, hasToken else { return }
        if code == 4004 {
            authenticationRejected = true
            error = NSLocalizedString("Discord rejected the token.", comment: "")
            return
        }
        let delay = retrySeconds
        retrySeconds = min(retrySeconds * 2, 60)
        reconnect = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard let self else { return }
                self.reconnect = nil
                self.configureConnection()
            } catch is CancellationError {
            } catch {
                self?.error = error.localizedDescription
            }
        }
    }

    private func disconnect(clearPresence: Bool = false) {
        reconnect?.cancel()
        reconnect = nil
        heartbeat?.cancel()
        heartbeat = nil
        presenceUpdate?.cancel()
        presenceUpdate = nil
        reader?.cancel()
        reader = nil
        if let connection = socket {
            if ready && clearPresence {
                Task {
                    do {
                        try await send([
                            "op": 3,
                            "d": ["activities": [], "afk": true, "since": 0, "status": "online"],
                        ], on: connection)
                    } catch {
                        if self.socket == nil { self.error = error.localizedDescription }
                    }
                    connection.cancel(with: .goingAway, reason: nil)
                }
            } else {
                connection.cancel(with: .goingAway, reason: nil)
            }
        }
        socket = nil
        ready = false
        awaitingHeartbeat = false
        sentTrackID = nil
        status = "Disconnected"
    }
}

struct MuzzaDiscordSettingsView: View {
    @ObservedObject private var discord = MuzzaDiscord.shared
    @State private var token = ""

    var body: some View {
        Form {
            Section("Discord Rich Presence") {
                Toggle("Show listening activity", isOn: $discord.enabled)
                Toggle("Show song title in status", isOn: $discord.useDetails)
                LabeledContent("Status") { Text(LocalizedStringKey(discord.status)) }
                if let error = discord.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            Section("Discord account") {
                SecureField("Discord token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save token") {
                    discord.saveToken(token)
                    token = ""
                }
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if discord.hasToken {
                    Button("Remove token", role: .destructive) { discord.removeToken() }
                }
                Text("The token is stored in the iPhone Keychain and sent only to Discord.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("This unofficial account-token connection may violate Discord's rules and put your account at risk.")
                    .font(.footnote).foregroundStyle(.orange)
                Text("Artwork is not included in Discord activity.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Discord Rich Presence")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}
