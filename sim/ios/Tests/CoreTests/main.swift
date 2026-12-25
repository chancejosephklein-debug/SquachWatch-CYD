import Foundation

// ScanLogStore asks the firmware for the path of the scan file being written.
// The Core tests never run a scan, so this stub answers "no active file".
@_silgen_name("sqw_ios_scan_file")
func sqw_ios_scan_file() -> UnsafePointer<CChar>? { nil }

// Core logic tests for Squatcher v19. Compiled with swiftc on the macOS build
// runner together with the Foundation-only files in sim/ios/App/Core and the
// scan log parser. Every input is synthetic; nothing here touches the phone
// or the logs.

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
check("confidence levels are ordered", ConfidenceLevel.strong.rank > ConfidenceLevel.partial.rank && ConfidenceLevel.partial.rank > ConfidenceLevel.weak.rank && ConfidenceLevel.weak.rank > ConfidenceLevel.unknown.rank)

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
check("report heading", reportText.hasPrefix("BLUETOOTH REPORT\nGenerated: 2027-01-15T08:00:00Z\nApp: Squatcher 20.0 · Firmware SquatchWatch 1.56.0"), "\(reportText.prefix(100))")
check("report sections and indent", reportText.contains("BLUETOOTH OBSERVATIONS\n  During this period") && reportText.contains("EMPTY SECTION\n  (none)"))
check("report has limitations and end", reportText.contains("LIMITATIONS") && reportText.contains("Siren classification is a loudness-and-tone heuristic") && reportText.hasSuffix("END OF REPORT\n"))
check("report covers seven kinds", ReportKind.allCases.count == 7 && ReportKind.allCases.map { $0.heading }.allSatisfy { !$0.isEmpty } && ReportKind.route.heading == "ROUTE REPORT")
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

// MARK: - Release audit: test data, scale, gaps and field-file edge cases

// Diagnostics demo rows carry a reserved local-use address prefix.
check("test marker matches demo rows", TestMarker.isTestRow(mac: "02:5A:51:00:00:01") && TestMarker.isTestRow(mac: "02:5a:51:aa:bb:cc"))
check("test marker ignores real addresses", !TestMarker.isTestRow(mac: "02:5A:52:00:00:01") && !TestMarker.isTestRow(mac: "A4:5E:60:AB:CD:EF") && !TestMarker.isTestRow(mac: ""))

// Detection CSV parsing: columns, missing columns, CRLF, FAKE accuracy, test rows, totals.
let csv = "2026-12-24T08:00:00Z,FLOCK,-62,A4:5E:60:01:02:03,37,Flock-BLE,Flock-AB12,39.10131,-121.60678,8\n"
    + "2026-12-24T08:00:05Z,AIRTAG,-71,02:5A:51:00:00:01,0,Apple,AirTag,,,\n"
    + "not-a-time,AXON,-80,AA:BB:CC:DD:EE:FF,0,Axon,,\n"
    + "2026-12-24T08:01:00Z,AXON,-55,AA:BB:CC:DD:EE:01,0,Axon,BodyCam,39.1,-121.6,FAKE\r\n"
    + "short,row,only\n"
    + "\n"
let detRows = DetectionCSV.parse(csv)
check("detection csv keeps valid rows and line numbers", detRows.count == 4 && detRows.map { $0.id } == [1, 2, 3, 4], "\(detRows.count)")
check("detection csv columns", detRows[0].type == "FLOCK" && detRows[0].rssi == -62 && detRows[0].mac == "A4:5E:60:01:02:03" && detRows[0].channel == 37 && detRows[0].vendor == "Flock-BLE" && detRows[0].name == "Flock-AB12" && detRows[0].accuracy == "±8 m" && detRows[0].hasLocation)
check("detection csv undated row keeps raw time", detRows[2].when == nil && detRows[2].timeText == "not-a-time" && !detRows[2].hasLocation)
check("detection csv hides FAKE accuracy", detRows[3].accuracy == "" && detRows[3].hasLocation)
check("detection csv flags demo rows only", detRows[1].isTest && !detRows[0].isTest && !detRows[3].isTest)
let detTotals = DetectionCSV.totals(detRows)
check("detection totals leave test rows out", detTotals.records == 3 && detTotals.hiddenTestRows == 1 && detTotals.typeCounts == ["FLOCK": 1, "AXON": 2] && detTotals.strongestRssi == -55, "\(detTotals)")
check("detection totals span both clock times", detTotals.first != nil && detTotals.last != nil && detTotals.last!.timeIntervalSince(detTotals.first!) == 60)
let headerOnly = DetectionCSV.parse("when,type,rssi,mac,channel,vendor,name\n")
check("detection csv skips a header row", headerOnly.isEmpty)

// Repeated Bluetooth advertisements and device reappearance.
check("advert delta first sight counts all", AdvertCounter.delta(adverts: 3, previousAdverts: nil, sameInstance: false) == 3)
check("advert delta repeated ticks", AdvertCounter.delta(adverts: 5, previousAdverts: 3, sameInstance: true) == 2 && AdvertCounter.delta(adverts: 9, previousAdverts: 5, sameInstance: true) == 4)
check("advert delta quiet tick is zero", AdvertCounter.delta(adverts: 9, previousAdverts: 9, sameInstance: true) == 0)
check("advert delta reappearance counts from one", AdvertCounter.delta(adverts: 1, previousAdverts: 9, sameInstance: false) == 1)
check("advert delta restarted counter with same instance", AdvertCounter.delta(adverts: 2, previousAdverts: 9, sameInstance: true) == 2)
check("advert delta negative input clamps", AdvertCounter.delta(adverts: -4, previousAdverts: nil, sameInstance: false) == 0)

// Large historical dataset: 12,000 records across 1,500 addresses and 8 sessions,
// plus a Wi-Fi host and a burst of test rows that must stay out.
var bigRecords: [ObservationRecord] = []
let bigBase = Date(timeIntervalSince1970: 1_790_000_000)
let flockClass = ClassificationScorer.make(type: "FLOCK", title: "FLOCK BLE", vendor: "Flock-BLE", grade: "HIGH CONF", factors: [])
for session in 0..<8 {
    for device in 0..<1_500 {
        let key = String(format: "AA:BB:CC:%02X:%02X", (device >> 8) & 0xFF, device & 0xFF)
        let start = bigBase.addingTimeInterval(Double(session) * 3600 + Double(device) * 2)
        bigRecords.append(ObservationRecord(
            id: "ble:\(key):s\(session)", kind: .ble, source: .bluetooth,
            firstSeen: start, lastSeen: start.addingTimeInterval(30),
            count: 1 + ((session + device) % 7), bestRssi: -40 - (device % 50), deviceKey: key, sessionKey: "s\(session)",
            name: device % 3 == 0 ? "Flock-\(device)" : "", classification: device % 5 == 0 ? flockClass : nil
        ))
    }
}
bigRecords.append(ObservationRecord(id: "wifi:1", kind: .wifiHost, source: .wifi, firstSeen: bigBase, lastSeen: bigBase, deviceKey: "10.0.0.7", sessionKey: "20261224"))
for t in 0..<500 {
    bigRecords.append(ObservationRecord(id: "test:\(t)", kind: .ble, source: .bluetooth, origin: .test, firstSeen: bigBase, lastSeen: bigBase, count: 99, deviceKey: "tester:demo", sessionKey: "tester", name: "Demo"))
}
let bigProfiles = ProfileBuilder.build(from: bigRecords)
let expectedAdverts = bigRecords.filter { $0.origin == .production }.reduce(0) { $0 + $1.count }
check("large dataset profiles cover every address", bigProfiles.filter { $0.kind == .ble }.count == 1_500 && bigProfiles.contains { $0.key == "wifi_host:10.0.0.7" }, "\(bigProfiles.count)")
check("large dataset advert totals are exact", bigProfiles.reduce(0) { $0 + $1.advertCount } == expectedAdverts, "\(bigProfiles.reduce(0) { $0 + $1.advertCount }) vs \(expectedAdverts)")
check("large dataset excludes test rows", !bigProfiles.contains { $0.key.contains("tester") })
check("large dataset profile ordering", zip(bigProfiles, bigProfiles.dropFirst()).allSatisfy { pair in pair.0.lastSeen >= pair.1.lastSeen })
check("large dataset first and last seen", bigProfiles.allSatisfy { $0.firstSeen <= $0.lastSeen && $0.sessionCount >= 1 })
let flockProfile = bigProfiles.first { $0.key == "ble:AA:BB:CC:00:00" }
check("large dataset sessions counted per address", flockProfile?.sessionCount == 8 && flockProfile?.observationCount == 8 && flockProfile?.type == "FLOCK" && flockProfile?.bestLevel == .strong, "\(flockProfile?.sessionCount ?? -1) \(flockProfile?.type ?? "nil")")

// Missing GPS fixes: correlation and quality still give useful answers.
let noFixA = feature(key: "G1", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-GG", lat: nil, lon: nil)
let noFixB = feature(key: "G2", type: "FLOCK", mfg: "0x09C8", services: ["0x180F", "0xFE9F"], name: "Flock-GG", lat: nil, lon: nil)
let noFix = CorrelationEngine.compare(noFixA, noFixB)
check("missing gps still compares advert evidence", noFix.outcome == .possible && noFix.reasons.contains { $0.contains("Same signature type") } && !noFix.reasons.contains { $0.contains("Positions") }, "\(noFix.outcome) \(noFix.reasons)")
let qNoFix = QualityAssessor.assess(rssi: -65, acc: nil, count: 4, hasLocation: false)
check("missing gps lowers quality, not the signal", qNoFix.label == "Fair" && qNoFix.notes == ["No location fix"], "\(qNoFix)")

// Audio gaps: a call or Siri gap must not merge frames across the gap.
let gapAnalyzer = SirenAnalyzer()
for frame in SirenSelfTest.wail() where frame.t <= 1.5 { _ = gapAnalyzer.process(frame) }
let halfway = gapAnalyzer.history.count
_ = gapAnalyzer.process(SirenFrame(t: 20.0, hz: 700, tonal: 22, db: -25))
check("analyzer drops frames before a long gap", gapAnalyzer.history.count == 1 && halfway >= 28, "\(gapAnalyzer.history.count) of \(halfway)")
check("no detection from one frame after a gap", !gapAnalyzer.process(SirenFrame(t: 20.05, hz: 710, tonal: 22, db: -25)).active)
for frame in SirenSelfTest.wail() {
    _ = gapAnalyzer.process(SirenFrame(t: 21 + frame.t, hz: frame.hz, tonal: frame.tonal, db: frame.db))
}
let afterGap = gapAnalyzer.process(SirenFrame(t: 24.05, hz: 650, tonal: 22, db: -25))
check("fresh sweep after a gap detects again", afterGap.active && afterGap.pattern == "Wail", "\(afterGap.pattern) \(afterGap.frames)")
let resetAfterGap = SirenAnalyzer()
for frame in SirenSelfTest.wail() { _ = resetAfterGap.process(frame) }
resetAfterGap.reset()
check("reset after an interruption starts clean", resetAfterGap.history.isEmpty && !resetAfterGap.process(SirenFrame(t: 30.0, hz: 700, tonal: 22, db: -25)).active)

// Exports stay valid at size: a big report keeps every line in text and JSON.
let bigLines = (0..<4_000).map { "Row \($0): FLOCK -\(40 + $0 % 50) dBm at 39.10\($0 % 100), -121.60\($0 % 100)" }
let bigDoc = ReportDocument(kind: .weekly, generatedAt: gen, appVersion: AppInfo.version, firmwareVersion: AppInfo.firmware, sections: [ReportDocument.Section(title: "Bluetooth observations", lines: bigLines)], limitations: ReportDocument.standardLimitations)
let bigText = bigDoc.text()
check("large report keeps every line", bigText.contains("Row 0:") && bigText.contains("Row 3999:") && bigText.hasSuffix("END OF REPORT\n"))
if let data = bigDoc.jsonData(), let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let sections = obj["sections"] as? [[String: Any]], let lines = sections.first?["lines"] as? [String] {
    check("large report json round trip", lines.count == 4_000 && lines.last == bigLines.last && data.count > 100_000, "\(lines.count) lines, \(data.count) bytes")
} else {
    check("large report json round trip", false, "JSON did not parse")
}

// Scan session files: interrupted, live, ended, Wi-Fi table, malformed rows.
let scanHeader = "first_seen,last_seen,seconds,adverts,best_rssi,last_rssi,category,type,vendor,conf,heading,name,id,hint,kind,connectable,tx,mfg_id,mfg_name,mfg_data,services,service_data,payloads,payload_count,lat,lon,acc,last_lat,last_lon,last_acc\n"
let scanRow = "2026-12-24T08:00:00Z,2026-12-24T08:00:30Z,30,12,-58,-61,FLOCK,FLOCK,Flock-BLE,HIGH CONF,FLOCK BLE,Flock-AB12,AA:BB:CC:DD:EE:FF,,FLOCK,true,128,0x09C8,,0102,0x180F,,AA;BB,2,39.10131,-121.60678,8,39.10131,-121.60678,8\n"
let wifiRow = "10.0.0.5,printer,Printer,FLOCK,Flock-Cam,HIGH CONF,FLOCK CAM,,RTSP:554,flock- camera name,2026-12-24T08:00:10Z,2026-12-24T08:00:20Z\n"
let interruptedText = "# started,2026-12-24T08:00:00Z\n# adverts,12\n" + scanHeader + scanRow + "wifi_address,wifi_name,wifi_kind,wifi_type,wifi_vendor,wifi_conf,wifi_heading,wifi_model,wifi_services,wifi_evidence,wifi_first,wifi_last\n" + wifiRow + "broken,row\n"
let sURL = URL(fileURLWithPath: "/tmp/scan-x.csv")
let sMod = Date(timeIntervalSince1970: 1_800_000_000)
let interrupted = ScanLogStore.parse(interruptedText, url: sURL, name: "scan-x.csv", live: false, modified: sMod)
check("interrupted scan is marked interrupted", interrupted.isInterrupted && interrupted.stateText == "Interrupted" && interrupted.endReasonText.contains("app closed"))
check("interrupted scan keeps devices and wifi", interrupted.devices.count == 1 && interrupted.wifi.count == 1 && interrupted.wifi.first?.flagged == true && interrupted.header["started"] == "2026-12-24T08:00:00Z", "\(interrupted.devices.count) \(interrupted.wifi.count)")
check("scan device columns", interrupted.devices[0].line == 4 && interrupted.devices[0].type == "FLOCK" && interrupted.devices[0].adverts == 12 && interrupted.devices[0].bestRssi == -58 && interrupted.devices[0].connectable && interrupted.devices[0].payloads == ["AA", "BB"] && interrupted.devices[0].lat == "39.10131" && interrupted.wifi[0].address == "10.0.0.5", "\(interrupted.devices[0])")
check("scan counts", interrupted.adverts == 12 && interrupted.matchedCount == 1 && interrupted.wifiFlaggedCount == 1)
let liveText = "# started,2026-12-24T09:00:00Z\n" + scanHeader + scanRow
let liveSession = ScanLogStore.parse(liveText, url: sURL, name: "scan-y.csv", live: true, modified: sMod)
check("live scan stays live without an end line", liveSession.live && !liveSession.isInterrupted && liveSession.stateText == "Scanning now" && liveSession.ended == nil)
let endedSession = ScanLogStore.parse(liveText + "# ended,2026-12-24T09:05:00Z\n# end_reason,permission\n", url: sURL, name: "scan-z.csv", live: true, modified: sMod)
check("ended scan closes with its reason", !endedSession.live && !endedSession.isInterrupted && endedSession.endReason == "permission" && endedSession.stateText == "Bluetooth permission off" && endedSession.durationSeconds == 300, "\(endedSession.stateText) \(endedSession.durationSeconds)")
let bgSession = ScanLogStore.parse(liveText + "# ended,2026-12-24T09:01:00Z\n# end_reason,background\n", url: sURL, name: "scan-b.csv", live: false, modified: sMod)
check("background stop keeps its own reason", bgSession.stateText == "App went to background" && bgSession.durationSeconds == 60)
let emptySession = ScanLogStore.parse("", url: sURL, name: "scan-e.csv", live: false, modified: sMod)
check("empty scan file is interrupted with no data", emptySession.devices.isEmpty && emptySession.wifi.isEmpty && emptySession.isInterrupted && emptySession.adverts == 0)

// MARK: - v20 Field Kit helpers

// Evidence tiers map the firmware grade to plain words.
check("tier strong", EvidenceTier.tier(level: .strong, isMatch: true) == .strongMatch)
check("tier partial", EvidenceTier.tier(level: .partial, isMatch: true) == .possibleMatch)
check("tier weak", EvidenceTier.tier(level: .weak, isMatch: true) == .unusual)
check("tier no match", EvidenceTier.tier(level: .strong, isMatch: false) == .none && EvidenceTier.tier(level: .unknown, isMatch: true) == .unusual)
check("tier texts", EvidenceTier.allCases.allSatisfy { !$0.label.isEmpty && !$0.detail.isEmpty } && EvidenceTier.none.label == "No signature match")

// Quiet hours and the repeat window.
check("quiet 22-7 late evening", AlertPolicy.inQuiet(hour: 23, start: 22, end: 7))
check("quiet 22-7 early morning", AlertPolicy.inQuiet(hour: 2, start: 22, end: 7))
check("quiet 22-7 ends at 7", !AlertPolicy.inQuiet(hour: 7, start: 22, end: 7) && !AlertPolicy.inQuiet(hour: 12, start: 22, end: 7) && !AlertPolicy.inQuiet(hour: 21, start: 22, end: 7))
check("quiet same hour is off", !AlertPolicy.inQuiet(hour: 5, start: 5, end: 5))
check("quiet daytime range", AlertPolicy.inQuiet(hour: 9, start: 9, end: 17) && !AlertPolicy.inQuiet(hour: 17, start: 9, end: 17) && !AlertPolicy.inQuiet(hour: 8, start: 9, end: 17))
let policy = AlertPolicy(quietEnabled: true, quietStartHour: 22, quietEndHour: 7, repeatMinutes: 5)
var quietCal = Calendar(identifier: .gregorian)
quietCal.timeZone = TimeZone(secondsFromGMT: 0)!
let lateDate = quietCal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 23, minute: 30))!
let noonDate = quietCal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12, minute: 0))!
check("policy quiet at 11:30 PM", policy.isQuiet(now: lateDate, calendar: quietCal) && !policy.isQuiet(now: noonDate, calendar: quietCal))
check("policy quiet off switch", !AlertPolicy(quietEnabled: false, quietStartHour: 22, quietEndHour: 7, repeatMinutes: 5).isQuiet(now: lateDate, calendar: quietCal))
let repeatBase = Date(timeIntervalSince1970: 1_800_000_000)
check("repeat allows first alert", AlertPolicy.allowsRepeat(last: nil, now: repeatBase, minutes: 5))
check("repeat blocks inside window", !AlertPolicy.allowsRepeat(last: repeatBase, now: repeatBase.addingTimeInterval(240), minutes: 5))
check("repeat allows after window", AlertPolicy.allowsRepeat(last: repeatBase, now: repeatBase.addingTimeInterval(300), minutes: 5))
check("repeat window off", AlertPolicy.allowsRepeat(last: repeatBase, now: repeatBase.addingTimeInterval(1), minutes: 0))
check("hour titles", AlertPolicy.hourTitle(0) == "12 AM" && AlertPolicy.hourTitle(7) == "7 AM" && AlertPolicy.hourTitle(12) == "12 PM" && AlertPolicy.hourTitle(22) == "10 PM")
check("repeat titles", AlertPolicy.repeatTitle(0) == "Every alert" && AlertPolicy.repeatTitle(5) == "Once per 5 min")

// The user's own feedback counts.
var fb = FeedbackStats()
check("empty feedback stats", fb.total == 0 && fb.lines.isEmpty && fb.line(for: "detection") == nil)
fb.add(kind: "detection", label: .real)
fb.add(kind: "detection", label: .real)
fb.add(kind: "detection", label: .notReal)
fb.add(kind: "siren", label: .unsure)
check("feedback total", fb.total == 4)
check("feedback hit rate line", fb.line(for: "detection") == "Detection: 2 real, 1 not real · 67% of judged alerts were real", fb.line(for: "detection") ?? "nil")
check("feedback unsure line", fb.line(for: "siren") == "Siren: 1 unsure" && fb.lines.count == 2)

// Coverage wording.
check("coverage durations", CoverageReport.duration(45) == "45 s" && CoverageReport.duration(120) == "2 min" && CoverageReport.duration(3600) == "1 h" && CoverageReport.duration(4380) == "1 h 13 min")
let cov = CoverageSnapshot(started: gen, sessionSeconds: 3600, bleSeconds: 2700, bleGaps: 2, wifiSweeps: 4, sirenSeconds: 90, adverts: 1200)
let covLines = CoverageReport.lines(cov)
check("coverage lines", covLines.contains("Session: 1 h") && covLines.contains("Bluetooth on for 45 min of 1 h · 2 pauses") && covLines.contains("Wi-Fi sweeps completed: 4") && covLines.contains("Microphone listened for 1 min"), "\(covLines)")
check("coverage limits line", covLines.last?.hasPrefix("Not checked:") == true && CoverageReport.lines(CoverageSnapshot()).contains("Bluetooth on for 0 s of 0 s"))

// Follow-me check: same advert shape in separate places.
let fmBase = Date(timeIntervalSince1970: 1_800_000_000)
func fms(_ fp: String, _ key: String, _ lat: Double?, _ lon: Double?, name: String = "", type: String = "", offset: Double = 0) -> FollowMeSighting {
    FollowMeSighting(fingerprint: fp, deviceKey: key, name: name, type: type, lat: lat, lon: lon, firstSeen: fmBase.addingTimeInterval(offset), lastSeen: fmBase.addingTimeInterval(offset + 60))
}
let homeS = fms("fpA", "AA:01", 39.0, -121.0, name: "Tag", type: "AIRTAG")
let homeS2 = fms("fpA", "AA:02", 39.0, -121.0, offset: 100)
let townS = fms("fpA", "AA:03", 39.02, -121.0, name: "Tag", type: "AIRTAG", offset: 3600)
let roadS = fms("fpA", "AA:04", 39.0, -121.02, name: "Tag", offset: 7200)
let follow = FollowMeAnalyzer.analyze([homeS, homeS2, townS, roadS])
check("follow-me finds cross-place shape", follow.count == 1 && follow[0].places == 3 && follow[0].addresses == 4 && follow[0].spanMeters > 1500 && follow[0].label == "Tag" && follow[0].type == "AIRTAG", "\(follow.first?.places ?? 0) places")
check("follow-me lists reasons", follow.first?.reasons.contains(where: { $0.contains("separate places") }) == true && follow.first?.reasons.contains(where: { $0.contains("does not prove") }) == true)
let samePlace = FollowMeAnalyzer.analyze([fms("fpB", "BB:01", 39.0, -121.0), fms("fpB", "BB:02", 39.0005, -121.0, offset: 50)])
check("follow-me ignores one place", samePlace.isEmpty)
let oneAddr = FollowMeAnalyzer.analyze([fms("fpC", "CC:01", 39.0, -121.0), fms("fpC", "CC:01", 39.03, -121.0, offset: 500)])
check("follow-me works with one address", oneAddr.count == 1 && oneAddr[0].addresses == 1 && oneAddr[0].places == 2)
let noLoc = FollowMeAnalyzer.analyze([fms("fpD", "DD:01", nil, nil), fms("fpD", "DD:02", 39.0, -121.0), fms("", "EE:01", 39.0, -121.0), fms("", "EE:02", 39.05, -121.0)])
check("follow-me skips missing locations and empty shapes", noLoc.isEmpty)
let twoShapes = FollowMeAnalyzer.analyze([fms("fpE", "E1", 39.0, -121.0), fms("fpE", "E1", 39.03, -121.0), fms("fpF", "F1", 39.0, -121.0), fms("fpF", "F1", 39.0, -121.03)])
check("follow-me keeps shapes separate", twoShapes.count == 2 && Set(twoShapes.map { $0.fingerprint }) == Set(["fpE", "fpF"]))

// Places and freshness.
let places = [PlacePoint(id: "1", name: "Home", lat: 39.0, lon: -121.0), PlacePoint(id: "2", name: "Work", lat: 39.1, lon: -121.0)]
check("nearest place", PlaceMatch.nearest(lat: 39.0005, lon: -121.0, places: places)?.name == "Home")
check("nearest place far away", PlaceMatch.nearest(lat: 40.0, lon: -121.0, places: places) == nil && PlaceMatch.nearest(lat: 39.0005, lon: -121.0, places: []) == nil)
check("nearest place picks the closer one", PlaceMatch.nearest(lat: 39.099, lon: -121.0, places: places)?.name == "Work")
let freshBase = Date(timeIntervalSince1970: 1_800_000_000)
check("freshness text", Freshness.ageText(since: freshBase, now: freshBase.addingTimeInterval(2)) == "just now" && Freshness.ageText(since: freshBase, now: freshBase.addingTimeInterval(30)) == "30 s ago" && Freshness.ageText(since: freshBase, now: freshBase.addingTimeInterval(300)) == "5 min ago" && Freshness.ageText(since: freshBase, now: freshBase.addingTimeInterval(7300)) == "2 h ago" && Freshness.ageText(since: freshBase, now: freshBase.addingTimeInterval(3 * 86400)) == "3 d ago")
check("freshness stale check", Freshness.isStale(since: freshBase, now: freshBase.addingTimeInterval(120), after: 60) && !Freshness.isStale(since: freshBase, now: freshBase.addingTimeInterval(30), after: 60))

// WAV clip data.
let pcm = WavWriter.pcm16Mono(samples: [0, 0.5, -0.5, 1.0, -1.0], sampleRate: 16000)
let pcmBytes = [UInt8](pcm)
func le16At(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | (Int(b[o + 1]) << 8) }
func le32At(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | (Int(b[o + 1]) << 8) | (Int(b[o + 2]) << 16) | (Int(b[o + 3]) << 24) }
check("wav header", pcm.count == 54 && String(bytes: pcmBytes[0..<4], encoding: .ascii) == "RIFF" && String(bytes: pcmBytes[8..<12], encoding: .ascii) == "WAVE" && le32At(pcmBytes, 4) == 46 && le16At(pcmBytes, 22) == 1 && le32At(pcmBytes, 24) == 16000 && le16At(pcmBytes, 34) == 16 && String(bytes: pcmBytes[36..<40], encoding: .ascii) == "data" && le32At(pcmBytes, 40) == 10, "\(pcm.count) bytes")
check("wav samples", Int16(bitPattern: UInt16(le16At(pcmBytes, 44))) == 0 && Int16(bitPattern: UInt16(le16At(pcmBytes, 46))) == 16383 && Int16(bitPattern: UInt16(le16At(pcmBytes, 48))) == -16383 && Int16(bitPattern: UInt16(le16At(pcmBytes, 50))) == 32767 && Int16(bitPattern: UInt16(le16At(pcmBytes, 52))) == -32767)

// ZIP backup writer and reader.
check("crc32 check value", ZipArchive.crc32(Data("123456789".utf8)) == 0xCBF43926)
let zipEntries = [ZipArchive.Entry(name: "SquachWatch-Logs/notes.txt", data: Data("hello siren\n".utf8)), ZipArchive.Entry(name: "empty.bin", data: Data()), ZipArchive.Entry(name: "ApplicationSupport/SquachWatch/raw.bin", data: Data([0, 1, 2, 255, 128]))]
let zipData = ZipArchive.make(entries: zipEntries, date: gen)
check("zip starts with local header", zipData.count > 100 && zipData.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
let unzipped = ZipArchive.extract(zipData)
check("zip round trip", unzipped.count == 3 && unzipped["SquachWatch-Logs/notes.txt"] == Data("hello siren\n".utf8) && unzipped["empty.bin"] == Data() && unzipped["ApplicationSupport/SquachWatch/raw.bin"] == Data([0, 1, 2, 255, 128]))
check("zip reader rejects garbage", ZipArchive.extract(Data("not a zip".utf8)).isEmpty && ZipArchive.make(entries: []).count == 22)

// Room-noise calibration raises the tone floor but never hides every siren.
let calAnalyzer = SirenAnalyzer()
calAnalyzer.noiseFloorDb = -50
check("calibration floor from noisy room", abs(calAnalyzer.calibrationFloor - (-38)) < 0.001 && abs(calAnalyzer.effectiveFloor - (-38)) < 0.001, "\(calAnalyzer.calibrationFloor)")
var calLoud = SirenDecision(active: false, pattern: "", confidence: 0, quality: .weak, span: 0, rangeHz: 0, reversals: 0, dwell: 0, frames: 0, levelDb: -90, dominantHz: 0, tonal: 0)
for frame in SirenSelfTest.wail(db: -30, tonal: 22) { calLoud = calAnalyzer.process(frame) }
let calRejected = SirenSelfTest.decide(SirenSelfTest.wail(db: -42, tonal: 22), noiseFloorDb: -50)
check("calibration keeps a loud siren", calLoud.active && calLoud.pattern == "Wail")
check("calibration rejects a tone under the raised floor", !calRejected.active, calRejected.pattern)
let quietRoom = SirenAnalyzer()
quietRoom.noiseFloorDb = -64
check("calibration floor from quiet room", abs(quietRoom.calibrationFloor - (-52)) < 0.001 && abs(quietRoom.effectiveFloor - (-52)) < 0.001, "\(quietRoom.calibrationFloor)")
check("calibration floor capped and off by default", SirenAnalyzer().calibrationFloor == -90 && SirenAnalyzer().effectiveFloor == SirenSensitivity.normal.levelFloor, "\(SirenAnalyzer().effectiveFloor)")
let uncalQuiet = SirenAnalyzer()
uncalQuiet.noiseFloorDb = -20
check("calibration floor cap at -38", abs(uncalQuiet.calibrationFloor - (-38)) < 0.001)

// MARK: - Result

print("")
print("Core tests: \(passed) passed, \(failed) failed")
if failed > 0 {
    exit(1)
}
