import AVFoundation
import Combine
import Foundation

struct MuzzaCapturedAudio: Sendable {
    let sampleRate: Double
    let samples: [Float]
}

private final class MuzzaCapturedAudioBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var failed = false

    func append(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData, buffer.format.channelCount > 0 else {
            lock.lock()
            failed = true
            lock.unlock()
            return 0
        }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        var mono = [Float](repeating: 0, count: frameCount)
        var power: Double = 0
        for frame in 0..<frameCount {
            var sample: Float = 0
            for channel in 0..<channelCount {
                sample += channels[channel][frame]
            }
            sample /= Float(channelCount)
            mono[frame] = sample
            power += Double(sample * sample)
        }
        lock.lock()
        samples.append(contentsOf: mono)
        lock.unlock()
        guard frameCount > 0 else { return 0 }
        let decibels = 10 * log10(power / Double(frameCount) + 1e-10)
        return Float(((decibels + 50) / 50).clamped(to: 0...1))
    }

    func finish(sampleRate: Double) throws -> MuzzaCapturedAudio {
        lock.lock()
        defer { lock.unlock() }
        guard !failed, !samples.isEmpty else { throw MuzzaSongRecognitionError.invalidAudioFormat }
        return MuzzaCapturedAudio(sampleRate: sampleRate, samples: samples)
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

@MainActor
private final class MuzzaMicrophoneRecorder {
    func record(
        seconds: UInt64 = 8,
        onLevel: @escaping (Float) -> Void
    ) async throws -> MuzzaCapturedAudio {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw MuzzaSongRecognitionError.invalidAudioFormat
        }
        let capture = MuzzaCapturedAudioBuffer()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            onLevel(capture.append(buffer))
        }
        do {
            engine.prepare()
            try engine.start()
            try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            engine.stop()
            input.removeTap(onBus: 0)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return try capture.finish(sampleRate: format.sampleRate)
        } catch {
            engine.stop()
            input.removeTap(onBus: 0)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }
}

private enum MuzzaOpusEncoder {
    static func oggPages(from audio: MuzzaCapturedAudio) throws -> [Data] {
        guard !audio.samples.isEmpty,
              let inputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: audio.sampleRate,
                channels: 1, interleaved: false
              ),
              let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(audio.samples.count)
              ),
              let inputSamples = inputBuffer.floatChannelData?[0],
              let outputFormat = AVAudioFormat(settings: [
                AVFormatIDKey: kAudioFormatOpus,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 36_000,
            ]),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw MuzzaSongRecognitionError.unsupportedAudioCodec
        }
        inputBuffer.frameLength = AVAudioFrameCount(audio.samples.count)
        audio.samples.withUnsafeBufferPointer { source in
            inputSamples.update(from: source.baseAddress!, count: source.count)
        }
        let packetCapacity = AVAudioPacketCount(max(256, Int(audio.samples.count / 16) + 128))
        let output = AVAudioCompressedBuffer(
            format: outputFormat,
            packetCapacity: packetCapacity,
            maximumPacketSize: max(4096, converter.maximumOutputPacketSize)
        )
        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            guard !suppliedInput else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }
        guard status != .error, conversionError == nil, output.packetCount > 0,
              let packetDescriptions = output.packetDescriptions else {
            if let conversionError { throw conversionError }
            throw MuzzaSongRecognitionError.unsupportedAudioCodec
        }

        var writer = MuzzaOggOpusWriter()
        var pages = [writer.headerPages()]
        var granule: UInt64 = 312
        for packetIndex in 0..<Int(output.packetCount) {
            let description = packetDescriptions[packetIndex]
            let start = Int(description.mStartOffset)
            let length = Int(description.mDataByteSize)
            guard start >= 0, length > 0, start + length <= Int(output.byteLength) else {
                throw MuzzaSongRecognitionError.invalidAudioFormat
            }
            let packet = Data(bytes: output.data.advanced(by: start), count: length)
            let frameCount = UInt64(max(1, description.mVariableFramesInPacket))
            granule &+= frameCount * 3
            pages.append(contentsOf: try writer.writePacket(packet, granulePosition: granule))
        }
        pages.append(writer.finish())
        return pages
    }
}

private extension MuzzaSongRecognitionProtocol {
    static func recognize(oggPages: [Data], language: String, country: String) async throws -> MuzzaRecognitionResult {
        var request = URLRequest(url: endpoint, timeoutInterval: 45)
        configure(&request, language: language)
        request.httpBody = requestBody(oggPages: oggPages, language: language, country: country)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw MuzzaSongRecognitionError.invalidResponse
        }
        guard response.statusCode == 200 else {
            throw MuzzaSongRecognitionError.service(String.localizedStringWithFormat(
                NSLocalizedString("Recognition service returned HTTP %d.", comment: ""), response.statusCode
            ))
        }
        return try parseResponse(data)
    }
}

@MainActor
final class MuzzaSongRecognitionViewModel: ObservableObject {
    enum State: Equatable {
        case idle
        case requestingPermission
        case permissionDenied
        case listening
        case recognizing
        case noMatch
        case failed(String)
        case matches([MuzzaRecognizedSong])
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var inputLevel: Float = 0
    @Published private(set) var recentSongs: [MuzzaRecognizedSong]
    private let recorder = MuzzaMicrophoneRecorder()
    private var task: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?
    private var metadataRequestID = UUID()
    private static let historyKey = "muzza.recognizedSongs"

    init() {
        recentSongs = UserDefaults.standard.data(forKey: Self.historyKey)
            .flatMap { try? JSONDecoder().decode([MuzzaRecognizedSong].self, from: $0) } ?? []
    }

    func start() {
        guard task == nil else { return }
        state = .requestingPermission
        task = Task { await recognize() }
    }

    func stop() {
        task?.cancel()
    }

    func clearHistory() {
        metadataTask?.cancel()
        metadataTask = nil
        metadataRequestID = UUID()
        recentSongs = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    func becameActive() {
        if state == .permissionDenied, AVAudioSession.sharedInstance().recordPermission == .granted {
            state = .idle
        }
        refreshRecentMetadata()
    }

    func refreshRecentMetadata(extraSongs: [MuzzaRecognizedSong] = []) {
        metadataTask?.cancel()
        var seen = Set<String>()
        let songs = (extraSongs + Array(recentSongs.prefix(10)))
            .filter { seen.insert($0.id).inserted }
        let requestID = UUID()
        metadataRequestID = requestID
        metadataTask = Task {
            for song in songs {
                guard !Task.isCancelled else { break }
                await enrich(song)
            }
            if metadataRequestID == requestID { metadataTask = nil }
        }
    }

    private func recognize() async {
        defer {
            task = nil
            if Task.isCancelled {
                inputLevel = 0
                state = .idle
            }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            let granted = await requestMicrophonePermission(session)
            try Task.checkCancellation()
            guard granted else {
                state = session.recordPermission == .denied
                    ? .permissionDenied
                    : .failed(NSLocalizedString("Microphone access is required to recognize songs.", comment: ""))
                return
            }
            state = .listening
            let audio = try await recorder.record { [weak self] level in
                Task { @MainActor [weak self] in self?.inputLevel = level }
            }
            try Task.checkCancellation()
            inputLevel = 0
            state = .recognizing
            let pages = try await Task.detached(priority: .userInitiated) {
                try MuzzaOpusEncoder.oggPages(from: audio)
            }.value
            try Task.checkCancellation()
            let locale = Locale.current
            let language = [locale.languageCode ?? "en", locale.regionCode]
                .compactMap { $0 }.joined(separator: "-")
            let result = try await MuzzaSongRecognitionProtocol.recognize(
                oggPages: pages,
                language: language,
                country: locale.regionCode ?? "US"
            )
            try Task.checkCancellation()
            switch result {
            case .matches(let songs):
                state = .matches(songs)
                if !songs.isEmpty {
                    for song in songs.reversed() {
                        recentSongs.removeAll {
                            $0.id == song.id || (song.googleID != nil && $0.googleID == song.googleID)
                        }
                        recentSongs.insert(song, at: 0)
                    }
                    recentSongs = Array(recentSongs.prefix(50))
                    saveRecentSongs()
                }
                metadataTask?.cancel()
                metadataTask = nil
                metadataRequestID = UUID()
                refreshRecentMetadata(extraSongs: songs)
            case .noMatch: state = .noMatch
            }
        } catch is CancellationError {
            inputLevel = 0
            state = .idle
        } catch {
            inputLevel = 0
            state = .failed(error.localizedDescription)
        }
    }

    private func saveRecentSongs() {
        if let data = try? JSONEncoder().encode(recentSongs) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
    }

    private func enrich(_ song: MuzzaRecognizedSong) async {
        func present(_ value: String?) -> String? {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        func normalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let validArtwork = present(song.artworkURL).flatMap { raw -> String? in
            let url = raw.hasPrefix("//") ? "https:\(raw)" : raw
            guard let scheme = URLComponents(string: url)?.scheme?.lowercased(),
                  ["http", "https"].contains(scheme) else { return nil }
            return raw
        }
        let hasArtistID = song.artists?.contains { present($0.id) != nil } == true
        guard present(song.artist) == nil || present(song.album) == nil || validArtwork == nil ||
                present(song.youtubeVideoID) == nil || !hasArtistID || song.albumMetadata == nil else { return }
        let query = [song.title, present(song.artist)].compactMap { $0 }.joined(separator: " ")
        var candidates: [MuzzaLiveItem] = []
        if let id = present(song.youtubeVideoID) {
            do {
                let endpoint = MuzzaRadioEndpoint(videoId: id, playlistId: nil, playlistSetVideoId: nil, params: nil, index: nil)
                let response = try await MuzzaAPI.radio(endpoint: endpoint, continuation: nil, hideExplicit: false)
                candidates = response.items.filter { $0.id == id && $0.kind == "song" }
            } catch {
                if Task.isCancelled { return }
                NSLog("Recognition metadata lookup failed: %@", error.localizedDescription)
            }
        }
        if candidates.isEmpty || candidates.allSatisfy({
            $0.album == nil || $0.artists?.contains(where: { present($0.id) != nil }) != true
        }) {
            do {
                let response = try await MuzzaAPI.search(
                    query: query, category: "songs", hideExplicit: false, continuation: nil
                )
                candidates += (response.items + response.sections.flatMap(\.items)).filter { $0.kind == "song" }
            } catch {
                if Task.isCancelled { return }
                NSLog("Recognition metadata search failed: %@", error.localizedDescription)
                if candidates.isEmpty { return }
            }
        }
        guard !Task.isCancelled else { return }
        let idMatch = present(song.youtubeVideoID).flatMap { id in
            candidates.first { $0.id == id }
        }
        let item: MuzzaLiveItem
        if let idMatch {
            item = idMatch
        } else {
            var seen = Set<String>()
            let titleMatches = candidates.filter { item in
                guard normalized(item.title) == normalized(song.title) else { return false }
                guard let artist = present(song.artist) else { return true }
                let names = (item.artists ?? []).map(\.name) +
                    item.subtitle.components(separatedBy: " • ")
                return names.contains { normalized($0) == normalized(artist) }
            }.filter { seen.insert($0.id).inserted }
            guard present(song.youtubeVideoID) == nil, titleMatches.count == 1,
                  let titleMatch = titleMatches.first else { return }
            item = titleMatch
        }
        var detailedItem = item
        if present(song.youtubeVideoID) == nil {
            do {
                let endpoint = MuzzaRadioEndpoint(videoId: item.id, playlistId: nil, playlistSetVideoId: nil, params: nil, index: nil)
                let response = try await MuzzaAPI.radio(endpoint: endpoint, continuation: nil, hideExplicit: false)
                if let matching = response.items.first(where: { $0.id == item.id }) {
                    detailedItem = matching
                }
            } catch {
                if Task.isCancelled { return }
                NSLog("Recognition metadata lookup failed: %@", error.localizedDescription)
            }
        }
        guard !Task.isCancelled else { return }
        let sameTrack = [detailedItem] + candidates.filter { $0.id == item.id }
        let artists = sameTrack.compactMap(\.artists).first {
            $0.contains { present($0.id) != nil }
        } ?? sameTrack.compactMap(\.artists).first { !$0.isEmpty }
        let album = sameTrack.compactMap(\.album).first
        let subtitle = item.subtitle.components(separatedBy: " • ").first
        let fallbackArtist = artists?.compactMap { present($0.name) }.joined(separator: ", ")
        let artist = present(fallbackArtist) ?? (subtitle == "Song" ? nil : present(subtitle))
        var updated = MuzzaRecognizedSong(
            title: song.title, artist: present(song.artist) ?? artist,
            album: present(song.album) ?? present(album?.title),
            artworkURL: validArtwork ?? present(detailedItem.thumbnail) ?? present(item.thumbnail) ?? present(item.album?.thumbnail),
            youtubeVideoID: present(song.youtubeVideoID) ?? present(item.id), googleID: song.googleID,
            clipOffsetMilliseconds: song.clipOffsetMilliseconds, songOffsetMilliseconds: song.songOffsetMilliseconds,
            score: song.score
        )
        updated.artists = artists ?? song.artists
        updated.albumMetadata = album ?? song.albumMetadata
        if let index = recentSongs.firstIndex(where: { $0.id == song.id }) {
            recentSongs[index] = updated
            saveRecentSongs()
        }
        if case .matches(var songs) = state, let index = songs.firstIndex(where: { $0.id == song.id }) {
            songs[index] = updated
            state = .matches(songs)
        }
    }

    private func requestMicrophonePermission(_ session: AVAudioSession) async -> Bool {
        if session.recordPermission == .granted { return true }
        guard session.recordPermission == .undetermined else { return false }
        return await withCheckedContinuation { continuation in
            session.requestRecordPermission { continuation.resume(returning: $0) }
        }
    }
}
