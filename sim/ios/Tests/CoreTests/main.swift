import Foundation

// Core logic tests for Squatcher v19. Compiled with swiftc on the macOS build
// runner together with the Foundation-only files in sim/ios/App/Core.
// Every input is synthetic; nothing here touches the phone or the logs.

var passed = 0
var failed = 0

func check(_ name: String, _ condition: Bool, _ detail: String = "") {
    if condition {
        passed += 1
        print("PASS  \(name)")
    } else {
        failed += 1
        print("FAIL  \(name)  \(detail)")
    }
}

// MARK: - Observation model and classification

let gradeMap: [(String, ConfidenceLevel)] = [
    ("HIGH CONF", .strong),
    ("MED CONF", .partial),
    ("LOW CONF", .weak),
    ("", .unknown),
    ("SOMETHING", .unknown),
]
for (grade, expected) in gradeMap {
    check("grade '\(grade)' -> \(expected.rawValue)", ClassificationScorer.level(forGrade: grade) == expected)
}

let factors = ClassificationScorer.factors(
    mfgId: "0x004C",
    mfgName: "Apple",
    services: "0x180F;0xFE9F",
    name: " AirTag ",
    hint: "(Apple?)",
    mfgHex: "4C0012",
    serviceData: ""
)
check("factors include manufacturer", factors.contains("Manufacturer 0x004C (Apple)"), "\(factors)")
check("factors include services", factors.contains("Service 0x180F, 0xFE9F"), "\(factors)")
check("factors include name", factors.contains("Local name \"AirTag\""), "\(factors)")
check("factors include advert shape", factors.contains("Advert shape (Apple?)"), "\(factors)")
check("factors include payload size", factors.contains("Manufacturer data 3 bytes"), "\(factors)")
let noFactors = ClassificationScorer.factors()
check("no invented fields", noFactors.isEmpty, "\(noFactors)")

let strong = ClassificationScorer.make(type: "AIRTAG", title: "AIR TAG", vendor: "Apple", grade: "HIGH CONF", factors: factors)
check("strong classification", strong.level == .strong && strong.score >= 80 && strong.score <= 96 && strong.isMatch, "\(strong.score)")
let partial = ClassificationScorer.make(type: "FLOCK", title: "", vendor: "", grade: "MED CONF", factors: [])
check("partial classification", partial.level == .partial && partial.score == 55, "\(partial.score)")
let weak = ClassificationScorer.make(type: "SKIMMER", title: "", vendor: "HC-05", grade: "LOW CONF", factors: [])
check("weak classification", weak.level == .weak && weak.score == 35, "\(weak.score)")
let unknown = ClassificationScorer.make(type: "FLOCK", title: "", vendor: "", grade: "", factors: [])
check("unknown grade is not a match", unknown.level == .unknown && !unknown.isMatch && unknown.score == 0)
let legacy = ClassificationScorer.legacy(type: "FLOCK", vendor: "Flock-BLE", factors: ["Row 1 of file"])
check("legacy row keeps a partial match", legacy.isMatch && legacy.level == .partial && legacy.factors.contains { $0.contains("confidence grade not stored") }, "\(legacy.factors)")
check("scores stay below 100", ClassificationScorer.score(for: .strong, factorCount: 50) <= 96)
check("confidence levels are ordered", ConfidenceLevel.exact.rank > ConfidenceLevel.strong.rank && ConfidenceLevel.strong.rank > ConfidenceLevel.partial.rank && ConfidenceLevel.partial.rank > ConfidenceLevel.weak.rank && ConfidenceLevel.weak.rank > ConfidenceLevel.unknown.rank)

// Quality checks describe the evidence, not a threat.
let qGood = QualityAssessor.assess(rssi: -60, acc: 10, count: 5, hasLocation: true)
let qFair = QualityAssessor.assess(rssi: -60, acc: 10, count: 1, hasLocation: true)
let qPoor = QualityAssessor.assess(rssi: -92, acc: nil, count: 10, hasLocation: false)
check("quality good", qGood.label == "Good" && qGood.notes.isEmpty, "\(qGood)")
check("quality fair with single advert", qFair.label == "Fair" && qFair.notes.contains("Single advertisement"), "\(qFair)")
check("quality poor without fix and weak signal", qPoor.label == "Poor" && qPoor.notes.contains("No location fix") && qPoor.notes.contains("Weak signal (-92 dBm)"), "\(qPoor)")

// Fingerprints survive case and service order changes.
let fp1 = Fingerprint.ble(type: "FLOCK", mfgId: "0x09C8", services: "0x180F;0xFE9F", name: "Flock-AB12")
let fp2 = Fingerprint.ble(type: "flock", mfgId: "0x09c8", services: "0xFE9F;0x180F", name: "flock-ab12")
let fp3 = Fingerprint.ble(type: "AXON", mfgId: "0x09C8", services: "0x180F;0xFE9F", name: "Flock-AB12")
check("fingerprint stable across case and order", fp1 == fp2 && !fp1.isEmpty)
check("fingerprint changes with type", fp1 != fp3)
check("fingerprint empty without fields", Fingerprint.ble(type: "", mfgId: "", services: "", name: "").isEmpty)
check("fnv1a deterministic", Fingerprint.fnv1a("squatcher") == Fingerprint.fnv1a("squatcher") && Fingerprint.fnv1a("squatcher") != Fingerprint.fnv1a("squatcher2"))

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
let rec = ObservationRecord(id: "ble:X:s1", kind: .ble, source: .bluetooth, firstSeen: t0, lastSeen: t0.addingTimeInterval(10), deviceKey: "X", name: "Flock-AB12", fingerprint: "fp1")
check("group key prefers device address", rec.groupKey == "X" && rec.displayTitle == "Flock-AB12" && rec.timestamp == rec.lastSeen)
let recFp = ObservationRecord(id: "legacy:1", kind: .ble, source: .bluetooth, firstSeen: t0, lastSeen: t0, fingerprint: "fp9")
check("group key falls back to fingerprint", recFp.groupKey == "fp9")
let recId = ObservationRecord(id: "siren:1", kind: .siren, source: .audio, firstSeen: t0, lastSeen: t0)
check("group key falls back to id", recId.groupKey == "siren:1" && recId.displayTitle == "Siren event")

// MARK: - Correlation

func feature(key: String = "", type: String = "", mfg: String = "", services: [String] = [], name: String = "", lat: Double? = nil, lon: Double? = nil, acc: Double = 10) -> CorrelationFeature {
    CorrelationFeature(deviceKey: key, type: type, vendor: "", mfgId: mfg, services: services, name: name, lat: lat, lon: lon, acc: lat == nil ? nil : acc, firstSeen: t0, lastSeen: t0)
}

let flockA = feature(key: "A", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12")
let flockA2 = feature(key: "A", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12")
let flockRotated = feature(key: "B", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12")
let axon = feature(key: "C", type: "AXON", mfg: "0x0001", services: [], name: "Axon")
let blank1 = feature()
let blank2 = feature()
let otherMfg = feature(key: "D", type: "FLOCK", mfg: "0x004C", services: ["0x180F"], name: "Flock-AB12")
let oneService = feature(key: "E", type: "FLOCK", mfg: "0x09C8", services: ["0x180F"], name: "OtherDevice")
let flockFarA = feature(key: "F", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12", lat: 40.0, lon: -121.0, acc: 10)
let flockFarB = feature(key: "F", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12", lat: 40.05, lon: -121.0, acc: 10)
let flockNearA = feature(key: "N1", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12", lat: 39.10131, lon: -121.60678, acc: 8)
let flockNearB = feature(key: "N2", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12", lat: 39.10138, lon: -121.60670, acc: 12)

check("same device key is likely", CorrelationEngine.compare(flockA, flockA2).outcome == .likely)
check("rotated address with same shape is possible", CorrelationEngine.compare(flockA, flockRotated).outcome == .possible)
check("rotated address explains address rotation", CorrelationEngine.compare(flockA, flockRotated).reasons.first?.contains("device address") == false && CorrelationEngine.compare(flockA, flockRotated).reasons.contains { $0.contains("Same signature type") })
check("different type is unrelated", CorrelationEngine.compare(flockA, axon).outcome == .unrelated)
check("different manufacturer is unrelated", CorrelationEngine.compare(flockA, otherMfg).outcome == .unrelated)
check("one shared service only is insufficient", CorrelationEngine.compare(flockA, oneService).outcome == .insufficient)
check("empty adverts are insufficient", CorrelationEngine.compare(blank1, blank2).outcome == .insufficient)
let farSame = CorrelationEngine.compare(flockFarA, flockFarB)
check("same key far apart stays likely with a note", farSame.outcome == .likely && farSame.reasons.contains { $0.contains("m apart") }, "\(farSame.reasons)")
let farRotated = CorrelationEngine.compare(flockFarA, feature(key: "Z", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-AB12", lat: 41.5, lon: -121.0, acc: 10))
check("same shape far apart is not possible", farRotated.outcome == .insufficient && farRotated.reasons.contains { $0.contains("km apart") }, "\(farRotated.outcome) \(farRotated.score) \(farRotated.reasons)")
let nearResult = CorrelationEngine.compare(flockNearA, flockNearB)
check("positions within GPS accuracy add evidence", nearResult.outcome == .possible && nearResult.reasons.contains { $0.contains("GPS accuracy") }, "\(nearResult.reasons)")
check("distance zero", CorrelationEngine.distanceMeters(lat1: 39.1, lon1: -121.6, lat2: 39.1, lon2: -121.6) < 0.01)
check("distance about 111 km per degree", abs(CorrelationEngine.distanceMeters(lat1: 0, lon1: 0, lat2: 1, lon2: 0) - 111_195) < 500)

// MARK: - Profiles

let p1 = ObservationRecord(id: "ble:X:s1", kind: .ble, source: .bluetooth, firstSeen: t0, lastSeen: t0, count: 5, bestRssi: -70, deviceKey: "X", sessionKey: "s1", name: "", classification: strong)
let p2 = ObservationRecord(id: "ble:X:s2", kind: .ble, source: .bluetooth, firstSeen: t0.addingTimeInterval(3600), lastSeen: t0.addingTimeInterval(3600), count: 3, bestRssi: -60, deviceKey: "X", sessionKey: "s2", name: "Flock-1", classification: strong)
let pTest = ObservationRecord(id: "ble:Y:s1", kind: .ble, source: .bluetooth, origin: .test, firstSeen: t0, lastSeen: t0, count: 50, deviceKey: "Y", sessionKey: "s1", name: "Demo")
let pNoKey = ObservationRecord(id: "legacy:1", kind: .ble, source: .bluetooth, firstSeen: t0, lastSeen: t0, count: 1, fingerprint: "fp1")
let pWifi = ObservationRecord(id: "wifi:10.0.0.5:20261224", kind: .wifiHost, source: .wifi, firstSeen: t0, lastSeen: t0, deviceKey: "10.0.0.5", sessionKey: "20261224", name: "printer")
let profiles = ProfileBuilder.build(from: [p1, p2, pTest, pNoKey, pWifi])
let bleProfile = profiles.first { $0.key == "ble:X" }
check("profile groups by device address", bleProfile != nil && bleProfile?.observationCount == 2 && bleProfile?.advertCount == 8 && bleProfile?.sessionCount == 2, "\(profiles.count) profiles")
check("profile label uses latest name", bleProfile?.label == "Flock-1", "\(bleProfile?.label ?? "nil")")
check("profile best rssi and level", bleProfile?.bestRssi == -70 && bleProfile?.bestLevel == .strong)
check("test rows excluded from profiles", !profiles.contains { $0.key.contains("Y") })
check("records without address excluded", !profiles.contains { $0.key.contains("legacy") })
check("wifi host profile built", profiles.contains { $0.key == "wifi_host:10.0.0.5" && $0.kind == .wifiHost })
check("profiles sorted by last seen", profiles == profiles.sorted { $0.lastSeen > $1.lastSeen })
check("profile id is deterministic", ProfileBuilder.build(from: [p1, p2]).first?.id == bleProfile?.id)

// MARK: - Period windows

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "UTC")!
let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 15, minute: 30))!
let today = PeriodWindow.today.bounds(now: ref, calendar: cal)
check("today starts at midnight", today.start == cal.startOfDay(for: ref) && today.end == ref)
check("today previous is yesterday", today.previousStart == cal.date(byAdding: .day, value: -1, to: today.start)! && today.previousEnd == ref.addingTimeInterval(-86400))
let week = PeriodWindow.last7Days.bounds(now: ref, calendar: cal)
check("7 days spans seven calendar days", week.start == cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: ref))! && week.previousEnd == week.start)
let all = PeriodWindow.allTime.bounds(now: ref, calendar: cal)
check("all time has no previous period", all.previousStart == nil && all.previousEnd == nil && all.start.timeIntervalSince1970 == 0)

// MARK: - Comparison and summary

var cur = AnalysisStats()
cur.adverts = 50
cur.groups = 5
cur.groupKeys = ["a", "b", "c", "d", "e"]
cur.previousKeys = ["a", "b"]
cur.matchedGroups = 2
cur.matchCountsByType = ["FLOCK": 1, "AIRTAG": 1]
cur.wifiHosts = 4
cur.flaggedHosts = 1
cur.sirenEvents = 2
cur.sirenSeconds = 9.4
cur.sirenPatterns = ["Wail": 1, "Yelp": 1]

var prev = AnalysisStats()
prev.adverts = 40
prev.groups = 4
prev.groupKeys = ["a", "b", "x", "y"]
prev.matchCountsByType = ["FLOCK": 2, "AXON": 1]
prev.wifiHosts = 1
prev.flaggedHosts = 0
prev.sirenEvents = 1
prev.sirenSeconds = 3.2

check("returning and new groups", cur.returningGroups == 2 && cur.newGroups == 3, "\(cur.returningGroups) \(cur.newGroups)")
let cmp = AnalysisEngine.compare(current: cur, previous: prev)
check("comparison finds new and dropped types", cmp.newTypes == ["AIRTAG"] && cmp.droppedTypes == ["AXON"], "\(cmp.newTypes) \(cmp.droppedTypes)")
check("comparison counts groups not observed again", cmp.groupsNotObservedAgain == 2 && cmp.returningGroups == 2, "\(cmp.groupsNotObservedAgain) \(cmp.returningGroups)")
check("comparison states advert delta", cmp.lines.contains { $0.contains("50 vs 40 (+10)") }, "\(cmp.lines)")
check("comparison states host delta", cmp.lines.contains { $0.contains("hosts: 4 vs 1 (+3)") }, "\(cmp.lines)")
check("comparison warns about absence", cmp.lines.contains { $0.contains("not proof") })
let cmpNil = AnalysisEngine.compare(current: cur, previous: nil)
check("no previous period", cmpNil.lines.count == 1 && cmpNil.lines[0].contains("nothing to compare"))

let summary = SummaryEngine.summary(cur, periodAdverb: "today", comparison: cmp)
check("summary states advert count", summary.contains { $0 == "During this period (today), 50 Bluetooth advertisements were observed across 5 distinct observation groups." }, "\(summary)")
check("summary states matches with counts", summary.contains { $0.contains("2 groups matched firmware signatures (AIRTAG 1, FLOCK 1)") }, "\(summary)")
check("summary states returning and new", summary.contains { $0.contains("2 previously observed groups appeared again") } && summary.contains { $0.contains("3 groups were not seen before this period") }, "\(summary)")
check("summary states hosts", summary.contains { $0.contains("stored 4 hosts; 1 carried a firmware match") }, "\(summary)")
check("summary states siren total", summary.contains { $0.contains("logged 2 events totalling 9.4 s (Wail 1, Yelp 1)") }, "\(summary)")
check("summary includes comparison lines", summary.contains { $0.contains("Bluetooth adverts: 50 vs 40") })

let quietSummary = SummaryEngine.summary(AnalysisStats(), periodAdverb: "today")
check("empty summary is honest", quietSummary.contains { $0.contains("no Bluetooth advertisements were observed") } && quietSummary.contains { $0.contains("No group matched firmware signatures") } && quietSummary.contains { $0.contains("logged no events") }, "\(quietSummary)")
var one = AnalysisStats()
one.adverts = 1
one.groups = 1
one.groupKeys = ["only"]
one.previousKeys = []
one.matchedGroups = 1
one.matchCountsByType = ["TILE": 1]
let oneSummary = SummaryEngine.summary(one, periodAdverb: "today")
check("singular wording", oneSummary.contains { $0.contains("1 Bluetooth advertisement was observed across 1 distinct observation group.") } && oneSummary.contains { $0.contains("1 group matched firmware signatures (TILE 1).") } && !oneSummary.contains { $0.contains("previously observed group") }, "\(oneSummary)")
check("plural helper", SummaryEngine.plural(1, "group") == "1 group" && SummaryEngine.plural(2, "group") == "2 groups" && SummaryEngine.plural(0, "group") == "0 groups")
check("signed helper", AnalysisEngine.signed(3) == "+3" && AnalysisEngine.signed(0) == "0" && AnalysisEngine.signed(-2) == "-2")

// MARK: - Report documents

let gen = Date(timeIntervalSince1970: 1_800_000_000)
let doc = ReportDocument(
    kind: .bluetooth,
    generatedAt: gen,
    appVersion: AppInfo.version,
    firmwareVersion: AppInfo.firmware,
    sections: [
        ReportDocument.Section(title: "Bluetooth observations", lines: ["During this period (today), 50 Bluetooth advertisements were observed across 5 distinct observation groups."]),
        ReportDocument.Section(title: "Empty section", lines: []),
    ],
    limitations: ReportDocument.standardLimitations
)
let reportText = doc.text()
check("report heading", reportText.hasPrefix("BLUETOOTH REPORT\nGenerated: 2027-01-15T08:00:00Z\nApp: Squatcher 19.0 · Firmware SquatchWatch 1.56.0"), "\(reportText.prefix(100))")
check("report sections and indent", reportText.contains("BLUETOOTH OBSERVATIONS\n  During this period") && reportText.contains("EMPTY SECTION\n  (none)"))
check("report has limitations and end", reportText.contains("LIMITATIONS") && reportText.contains("Siren classification is a loudness-and-tone heuristic") && reportText.hasSuffix("END OF REPORT\n"))
check("report covers six kinds", ReportKind.allCases.count == 6 && ReportKind.allCases.map { $0.heading }.allSatisfy { !$0.isEmpty })
if let data = doc.jsonData(), let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
    let sections = obj["sections"] as? [[String: Any]]
    check("report json fields", (obj["report"] as? String) == "bluetooth" && (obj["app_version"] as? String) == AppInfo.version && (obj["firmware_version"] as? String) == AppInfo.firmware && sections?.count == 2)
    check("report json limitations", (obj["limitations"] as? [String])?.count == ReportDocument.standardLimitations.count)
} else {
    check("report json fields", false, "JSON did not parse")
}
check("report ISO date in UTC", ReportDocument.iso(gen) == "2027-01-15T08:00:00Z", ReportDocument.iso(gen))

// MARK: - Signature catalog

let catalogTypes = ["FLOCK", "AXON", "META", "SKIMMER", "RAVEN", "AIRTAG", "DRONE", "ALPR", "CAMERA", "RING", "SAMSUNG_TAG", "GOOGLE_TAG", "TILE", "IBEACON", "HACKER", "LISTENER"]
for type in catalogTypes {
    let info = SignatureCatalog.info(for: type)
    check("catalog entry \(type)", info != nil && info?.summary.isEmpty == false && info?.limitation.isEmpty == false && info?.type == type)
}
check("catalog lookup is case-insensitive", SignatureCatalog.info(for: "flock")?.type == "FLOCK")
check("catalog unknown type is nil", SignatureCatalog.info(for: "NOPE") == nil)
check("catalog has unique type codes", Set(SignatureCatalog.all.map { $0.type }).count == SignatureCatalog.all.count)
check("catalog version matches firmware", SignatureCatalog.version == AppInfo.firmware)

// MARK: - Siren analyzer

for result in SirenSelfTest.runAll() {
    check("siren: \(result.name)", result.passed, result.detail)
}

for level in [-30.0, -46.0, -56.0] {
    let d = SirenSelfTest.decide(SirenSelfTest.wail(db: level, tonal: 22))
    check("wail at \(Int(level)) dBFS", d.active && d.pattern == "Wail", "\(d.pattern) \(d.confidence)")
}
for level in [-30.0, -46.0, -52.0] {
    let d = SirenSelfTest.decide(SirenSelfTest.yelp(db: level, tonal: level < -46 ? 10.5 : 22))
    check("yelp at \(Int(level)) dBFS", d.active && d.pattern == "Yelp", "\(d.pattern) \(d.confidence)")
}
for level in [-30.0, -50.0] {
    let d = SirenSelfTest.decide(SirenSelfTest.hilo(db: level, tonal: level < -46 ? 10.5 : 22))
    check("hi-lo at \(Int(level)) dBFS", d.active && d.pattern == "Hi-lo", "\(d.pattern) \(d.confidence)")
}

let hiloFast = SirenSelfTest.decide(SirenSelfTest.steps(db: -30, tonal: 22) { Int($0 / 0.25) % 2 == 0 ? 700 : 1300 })
check("hi-lo 0.25 s dwell", hiloFast.active && hiloFast.pattern == "Hi-lo", "\(hiloFast.pattern) dwell \(hiloFast.dwell)")
let hiloSlow = SirenSelfTest.decide(SirenSelfTest.steps(db: -30, tonal: 22) { Int($0 / 0.6) % 2 == 0 ? 700 : 1300 })
check("hi-lo 0.6 s dwell", hiloSlow.active && hiloSlow.pattern == "Hi-lo", "\(hiloSlow.pattern) dwell \(hiloSlow.dwell)")

let lowMargin = SirenSelfTest.decide(SirenSelfTest.wail(db: -30, tonal: 7.5))
check("low tonal margin is not strong", lowMargin.active && lowMargin.quality != .strong, "\(lowMargin.quality.label) \(lowMargin.confidence)")
let highTone = SirenSelfTest.decide(SirenSelfTest.wail(db: -25, tonal: 60))
check("confidence stays within 0...1", highTone.confidence > 0 && highTone.confidence <= 1 && highTone.quality == .strong, "\(highTone.confidence)")

let analyzer = SirenAnalyzer()
for frame in SirenSelfTest.wail() { _ = analyzer.process(frame) }
check("analyzer keeps only recent history", analyzer.history.count == 61 && analyzer.history.first?.t == 0)
analyzer.reset()
check("analyzer reset clears history", analyzer.history.isEmpty)
analyzer.sensitivity = .high
for frame in SirenSelfTest.wail() { _ = analyzer.process(frame) }
let beforeChange = analyzer.history.count
analyzer.sensitivity = .low
check("changing sensitivity clears the window", beforeChange > 0 && analyzer.history.isEmpty)

let noSiren = SirenSelfTest.decide(SirenSelfTest.steps(db: -25, tonal: 22) { t in t < 1.5 ? 700 : 700 })
check("constant tone is rejected", !noSiren.active)
let slowDrift = SirenSelfTest.decide(SirenSelfTest.steps(db: -25, tonal: 22) { t in 800 + t * 20 })
check("slow drift below 90 Hz is rejected", !slowDrift.active)
let tooBrief = SirenSelfTest.decide(Array(SirenSelfTest.wail().prefix(12)))
check("brief tone is rejected", !tooBrief.active)

// MARK: - Result

print("")
print("Core tests: \(passed) passed, \(failed) failed")
if failed > 0 {
    exit(1)
}
