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
            throw MuzzaSongRecognitionError.service("Recognition service returned HTTP \(response.statusCode).")
        }
        return try parseResponse(data)
    }
}

@MainActor
final class MuzzaSongRecognitionViewModel: ObservableObject {
    enum State: Equatable {
        case requestingPermission
        case permissionDenied
        case listening
        case recognizing
        case noMatch
        case failed(String)
        case matches([MuzzaRecognizedSong])
    }

    @Published private(set) var state: State = .requestingPermission
    @Published private(set) var inputLevel: Float = 0
    private let recorder = MuzzaMicrophoneRecorder()
    private var task: Task<Void, Never>?

    var hasMicrophonePermission: Bool {
        AVAudioSession.sharedInstance().recordPermission == .granted
    }

    func start() {
        guard task == nil else { return }
        task = Task { await recognize() }
    }

    func stop() {
        task?.cancel()
    }

    private func recognize() async {
        defer {
            task = nil
            if Task.isCancelled {
                inputLevel = 0
                state = .requestingPermission
            }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            guard await requestMicrophonePermission(session) else {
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
            case .matches(let songs): state = .matches(songs)
            case .noMatch: state = .noMatch
            }
        } catch is CancellationError {
            inputLevel = 0
            state = .requestingPermission
        } catch {
            inputLevel = 0
            state = .failed(error.localizedDescription)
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
