import AppKit
import AVFoundation
import CoreAudio
import Observation

/// An app currently known to Core Audio (it can be tapped for its sound alone).
struct AudioApp: Identifiable, Hashable {
    let id: String              // main bundle id
    let name: String
    let processObjects: [AudioObjectID]
    let isPlaying: Bool
    var icon: NSImage? { NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.icon }
}

/// Records a call as two tracks: the microphone (you) and system or per-app audio (everyone else).
/// System audio comes from a Core Audio process tap — it works even for messengers that block screen recording.
@MainActor @Observable
final class CallRecorder {
    static let shared = CallRecorder()

    enum State: Equatable { case idle, recording, finishing, failed(String) }

    private(set) var state: State = .idle
    private(set) var elapsed: Double = 0
    private(set) var micLevel: Float = 0
    private(set) var systemLevel: Float = 0
    private(set) var apps: [AudioApp] = []
    var selectedApp: String?            // nil = all system audio
    var recordMic = true
    var recordSystem = true

    @ObservationIgnored private var tap: SystemAudioTap?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var micFile: AVAudioFile?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var folder: URL?

    static let callApps = ["us.zoom.xos", "ru.keepcoder.Telegram", "com.tdesktop.Telegram", "net.whatsapp.WhatsApp",
                           "com.microsoft.teams2", "com.apple.FaceTime", "com.hnc.Discord", "com.google.Chrome",
                           "com.apple.Safari", "company.thebrowser.Browser", "com.skype.skype", "com.tinyspeck.slackmacgap"]

    func refreshApps() {
        apps = SystemAudioTap.audioApps().sorted {
            ($0.isPlaying ? 0 : 1, Self.callApps.contains($0.id) ? 0 : 1, $0.name) <
            ($1.isPlaying ? 0 : 1, Self.callApps.contains($1.id) ? 0 : 1, $1.name)
        }
    }

    func start() async {
        guard state == .idle || state != .recording else { return }
        if recordMic, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            state = .failed("Нет доступа к микрофону. Разрешите его в Системных настройках → Конфиденциальность → Микрофон.")
            return
        }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")
        let folder = AppPaths.recordings.appendingPathComponent(stamp, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        do {
            if recordSystem {
                let tap = SystemAudioTap()
                tap.onLevel = { level in DispatchQueue.main.async { MainActor.assumeIsolated { CallRecorder.shared.systemLevel = level } } }
                let processes = selectedApp.flatMap { id in apps.first { $0.id == id }?.processObjects }
                try tap.start(processes: processes, to: folder.appendingPathComponent("system.caf"))
                self.tap = tap
            }
            if recordMic { try startMic(to: folder.appendingPathComponent("mic.caf")) }
        } catch {
            stopCapture()
            state = .failed(error.localizedDescription)
            return
        }
        startedAt = .now
        elapsed = 0
        state = .recording
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated {
                let r = CallRecorder.shared
                r.elapsed = Date().timeIntervalSince(r.startedAt)
                r.micLevel *= 0.85
                r.systemLevel *= 0.85
            }
        }
    }

    private func startMic(to url: URL) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw RecorderError.noMicrophone }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        micFile = file
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            try? file.write(from: buffer)
            let level = SystemAudioTap.rms(buffer)
            DispatchQueue.main.async { MainActor.assumeIsolated { CallRecorder.shared.micLevel = max(CallRecorder.shared.micLevel, level) } }
        }
        try engine.start()
        self.engine = engine
    }

    private func stopCapture() {
        timer?.invalidate()
        timer = nil
        tap?.stop()
        tap = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        micFile = nil
    }

    /// Stops, mixes both tracks into one file for playback and sends it to transcription.
    func stop() async {
        guard state == .recording, let folder else { return }
        stopCapture()
        state = .finishing
        let mic = folder.appendingPathComponent("mic.caf")
        let system = folder.appendingPathComponent("system.caf")
        let tracks = [mic, system].filter { FileManager.default.fileExists(atPath: $0.path) }
        let output = folder.appendingPathComponent("Созвон.m4a")
        do {
            try await Self.mix(tracks, to: output)
            let title = "Созвон " + Date().formatted(date: .abbreviated, time: .shortened)
            var options = TranscriptOptions.current()
            options.diarize = true
            Library.shared.add([output], titles: [title], options: options)
            if let id = Library.shared.transcripts.first(where: { $0.sourcePath == output.path })?.id {
                Library.shared.update(id, save: true) {
                    $0.micTrackPath = tracks.contains(mic) ? mic.path : nil
                    $0.systemTrackPath = tracks.contains(system) ? system.path : nil
                }
            }
            state = .idle
        } catch {
            state = .failed("Не удалось сохранить запись: \(error.localizedDescription)")
        }
    }

    func reset() { if case .failed = state { state = .idle } }

    private static func mix(_ files: [URL], to output: URL) async throws {
        let comp = AVMutableComposition()
        for url in files {
            let asset = AVURLAsset(url: url)
            guard let src = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let duration = try await asset.load(.duration)
            let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            try track?.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: src, at: .zero)
        }
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else { throw RecorderError.mixFailed }
        try? FileManager.default.removeItem(at: output)
        session.outputURL = output
        session.outputFileType = .m4a
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in session.exportAsynchronously { c.resume() } }
        if session.status != .completed { throw session.error ?? RecorderError.mixFailed }
    }
}

enum RecorderError: LocalizedError {
    case tapFailed(OSStatus), noMicrophone, mixFailed

    var errorDescription: String? {
        switch self {
        case .tapFailed(let code):
            "Нет доступа к звуку системы (код \(code)). Разрешите Murmur в Системных настройках → Конфиденциальность → Запись экрана и системного звука."
        case .noMicrophone: "Микрофон не найден."
        case .mixFailed: "Не удалось свести дорожки."
        }
    }
}

/// Core Audio process tap + private aggregate device; writes whatever the tapped processes play.
final class SystemAudioTap: @unchecked Sendable {
    var onLevel: ((Float) -> Void)?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let queue = DispatchQueue(label: "murmur.tap", qos: .userInitiated)

    func start(processes: [AudioObjectID]?, to url: URL) throws {
        let description: CATapDescription
        if let processes, !processes.isEmpty {
            description = CATapDescription(stereoMixdownOfProcesses: processes)
        } else {
            // Everything the Mac plays, except Murmur itself.
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.ownProcessObject().map { [$0] } ?? [])
        }
        description.uuid = UUID()
        description.name = "Murmur"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw RecorderError.tapFailed(status) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else { throw RecorderError.tapFailed(status) }

        let outputUID = Self.defaultOutputUID() ?? ""
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Murmur Call Capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else { throw RecorderError.tapFailed(status) }

        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: format.isInterleaved)
        self.file = file
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            guard let self, let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            try? self.file?.write(from: buffer)
            self.onLevel?(Self.rms(buffer))
        }
        guard status == noErr else { throw RecorderError.tapFailed(status) }
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw RecorderError.tapFailed(status) }
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        queue.sync { file = nil }
    }

    static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[0][i] * data[0][i] }
        return min(1, sqrt(sum / Float(n)) * 4)
    }

    // MARK: Core Audio helpers

    private static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func defaultOutputUID() -> String? {
        guard let device = property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice,
                                    AudioObjectID(kAudioObjectUnknown)) else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    static func ownProcessObject() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    /// Apps with audio processes, helpers grouped under their main app (e.g. Chrome's renderer under Chrome).
    static func audioApps() -> [AudioApp] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr else { return [] }

        var groups: [String: (name: String, objects: [AudioObjectID], playing: Bool)] = [:]
        let ownBundle = Bundle.main.bundleIdentifier
        for object in objects {
            guard let bundle = string(object, kAudioProcessPropertyBundleID), !bundle.isEmpty, bundle != ownBundle else { continue }
            let running = (property(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
            // Map helpers ("com.google.Chrome.helper.Renderer") to the app the user knows.
            let main = NSWorkspace.shared.runningApplications
                .compactMap(\.bundleIdentifier)
                .filter { bundle.hasPrefix($0) }
                .max { $0.count < $1.count } ?? bundle
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: main).first,
                  app.activationPolicy == .regular else { continue }
            var g = groups[main] ?? (app.localizedName ?? main, [], false)
            g.objects.append(object)
            g.playing = g.playing || running
            groups[main] = g
        }
        return groups.map { AudioApp(id: $0.key, name: $0.value.name, processObjects: $0.value.objects, isPlaying: $0.value.playing) }
    }
}

/// For call recordings: whoever is loud on the microphone track while the system track is quiet is "me".
enum RecordingSpeakers {
    static func assign(_ segments: [Segment], mic: URL, system: URL) async -> [Segment] {
        guard let m = try? await AudioLoader.load(url: mic).samples, let s = try? await AudioLoader.load(url: system).samples else {
            return segments
        }
        func energy(_ x: [Float], _ a: Double, _ b: Double) -> Float {
            let i0 = max(0, Int(a * 16000)), i1 = min(x.count, Int(b * 16000))
            guard i1 > i0 else { return 0 }
            var sum: Float = 0
            for i in stride(from: i0, to: i1, by: 4) { sum += x[i] * x[i] }
            return sum / Float((i1 - i0) / 4 + 1)
        }
        return segments.map { seg in
            var seg = seg
            let me = energy(m, seg.start, seg.end), them = energy(s, seg.start, seg.end)
            seg.speaker = me > them * 2 ? 0 : (seg.speaker ?? 0) + 1
            return seg
        }
    }
}
