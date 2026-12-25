import Foundation

// Siren tone classification, kept free of AVFoundation so the same logic can
// be tested with synthetic frames on the build runner and in the Tester.
//
// The analyzer takes frames that the detector already measured: time, the
// dominant tone in the 400-2400 Hz band, the peak-to-mean tonal ratio and the
// loudness in dBFS. It decides whether the recent 3 s window holds a siren
// pattern (Wail, Yelp or Hi-lo) and reports a confidence and quality score.

enum SirenSensitivity: String, CaseIterable, Identifiable {
    case low, normal, high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "Low"
        case .normal: return "Normal"
        case .high: return "High"
        }
    }

    var detail: String {
        switch self {
        case .low: return "Stricter tone test. Fewer false alarms."
        case .normal: return "Balanced. The default."
        case .high: return "More sensitive to quiet or noisy sirens."
        }
    }

    static func from(_ raw: String) -> SirenSensitivity {
        SirenSensitivity(rawValue: raw) ?? .normal
    }

    // Level floor in dBFS. A tone under this level is ignored.
    var levelFloor: Double {
        switch self {
        case .low: return -56
        case .normal: return -58
        case .high: return -61
        }
    }

    // Tonal ratio (peak / mean of the band) needed at normal loudness.
    var tonalLoud: Double {
        switch self {
        case .low: return 8.0
        case .normal: return 6.5
        case .high: return 5.5
        }
    }

    // Stricter tonal ratio needed when the level is below -46 dBFS.
    var tonalQuiet: Double {
        switch self {
        case .low: return 11.0
        case .normal: return 9.0
        case .high: return 7.5
        }
    }

    // Clean frames needed in the 3 s window before a pattern can fire.
    var minFrames: Int {
        switch self {
        case .low: return 28
        case .normal: return 24
        case .high: return 20
        }
    }
}

struct SirenFrame: Equatable {
    var t: TimeInterval
    var hz: Double
    var tonal: Double
    var db: Double
}

enum SirenQuality: String {
    case strong, moderate, weak

    var label: String {
        switch self {
        case .strong: return "Strong"
        case .moderate: return "Moderate"
        case .weak: return "Weak"
        }
    }
}

struct SirenDecision: Equatable {
    var active: Bool
    var pattern: String        // "Wail", "Yelp", "Hi-lo" or ""
    var confidence: Double     // 0...1 heuristic score, not a probability
    var quality: SirenQuality
    var span: Double
    var rangeHz: Double
    var reversals: Int
    var dwell: Double
    var frames: Int
    var levelDb: Double
    var dominantHz: Double
    var tonal: Double

    var confidenceText: String { "\(Int((confidence * 100).rounded()))%" }
}

final class SirenAnalyzer {
    static let window: TimeInterval = 3.0
    static let keep: TimeInterval = 6.0

    var sensitivity: SirenSensitivity = .normal {
        didSet {
            if sensitivity != oldValue {
                history.removeAll()
            }
        }
    }

    // Room noise floor measured by the quiet-room calibration, in dBFS.
    // -90 (the default) means "not calibrated" and changes nothing.
    var noiseFloorDb: Double = -90

    // A calibrated room raises the tone floor: a tone must stand about 12 dB
    // above the measured room. The raise stops at -38 dBFS so a loud room
    // never hides every siren.
    var calibrationFloor: Double {
        guard noiseFloorDb.isFinite, noiseFloorDb > -80 else { return -90 }
        return min(-38, noiseFloorDb + 12)
    }

    var effectiveFloor: Double {
        max(sensitivity.levelFloor, calibrationFloor)
    }

    private(set) var history: [SirenFrame] = []

    func reset() {
        history.removeAll()
    }

    func process(_ frame: SirenFrame) -> SirenDecision {
        history.append(frame)
        while let first = history.first, frame.t - first.t > SirenAnalyzer.keep {
            history.removeFirst()
        }
        let now = frame.t
        let setting = sensitivity
        let floor = effectiveFloor
        let recent = history.filter { f in
            guard now - f.t <= SirenAnalyzer.window, f.db > floor, f.hz > 420, f.hz < 2100 else { return false }
            let needed = f.db < -46 ? setting.tonalQuiet : setting.tonalLoud
            return f.tonal > needed
        }

        var active = false
        var found = ""
        var range = 0.0
        var reversals = 0
        var dwell = 0.0
        var span = 0.0
        var confidence = 0.0

        if recent.count >= setting.minFrames {
            let freqs = recent.map { $0.hz }
            let lowF = freqs.min() ?? 0
            let highF = freqs.max() ?? 0
            range = highF - lowF

            // Direction reversals after ignoring moves under 25 Hz (jitter).
            var dir = 0
            var lastExt = freqs[0]
            for f in freqs.dropFirst() {
                if abs(f - lastExt) < 25 { continue }
                let d = f > lastExt ? 1 : -1
                if dir != 0 && d != dir { reversals += 1 }
                dir = d
                lastExt = f
            }

            // Time spent near the lowest or highest tone: a hi-lo siren holds
            // two notes, while a wail or yelp sweeps the middle.
            if range > 1 {
                let near = freqs.filter { $0 <= lowF + 70 || $0 >= highF - 70 }.count
                dwell = Double(near) / Double(freqs.count)
            }
            span = (recent.last?.t ?? now) - (recent.first?.t ?? now)

            if range >= 140 && span >= 0.9 {
                if dwell >= 0.8 && reversals >= 1 {
                    found = "Hi-lo"
                } else if reversals >= 3 && range >= 300 {
                    found = "Yelp"
                } else {
                    found = "Wail"
                }
                active = true
            } else if range >= 90 && reversals >= 1 && span >= 1.2 {
                found = dwell >= 0.8 ? "Hi-lo" : "Wail"
                active = true
            }

            if active {
                // Confidence combines four measured parts: how far the tonal
                // ratio clears its threshold, how long the tone has held, how
                // much the frequency moves, and how many clean frames exist.
                var tonalScore = 0.0
                for f in recent {
                    let needed = f.db < -46 ? setting.tonalQuiet : setting.tonalLoud
                    let margin = f.tonal / max(needed, 0.1)
                    tonalScore += min(1.0, max(0.0, (margin - 1.0) / 2.0))
                }
                tonalScore /= Double(recent.count)
                let spanScore = min(1.0, span / 2.5)
                let rangeScore: Double
                if found == "Hi-lo" {
                    rangeScore = min(1.0, dwell)
                } else {
                    rangeScore = min(1.0, range / 450.0)
                }
                let countScore = min(1.0, Double(recent.count) / 60.0)
                let yelpBonus: Double = (found == "Yelp" && reversals >= 4) ? 0.05 : 0.0
                confidence = min(1.0, 0.40 * tonalScore + 0.25 * spanScore + 0.20 * rangeScore + 0.15 * countScore + yelpBonus)
            }
        }

        let quality: SirenQuality
        if confidence >= 0.72 {
            quality = .strong
        } else if confidence >= 0.5 {
            quality = .moderate
        } else {
            quality = .weak
        }
        let rounded = (confidence * 100).rounded() / 100
        return SirenDecision(
            active: active,
            pattern: active ? found : "",
            confidence: active ? rounded : 0,
            quality: quality,
            span: span,
            rangeHz: range,
            reversals: reversals,
            dwell: dwell,
            frames: recent.count,
            levelDb: frame.db,
            dominantHz: frame.hz,
            tonal: frame.tonal
        )
    }
}

// Synthetic frame generators and self-checks. Used by the Tester diagnostics
// and by the Core tests on the build runner. They never touch the logs.
struct CoreTestResult: Equatable {
    var name: String
    var passed: Bool
    var detail: String
}

enum SirenSelfTest {
    static func steps(
        duration: Double = 3.0,
        step: Double = 0.05,
        db: Double = -25,
        tonal: Double = 22,
        hz: (Double) -> Double
    ) -> [SirenFrame] {
        var out: [SirenFrame] = []
        var t = 0.0
        while t <= duration + 1e-9 {
            out.append(SirenFrame(t: t, hz: hz(t), tonal: tonal, db: db))
            t += step
        }
        return out
    }

    static func wail(db: Double = -25, tonal: Double = 22, duration: Double = 3.0) -> [SirenFrame] {
        steps(duration: duration, db: db, tonal: tonal) { t in
            let up = min(t, 1.5) / 1.5
            let down = max(0, t - 1.5) / 1.5
            return 650 + (t <= 1.5 ? up : 1 - down) * 700
        }
    }

    static func yelp(db: Double = -25, tonal: Double = 22, duration: Double = 3.0) -> [SirenFrame] {
        steps(duration: duration, db: db, tonal: tonal) { t in
            let phase = t.truncatingRemainder(dividingBy: 0.5)
            let tri = phase < 0.25 ? phase / 0.25 : (0.5 - phase) / 0.25
            return 650 + tri * 650
        }
    }

    static func hilo(db: Double = -25, tonal: Double = 22, duration: Double = 3.0) -> [SirenFrame] {
        steps(duration: duration, db: db, tonal: tonal) { t in
            Int(t / 0.5) % 2 == 0 ? 700 : 1300
        }
    }

    static func noise(db: Double = -25, duration: Double = 3.0) -> [SirenFrame] {
        steps(duration: duration, db: db, tonal: 3.0) { t in
            600 + 700 * abs(sin(t * 9.7))
        }
    }

    static func steady(db: Double = -25, tonal: Double = 25, duration: Double = 3.0) -> [SirenFrame] {
        steps(duration: duration, db: db, tonal: tonal) { _ in 1000 }
    }

    static func decide(_ frames: [SirenFrame], sensitivity: SirenSensitivity = .normal, noiseFloorDb: Double = -90) -> SirenDecision {
        let analyzer = SirenAnalyzer()
        analyzer.sensitivity = sensitivity
        analyzer.noiseFloorDb = noiseFloorDb
        var last = SirenDecision(active: false, pattern: "", confidence: 0, quality: .weak, span: 0, rangeHz: 0, reversals: 0, dwell: 0, frames: 0, levelDb: -90, dominantHz: 0, tonal: 0)
        for frame in frames {
            last = analyzer.process(frame)
        }
        return last
    }

    static func runAll() -> [CoreTestResult] {
        var out: [CoreTestResult] = []

        let wailDec = decide(wail())
        out.append(CoreTestResult(name: "Wail sweep", passed: wailDec.active && wailDec.pattern == "Wail", detail: "\(wailDec.pattern.isEmpty ? "none" : wailDec.pattern) · \(Int((wailDec.confidence * 100).rounded()))% · \(wailDec.quality.label)"))

        let wailQuiet = decide(wail(db: -52, tonal: 10.5))
        out.append(CoreTestResult(name: "Wail at -52 dBFS", passed: wailQuiet.active && wailQuiet.pattern == "Wail", detail: wailQuiet.active ? wailQuiet.pattern : "not detected"))

        let wailTooQuiet = decide(wail(db: -60, tonal: 12))
        out.append(CoreTestResult(name: "Reject -60 dBFS tone", passed: !wailTooQuiet.active, detail: wailTooQuiet.active ? "false detect" : "rejected"))

        let yelpDec = decide(yelp())
        out.append(CoreTestResult(name: "Yelp sweep", passed: yelpDec.active && yelpDec.pattern == "Yelp", detail: "\(yelpDec.pattern.isEmpty ? "none" : yelpDec.pattern) · \(Int((yelpDec.confidence * 100).rounded()))%"))

        let yelpQuiet = decide(yelp(db: -52, tonal: 10.5))
        out.append(CoreTestResult(name: "Yelp at -52 dBFS", passed: yelpQuiet.active && yelpQuiet.pattern == "Yelp", detail: yelpQuiet.active ? yelpQuiet.pattern : "not detected"))

        let hiloDec = decide(hilo())
        out.append(CoreTestResult(name: "Hi-lo two-tone", passed: hiloDec.active && hiloDec.pattern == "Hi-lo", detail: "\(hiloDec.pattern.isEmpty ? "none" : hiloDec.pattern) · dwell \(Int((hiloDec.dwell * 100).rounded()))%"))

        let hiloQuiet = decide(hilo(db: -50, tonal: 10.5))
        out.append(CoreTestResult(name: "Hi-lo at -50 dBFS", passed: hiloQuiet.active && hiloQuiet.pattern == "Hi-lo", detail: hiloQuiet.active ? hiloQuiet.pattern : "not detected"))

        let noiseDec = decide(noise())
        out.append(CoreTestResult(name: "Reject broadband noise", passed: !noiseDec.active, detail: noiseDec.active ? "false detect" : "rejected"))

        let steadyDec = decide(steady())
        out.append(CoreTestResult(name: "Reject steady tone", passed: !steadyDec.active, detail: steadyDec.active ? "false detect" : "rejected"))

        let strong = wailDec.confidence >= 0.72 && wailDec.quality == .strong
        out.append(CoreTestResult(name: "Strong confidence quality", passed: strong, detail: "\(wailDec.quality.label) at \(Int((wailDec.confidence * 100).rounded()))%"))

        let highOnly = decide(wail(db: -59.5, tonal: 8.0), sensitivity: .high)
        let normalMiss = !decide(wail(db: -59.5, tonal: 8.0), sensitivity: .normal).active
        out.append(CoreTestResult(name: "High sensitivity adds range", passed: highOnly.active && normalMiss, detail: highOnly.active ? "high sensitivity caught it" : "not caught"))

        let fragile = decide(yelp(db: -25, tonal: 7.2))
        out.append(CoreTestResult(name: "Low margin scores below strong", passed: fragile.active && fragile.quality != .strong, detail: "\(fragile.quality.label) at \(Int((fragile.confidence * 100).rounded()))%"))

        return out
    }
}
