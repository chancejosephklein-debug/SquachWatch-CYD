import Foundation
import AVFoundation
import Accelerate
import Combine
import UIKit

// One siren heard: when it started and ended, how long, the pattern word
// (Wail, Yelp, Hi-lo), the peak loudness and the phone position.
struct SirenEvent: Identifiable, Equatable {
    let id = UUID()
    let start: Date
    let end: Date
    let duration: Double
    let pattern: String
    let peakDb: Double
    let proximity: String
    let lat: Double?
    let lon: Double?
    let acc: Double?
    // v20: file name of the short WAV clip saved with the event (optional).
    var clip: String? = nil
}

// Short sound clips kept with siren events so the user can judge the tone.
// A clip is the last 8 seconds of microphone audio, 16-bit mono WAV, in
// Documents/SquachWatch-Logs/SirenClips. The microphone still runs only while
// the Radar tab is open (or when drive mode keeps the listener on).
enum SirenClip {
    static let folder: URL = {
        let fm = FileManager.default
        let docs = (try? fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)) ?? fm.temporaryDirectory
        let dir = docs.appendingPathComponent("SquachWatch-Logs/SirenClips", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    static func fileName(for start: Date) -> String {
        "siren-\(nameFormatter.string(from: start)).wav"
    }

    static func url(for start: Date) -> URL {
        folder.appendingPathComponent(fileName(for: start))
    }

    static func exists(for start: Date) -> Bool {
        FileManager.default.fileExists(atPath: url(for: start).path)
    }

    // Saves the audio held in memory as a 16-bit mono WAV. Returns the file
    // name, or nil when there was no audio.
    static func save(samples: [Float], sampleRate: Double, start: Date) -> String? {
        guard samples.count >= 2048 else { return nil }
        let name = fileName(for: start)
        let data = WavWriter.pcm16Mono(samples: samples, sampleRate: sampleRate)
        do {
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }
}

// One parsed row of today's siren log, for the recent events list on the
// Radar tab.
struct SirenLogRow: Identifiable, Equatable {
    let id: Int
    let start: Date
    let end: Date
    let duration: Double
    let pattern: String
    let peakDb: Double
    let proximity: String
}

// Saves siren events as CSV rows in Documents/SquachWatch-Logs/siren-YYYYMMDD.log
// and keeps today's count for the Radar tab and the drive report.
final class SirenLogStore: ObservableObject {
    @Published private(set) var todayCount = 0
    @Published private(set) var todaySeconds = 0.0
    @Published private(set) var lastPattern = ""
    @Published private(set) var todayEvents: [SirenLogRow] = []

    let folder: URL
    private let queue = DispatchQueue(label: "com.squachwatch.sirenlog", qos: .utility)

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    init() {
        let fm = FileManager.default
        let documents = (try? fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        folder = documents.appendingPathComponent("SquachWatch-Logs", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        refreshToday()
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .medium
        return f
    }()

    static func clock(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    func fileURL(for date: Date) -> URL {
        folder.appendingPathComponent("siren-\(SirenLogStore.dayFormatter.string(from: date)).log")
    }

    func record(_ event: SirenEvent) {
        let start = SirenLogStore.isoFormatter.string(from: event.start)
        let end = SirenLogStore.isoFormatter.string(from: event.end)
        let fields: [String] = [
            start,
            end,
            String(format: "%.1f", event.duration),
            event.pattern,
            String(format: "%.1f", event.peakDb),
            event.proximity,
            event.lat.map { String(format: "%.6f", $0) } ?? "",
            event.lon.map { String(format: "%.6f", $0) } ?? "",
            event.acc.map { String(format: "%.0f", $0) } ?? "",
        ]
        let line = fields.joined(separator: ",") + "\n"
        let url = fileURL(for: event.start)
        queue.async {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                let header = "start_utc,end_utc,duration_s,pattern,peak_db,proximity,lat,lon,acc\n"
                try? header.write(to: url, atomically: true, encoding: .utf8)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            }
        }
        DispatchQueue.main.async {
            if Calendar.current.isDateInToday(event.start) {
                self.todayCount += 1
                self.todaySeconds += event.duration
                self.lastPattern = event.pattern
                let row = SirenLogRow(
                    id: Int(event.start.timeIntervalSince1970 * 1000),
                    start: event.start,
                    end: event.end,
                    duration: event.duration,
                    pattern: event.pattern,
                    peakDb: event.peakDb,
                    proximity: event.proximity
                )
                self.todayEvents.insert(row, at: 0)
                if self.todayEvents.count > 20 {
                    self.todayEvents.removeLast(self.todayEvents.count - 20)
                }
            }
        }
    }

    // Reads today's file: row count, total seconds, newest pattern and the
    // recent rows for the Radar list.
    func refreshToday() {
        let url = fileURL(for: Date())
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var count = 0
        var seconds = 0.0
        var pattern = ""
        var rows: [SirenLogRow] = []
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let line = String(rawLine)
            if line.isEmpty || line.hasPrefix("start_utc") { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6 else { continue }
            count += 1
            let duration = Double(fields[2]) ?? 0
            seconds += duration
            if !fields[3].isEmpty { pattern = fields[3] }
            if let start = SirenLogStore.isoFormatter.date(from: fields[0]) {
                let finish = SirenLogStore.isoFormatter.date(from: fields[1]) ?? start
                rows.append(SirenLogRow(
                    id: 100000 + count,
                    start: start,
                    end: finish,
                    duration: duration,
                    pattern: fields[3],
                    peakDb: Double(fields[4]) ?? 0,
                    proximity: fields[5]
                ))
            }
        }
        rows.reverse()
        if todayCount != count { todayCount = count }
        if todaySeconds != seconds { todaySeconds = seconds }
        if lastPattern != pattern { lastPattern = pattern }
        if todayEvents != rows { todayEvents = Array(rows.prefix(20)) }
    }
}

// Listens through the iPhone microphone for siren tones. The phone has one
// microphone set for apps, so this reads loudness and tone only: no direction.
// Every audio buffer is turned into a spectrum; the strongest tone in
// 400-2400 Hz is tracked over a few seconds. A strong, clean tone that sweeps
// up and down (a wail), sweeps fast and often (a yelp) or jumps between two
// tones (hi-lo) counts as a siren. Music, alarms and voices can fool it.
final class SirenDetector: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var statusText = "Microphone off"
    @Published private(set) var detected = false
    @Published private(set) var pattern = ""
    @Published private(set) var levelDb: Double = -90
    @Published private(set) var proximity = "—"
    @Published private(set) var trend = "Steady"
    @Published private(set) var toneHz = 0
    @Published private(set) var spectrum: [Float] = Array(repeating: 0, count: 28)
    // v19 instrumentation: confidence (0...1 heuristic), a one-line quality
    // and measurement summary, and the active sensitivity label.
    @Published private(set) var confidence: Double = 0
    @Published private(set) var qualityText = ""
    @Published private(set) var sensitivityTitle = SirenSensitivity.normal.title
    // v20: quiet-room calibration and the saved clip state.
    @Published private(set) var calibrating = false
    @Published private(set) var calibrationText = "Not calibrated. Tap Calibrate room while listening."

    // Called on the main thread when a siren tone starts and when it ends.
    var onDetected: ((String, Double) -> Void)?
    var onEnded: ((SirenEvent) -> Void)?
    // The phone's current position for an event row (lat, lon, accuracy).
    var fixProvider: (() -> (lat: Double, lon: Double, acc: Double)?)?

    static let barCount = 28

    // Replaced after a media services reset, which invalidates the old engine.
    private var engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "com.squachwatch.siren", qos: .userInitiated)
    private var tapInstalled = false
    private var running = false

    // Session numbers: mainSession changes on the main thread at every
    // start and stop; the analysis queue copies it into `session` when a
    // listening run begins. A screen update carries its number and is dropped
    // if the listener has stopped or restarted since.
    private var mainSession = 0
    private var session = 0
    private var interruptionToken: NSObjectProtocol?
    private var resetToken: NSObjectProtocol?

    // Queue-only state. Tone classification lives in SirenAnalyzer.
    private let analyzer = SirenAnalyzer()
    private var recentDb: [(t: TimeInterval, db: Double)] = []
    private var activeSince: TimeInterval?
    private var activePattern = ""
    // Last active decision, kept while the hold timer runs so confidence and
    // quality do not drop to zero before the event ends.
    private var lastConfidence = 0.0
    private var lastQualityText = ""
    private var fired = false
    private var eventStart = Date()
    private var eventPeak = -120.0
    private var lastPublish: TimeInterval = 0
    // Time (since the reference date) of the newest audio buffer analysed.
    private var lastFrameTime: TimeInterval = 0
    // Queue-only: ring buffer of recent mono audio for the siren clip.
    private var clipSamples: [Float] = []
    private var clipRate: Double = 44100
    private let clipLimitSeconds = 8.0
    // Queue-only: quiet-room calibration window.
    private var calibrateEnd: TimeInterval = 0
    private var calibrateSamples: [Double] = []

    private let fftSize = 2048
    private let log2n: vDSP_Length = 11
    private var window: [Float]
    private var fftSetup: FFTSetup?

    init() {
        var w = [Float](repeating: 0, count: 2048)
        vDSP_hann_window(&w, vDSP_Length(2048), Int32(vDSP_HANN_NORM))
        window = w
        fftSetup = vDSP_create_fftsetup(vDSP_Length(11), FFTRadix(kFFTRadix2))
        // A call, FaceTime or Siri interrupts the audio session and stops
        // the engine. Note it, and try to start again when iOS ends it.
        interruptionToken = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleInterruption(note)
        }
        // A media services reset (for example after a system audio crash)
        // invalidates the audio engine and its tap; build a new one.
        resetToken = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleMediaReset()
        }
        // Apply a room-noise calibration saved by an earlier run.
        let savedFloor = UserDefaults.standard.object(forKey: FieldKitKeys.sirenNoiseFloor) as? Double ?? -90
        calibrationText = SirenDetector.calibrationSummary(savedFloor)
        queue.async {
            self.analyzer.noiseFloorDb = savedFloor
        }
    }

    // Plain words for a calibrated room-noise floor.
    static func calibrationSummary(_ floorDb: Double) -> String {
        guard floorDb.isFinite, floorDb > -80 else {
            return "Not calibrated. Tap Calibrate room while listening."
        }
        let a = SirenAnalyzer()
        a.noiseFloorDb = floorDb
        return "Room noise \(Int(floorDb.rounded())) dBFS · tone floor \(Int(a.calibrationFloor.rounded())) dBFS"
    }

    // Measures the room for 6 seconds, then raises the tone floor to stand
    // about 12 dB above it (capped at -38 dBFS). Needs the microphone on.
    func calibrate() {
        guard listening else {
            calibrationText = "Tap Listen first, then Calibrate room. Stay quiet for 6 s."
            return
        }
        let end = Date().timeIntervalSinceReferenceDate + 6
        queue.async {
            self.calibrateSamples = []
            self.calibrateEnd = end
        }
        calibrating = true
        calibrationText = "Measuring room noise for 6 s. Stay quiet."
    }

    deinit {
        if let token = interruptionToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = resetToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    func toggle() {
        if listening { stop() } else { start() }
    }

    // Called when the sensitivity picker changes while the Radar tab is open.
    func reloadSensitivity() {
        let setting = SirenSensitivity.from(UserDefaults.standard.string(forKey: FieldKeys.sirenSensitivity) ?? "normal")
        sensitivityTitle = setting.title
        queue.async {
            self.analyzer.sensitivity = setting
        }
    }

    func start() {
        guard !running, !listening else { return }
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            permissionDenied = false
            beginListening()
        case .denied:
            permissionDenied = true
            statusText = "Microphone is off. Allow it in Settings."
        case .undetermined:
            statusText = "Waiting for microphone permission"
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if granted {
                        self.permissionDenied = false
                        self.beginListening()
                    } else {
                        self.permissionDenied = true
                        self.statusText = "Microphone is off. Allow it in Settings."
                    }
                }
            }
        @unknown default:
            statusText = "Microphone is not available"
        }
    }

    private func beginListening() {
        guard FieldAudio.configure(recording: true) else {
            statusText = "Could not start the microphone"
            return
        }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            statusText = "No microphone input"
            FieldAudio.releaseRecording()
            return
        }
        if !tapInstalled {
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                self?.handle(buffer: buffer)
            }
            tapInstalled = true
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            if tapInstalled {
                input.removeTap(onBus: 0)
                tapInstalled = false
            }
            statusText = "Could not start the microphone"
            FieldAudio.releaseRecording()
            return
        }
        mainSession += 1
        let gen = mainSession
        let setting = SirenSensitivity.from(UserDefaults.standard.string(forKey: FieldKeys.sirenSensitivity) ?? "normal")
        sensitivityTitle = setting.title
        let savedFloor = UserDefaults.standard.object(forKey: FieldKitKeys.sirenNoiseFloor) as? Double ?? -90
        queue.async {
            self.session = gen
            self.analyzer.sensitivity = setting
            self.analyzer.noiseFloorDb = savedFloor
            self.analyzer.reset()
            self.recentDb.removeAll()
            self.clipSamples.removeAll()
            self.calibrateEnd = 0
            self.calibrateSamples = []
            self.activeSince = nil
            self.activePattern = ""
            self.fired = false
            self.lastPublish = 0
        }
        running = true
        listening = true
        statusText = "Listening for sirens"
    }

    // Main thread. A call, FaceTime or Siri interrupts the audio session and
    // the engine stops. Close any siren event in progress at the last audio
    // frame, so the gap never extends its duration, and try to start again
    // when the interruption ends.
    private func handleInterruption(_ note: Notification) {
        guard listening,
              let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            statusText = "Microphone paused by a call or Siri"
            closeActiveEvent()
            return
        }
        closeActiveEvent()
        guard listening else { return }
        guard FieldAudio.configure(recording: true) else {
            stop()
            statusText = "Microphone stopped. Tap Listen."
            return
        }
        if engine.isRunning {
            statusText = "Listening for sirens"
            return
        }
        do {
            try engine.start()
            statusText = "Listening for sirens"
        } catch {
            stop()
            statusText = "Microphone stopped. Tap Listen."
        }
    }

    // Main thread. Closes the siren event in progress because audio stopped
    // without more frames (an interruption began, or it ended without a
    // matching start notification). The event ends at the last audio frame.
    private func closeActiveEvent() {
        let gen = mainSession
        queue.async { [weak self] in
            // No running check here: stop() bumps mainSession first, so a
            // stop that follows this call must not discard the event.
            guard let self = self, self.session == gen else { return }
            let event = self.closeActiveEventOnQueue(at: self.lastFrameTime)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if self.mainSession == gen, self.running {
                    if self.detected { self.detected = false }
                    if !self.pattern.isEmpty { self.pattern = "" }
                    if self.confidence != 0 { self.confidence = 0 }
                    self.qualityText = ""
                }
                // The event is delivered even if the detector stopped or
                // restarted while this crossed to the main thread.
                if let event = event { self.onEnded?(event) }
            }
        }
    }

    // Queue only. Ends the firing event at `endTime` and clears the analysis
    // window, so frames from before and after a gap are never joined.
    private func closeActiveEventOnQueue(at endTime: TimeInterval) -> SirenEvent? {
        var event: SirenEvent?
        if fired {
            let startedAt = eventStart.timeIntervalSinceReferenceDate
            let end = max(endTime, startedAt)
            event = makeEvent(
                start: eventStart,
                end: Date(timeIntervalSinceReferenceDate: end),
                pattern: activePattern.isEmpty ? "Wail" : activePattern,
                peak: eventPeak,
                duration: max(0.1, end - startedAt)
            )
        }
        analyzer.reset()
        recentDb.removeAll()
        activeSince = nil
        activePattern = ""
        fired = false
        lastConfidence = 0
        lastQualityText = ""
        lastFrameTime = 0
        return event
    }

    // Queue only. Builds the event record and saves the short audio clip.
    private func makeEvent(start: Date, end: Date, pattern: String, peak: Double, duration: Double) -> SirenEvent {
        let fix = fixProvider?()
        let clipName = SirenClip.save(samples: clipSamples, sampleRate: clipRate, start: start)
        return SirenEvent(
            start: start,
            end: end,
            duration: duration,
            pattern: pattern,
            peakDb: peak,
            proximity: SirenDetector.proximity(peak),
            lat: fix?.lat,
            lon: fix?.lon,
            acc: fix?.acc,
            clip: clipName
        )
    }

    // Main thread. A media services reset invalidates the audio engine and
    // its tap. Do not call into the old engine (no isRunning, stop or
    // removeTap): close any event at its last audio frame, drop the engine,
    // build a new one and start again when the listener was on (permission
    // is checked again).
    private func handleMediaReset() {
        let wasOn = listening || running
        guard wasOn || tapInstalled else { return }
        closeActiveEvent()
        mainSession += 1
        running = false
        tapInstalled = false
        listening = false
        engine = AVAudioEngine()
        queue.async {
            self.analyzer.reset()
            self.recentDb.removeAll()
            self.activeSince = nil
            self.activePattern = ""
            self.fired = false
            self.lastFrameTime = 0
            self.lastConfidence = 0
            self.lastQualityText = ""
            self.lastPublish = 0
        }
        FieldAudio.releaseRecording()
        detected = false
        pattern = ""
        confidence = 0
        qualityText = ""
        spectrum = Array(repeating: 0, count: SirenDetector.barCount)
        levelDb = -90
        proximity = "—"
        trend = "Steady"
        toneHz = 0
        statusText = "Microphone off"
        if wasOn { start() }
    }

    // Stops the microphone and hands the audio session back to other audio.
    func stop() {
        guard running || tapInstalled || listening else { return }
        mainSession += 1
        running = false
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        queue.async {
            self.analyzer.reset()
            self.recentDb.removeAll()
            self.clipSamples.removeAll()
            self.calibrateEnd = 0
            self.calibrateSamples = []
            self.activeSince = nil
            self.activePattern = ""
            self.fired = false
        }
        FieldAudio.releaseRecording()
        calibrating = false
        listening = false
        detected = false
        pattern = ""
        confidence = 0
        qualityText = ""
        statusText = "Microphone off"
        spectrum = Array(repeating: 0, count: SirenDetector.barCount)
        levelDb = -90
        proximity = "—"
        trend = "Steady"
        toneHz = 0
    }

    // Audio thread: copy one buffer and hand it to the analysis queue.
    private func handle(buffer: AVAudioPCMBuffer) {
        let n = Int(buffer.frameLength)
        guard n > 0, let ch = buffer.floatChannelData?[0] else { return }
        let len = min(n, fftSize)
        var samples = [Float](repeating: 0, count: fftSize)
        for i in 0..<len { samples[i] = ch[i] }
        let sr = buffer.format.sampleRate > 0 ? buffer.format.sampleRate : 44100
        queue.async { [weak self] in
            self?.analyze(samples, sampleRate: sr)
        }
    }

    // Queue only. One FFT, the strongest tone in the siren band, and the
    // decision over the last few seconds from SirenAnalyzer.
    private func analyze(_ input: [Float], sampleRate: Double) {
        let gen = session
        let n = fftSize
        var rms: Float = 0
        vDSP_rmsqv(input, 1, &rms, vDSP_Length(n))
        let db = 20.0 * log10(Double(max(rms, 1e-6)))

        var windowed = input
        vDSP_vmul(input, 1, window, 1, &windowed, 1, vDSP_Length(n))
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mag = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { tp in
                    tp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                if let setup = fftSetup {
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    mag.withUnsafeMutableBufferPointer { mp in
                        vDSP_zvabs(&split, 1, mp.baseAddress!, 1, vDSP_Length(n / 2))
                    }
                }
            }
        }

        let binHz = sampleRate / Double(n)
        let lo = max(2, Int(400.0 / binHz))
        let hi = min(n / 2 - 2, Int(2400.0 / binHz))
        var peak = lo
        var peakVal: Float = 0
        var sum: Float = 0
        if hi > lo {
            for b in lo...hi {
                let v = mag[b]
                sum += v
                if v > peakVal {
                    peakVal = v
                    peak = b
                }
            }
        }
        let mean = sum / Float(max(1, hi - lo + 1))
        let left = mag[max(lo, peak - 1)]
        let right = mag[min(hi, peak + 1)]
        let denom = left - 2 * peakVal + right
        let delta = abs(denom) > 1e-9 ? 0.5 * (left - right) / denom : 0
        let hz = (Double(peak) + Double(max(-0.5, min(0.5, delta)))) * binHz
        let tonal = Double(peakVal / max(mean, 1e-9))

        let now = Date().timeIntervalSinceReferenceDate
        lastFrameTime = now
        recentDb.append((t: now, db: db))
        while let f = recentDb.first, now - f.t > 6 { recentDb.removeFirst() }

        // Keep the last few seconds of audio for the siren clip.
        if clipRate != sampleRate { clipRate = sampleRate }
        clipSamples.append(contentsOf: input)
        let maxClip = Int(clipLimitSeconds * clipRate)
        if clipSamples.count > maxClip {
            clipSamples.removeFirst(clipSamples.count - maxClip)
        }

        // Quiet-room calibration: measure the room for 6 s, then save the
        // median level as the noise floor and raise the tone floor.
        if calibrateEnd > 0 {
            calibrateSamples.append(db)
            if now >= calibrateEnd, calibrateSamples.count >= 8 {
                calibrateEnd = 0
                let sorted = calibrateSamples.sorted()
                let median = sorted[sorted.count / 2]
                calibrateSamples = []
                analyzer.noiseFloorDb = median
                let floor = analyzer.calibrationFloor
                UserDefaults.standard.set(median, forKey: FieldKitKeys.sirenNoiseFloor)
                let text = SirenDetector.calibrationSummary(median)
                AuditLog.write("Siren room noise calibrated at \(Int(median.rounded())) dBFS · tone floor \(Int(floor.rounded())) dBFS")
                DispatchQueue.main.async {
                    self.calibrating = false
                    if self.running, self.mainSession == gen {
                        self.calibrationText = text
                    }
                }
            }
        }

        // Pattern, confidence and quality come from the shared analyzer; the
        // Tester self-tests run the same code on synthetic frames.
        let decision = analyzer.process(SirenFrame(t: now, hz: hz, tonal: tonal, db: db))
        let active = decision.active
        let found = decision.pattern
        let setting = analyzer.sensitivity
        let floorNow = analyzer.effectiveFloor
        let recentWindow = analyzer.history.filter { f in
            guard now - f.t <= SirenAnalyzer.window, f.db > floorNow, f.hz > 420, f.hz < 2100 else { return false }
            return f.tonal > (f.db < -46 ? setting.tonalQuiet : setting.tonalLoud)
        }

        var startedNow = false
        var endedEvent: SirenEvent?
        if active {
            if activeSince == nil {
                activeSince = now
                activePattern = found
                eventStart = Date()
                eventPeak = db
            } else {
                if !found.isEmpty { activePattern = found }
                if db > eventPeak { eventPeak = db }
            }
            lastConfidence = decision.confidence
            lastQualityText = "\(decision.quality.label) · \(decision.confidenceText) confidence · \(String(format: "%.1f", decision.span)) s window · \(Int(decision.rangeHz.rounded())) Hz swing"
            if !fired, let since = activeSince, now - since >= 0.7 {
                fired = true
                startedNow = true
            }
        } else if fired {
            let lastValid = recentWindow.last?.t ?? (activeSince ?? now)
            if now - lastValid > 0.8 {
                fired = false
                activeSince = nil
                let endDate = Date()
                endedEvent = makeEvent(
                    start: eventStart,
                    end: endDate,
                    pattern: activePattern.isEmpty ? "Wail" : activePattern,
                    peak: eventPeak,
                    duration: max(0.1, endDate.timeIntervalSince(eventStart))
                )
            }
        } else if let since = activeSince, now - since > 0.5, recentWindow.isEmpty {
            activeSince = nil
        }

        // Publish to the screen at about 4 times a second, and only changes.
        if startedNow || endedEvent != nil || now - lastPublish >= 0.25 {
            lastPublish = now
            let level = db
            let prox = SirenDetector.proximity(level)
            let tr = trendText(now: now)
            let bars = spectrumBars(mag: mag, peakVal: peakVal, binHz: binHz)
            let hzInt = Int(hz.rounded())
            let isDet = fired
            let pat = isDet ? activePattern : ""
            let status = isDet ? "Siren detected · \(pat)" : "Listening for sirens"
            let conf = isDet ? (decision.active ? decision.confidence : lastConfidence) : 0
            let qual = isDet ? (decision.active ? "\(decision.quality.label) · \(decision.confidenceText) confidence · \(String(format: "%.1f", decision.span)) s window · \(Int(decision.rangeHz.rounded())) Hz swing" : lastQualityText) : ""
            let event = endedEvent
            DispatchQueue.main.async {
                // Frames queued before stop() (or from an earlier listening
                // run) must not repaint the scope or fire a callout.
                if self.running, self.mainSession == gen {
                    if abs(self.levelDb - level) >= 0.5 { self.levelDb = level }
                    if self.proximity != prox { self.proximity = prox }
                    if self.trend != tr { self.trend = tr }
                    if self.toneHz != hzInt { self.toneHz = hzInt }
                    if self.spectrum != bars { self.spectrum = bars }
                    if self.detected != isDet { self.detected = isDet }
                    if self.pattern != pat { self.pattern = pat }
                    if self.statusText != status { self.statusText = status }
                    if self.confidence != conf { self.confidence = conf }
                    if self.qualityText != qual { self.qualityText = qual }
                    if startedNow { self.onDetected?(pat.isEmpty ? "Siren" : pat, level) }
                }
                // A finished siren event is saved even if the detector was
                // stopped or restarted while this crossed to the main thread.
                if let event = event { self.onEnded?(event) }
            }
        }
    }

    private func trendText(now: TimeInterval) -> String {
        let recent = recentDb.filter { now - $0.t <= 1.0 }
        let older = recentDb.filter { now - $0.t > 1.0 && now - $0.t <= 2.5 }
        guard recent.count >= 4, older.count >= 4 else { return "Steady" }
        let a = recent.map { $0.db }.reduce(0, +) / Double(recent.count)
        let b = older.map { $0.db }.reduce(0, +) / Double(older.count)
        if a - b >= 2.5 { return "Getting louder" }
        if a - b <= -2.5 { return "Getting quieter" }
        return "Steady"
    }

    private func spectrumBars(mag: [Float], peakVal: Float, binHz: Double) -> [Float] {
        let count = SirenDetector.barCount
        var bars = [Float](repeating: 0, count: count)
        let maxBin = fftSize / 2 - 1
        let f0 = 180.0
        let f1 = 6000.0
        let ratio = pow(f1 / f0, 1.0 / Double(count))
        for i in 0..<count {
            let a = Int((f0 * pow(ratio, Double(i))) / binHz)
            let b = Int((f0 * pow(ratio, Double(i + 1))) / binHz)
            let low = max(1, min(maxBin, a))
            let high = max(low, min(maxBin, b))
            var m: Float = 0
            if high >= low {
                for k in low...high where mag[k] > m { m = mag[k] }
            }
            let rel = 20.0 * log10(Double(max(m, 1e-9)) / Double(max(peakVal, 1e-9)))
            bars[i] = Float(max(0, min(1, 1 + rel / 48.0)))
        }
        return bars
    }

    static func proximity(_ db: Double) -> String {
        if db > -16 { return "Close" }
        if db > -28 { return "Near" }
        return "Far"
    }
}
