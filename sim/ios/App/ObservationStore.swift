import Foundation
import Combine
import SQLite3

// Local history database on the phone: one SQLite file in Application
// Support/SquachWatch/intelligence.sqlite. It stores typed observations
// (Bluetooth, Wi-Fi hosts, siren events) and the profiles built from them,
// and it imports older CSV detection and siren logs once on first launch.
//
// All SQLite work runs on one serial utility queue. The UI never blocks on
// it: writes are batched, reading methods call back on the main thread.
// CSV logs stay the source of truth for detections and scans and are never
// changed or deleted by this store.

private let sqwSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct StoreStats: Equatable {
    var observations = 0
    var profiles = 0
    var bleGroups = 0
    var matches = 0
    var wifiHosts = 0
    var sirenEvents = 0
    var testRows = 0
    var todayAdverts = 0
    var todayGroups = 0
    var todayMatches = 0
    var schemaVersion = 0
    var databaseBytes = 0
    var lastError = ""
}

// What the history knows about one app device address.
struct DeviceHistory: Equatable {
    var records = 0
    var sessions = 0
    var adverts = 0
    var firstSeen: Date?
    var lastSeen: Date?
    var bestRssi: Int?
    var otherAddresses = 0
}

// One row of the history explorer (v20).
struct StoredObservation: Identifiable, Equatable {
    let id: String
    let kind: ObservationKind
    let name: String
    let title: String
    let type: String
    let level: ConfidenceLevel
    let origin: ObservationOrigin
    let firstSeen: Date
    let lastSeen: Date
    let count: Int
    let bestRssi: Int?
    let lat: Double?
    let lon: Double?
    let note: String
    let deviceKey: String
    let category: String

    var typeLabel: String { type.isEmpty ? kind.label.uppercased() : type }
}

// One bar of the history day chart.
struct DayCount: Equatable {
    var day: String
    var date: Date
    var count: Int
}

final class ObservationStore: ObservableObject {
    @Published private(set) var stats = StoreStats()
    @Published private(set) var profiles: [ObservationProfile] = []
    @Published private(set) var ready = false
    @Published private(set) var lastUpdated: Date?

    private let queue = DispatchQueue(label: "com.squachwatch.obsdb", qos: .utility)
    private let lock = NSLock()
    private var db: OpaquePointer?
    private let path: String
    private let folder: URL
    private var pending: [String: ObservationRecord] = [:]
    private var timer: DispatchSourceTimer?
    private var started = false
    private var queueError = ""
    private var refreshTicks = 0
    private var needsRefresh = true
    // Profiles are derived from every observation. Rebuilding them is held
    // back while live capture keeps writing (see refreshOnQueue).
    private var profilesDirty = true
    private var lastProfileRebuild = Date.distantPast

    // Live capture state. Main thread only.
    private var liveSession = ""
    private var liveTotals: [String: Int] = [:]
    private var lastAdverts: [String: Int] = [:]
    private var lastFirstSeen: [String: Date] = [:]

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private static let schemaV1 = """
    BEGIN IMMEDIATE;
    CREATE TABLE IF NOT EXISTS observations(
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        source TEXT NOT NULL,
        origin TEXT NOT NULL DEFAULT 'production',
        first_ts REAL NOT NULL,
        last_ts REAL NOT NULL,
        count INTEGER NOT NULL DEFAULT 1,
        best_rssi INTEGER,
        last_rssi INTEGER,
        lat REAL, lon REAL, acc REAL,
        device_key TEXT NOT NULL DEFAULT '',
        session_key TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL DEFAULT '',
        category TEXT NOT NULL DEFAULT '',
        sig_type TEXT NOT NULL DEFAULT '',
        sig_title TEXT NOT NULL DEFAULT '',
        sig_vendor TEXT NOT NULL DEFAULT '',
        sig_grade TEXT NOT NULL DEFAULT '',
        conf_level TEXT NOT NULL DEFAULT '',
        match_score INTEGER NOT NULL DEFAULT 0,
        match_factors TEXT NOT NULL DEFAULT '',
        quality TEXT NOT NULL DEFAULT '',
        quality_notes TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'active',
        fingerprint TEXT NOT NULL DEFAULT '',
        raw_ref TEXT NOT NULL DEFAULT '',
        note TEXT NOT NULL DEFAULT '',
        metric REAL
    );
    CREATE INDEX IF NOT EXISTS idx_obs_last ON observations(last_ts);
    CREATE INDEX IF NOT EXISTS idx_obs_kind_last ON observations(kind, last_ts);
    CREATE INDEX IF NOT EXISTS idx_obs_device ON observations(device_key);
    CREATE INDEX IF NOT EXISTS idx_obs_fp ON observations(fingerprint);
    CREATE INDEX IF NOT EXISTS idx_obs_type ON observations(sig_type);
    CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS profiles(
        id TEXT PRIMARY KEY,
        profile_key TEXT NOT NULL,
        label TEXT NOT NULL DEFAULT '',
        sig_type TEXT NOT NULL DEFAULT '',
        first_ts REAL NOT NULL,
        last_ts REAL NOT NULL,
        observations INTEGER NOT NULL DEFAULT 0,
        adverts INTEGER NOT NULL DEFAULT 0,
        sessions INTEGER NOT NULL DEFAULT 0,
        best_rssi INTEGER,
        conf_level TEXT NOT NULL DEFAULT '',
        updated_ts REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_profiles_last ON profiles(last_ts);
    PRAGMA user_version = 1;
    COMMIT;
    """

    init() {
        let fm = FileManager.default
        let appSupport = (try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fm.temporaryDirectory
        folder = appSupport.appendingPathComponent("SquachWatch", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("intelligence.sqlite").path
    }

    deinit {
        timer?.cancel()
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        queue.async { [weak self] in
            guard let self = self else { return }
            self.openAndMigrate()
            self.backfillLegacyIfNeeded()
            self.flushOnQueue()
            self.refreshOnQueue(forceProfiles: true)
            DispatchQueue.main.async {
                self.ready = true
                self.lastUpdated = Date()
            }
        }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(400))
        source.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.flushOnQueue()
            // Statistics scan the table with indexed queries and run whenever a
            // batch changed data. The profile rebuild reads every observation
            // and rewrites the profiles table, so it is throttled inside
            // refreshOnQueue; a minute heartbeat also covers the day rollover
            // and the database size.
            self.refreshTicks += 1
            let heartbeat = self.refreshTicks >= 30
            if self.needsRefresh || heartbeat {
                self.refreshTicks = 0
                self.refreshOnQueue(forceProfiles: heartbeat)
            }
        }
        source.resume()
        timer = source
    }

    private func openAndMigrate() {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            if let h = handle { sqlite3_close(h) }
            setQueueError("Could not open the history database.")
            return
        }
        db = handle
        exec("PRAGMA journal_mode=WAL;")
        exec("PRAGMA synchronous=NORMAL;")
        exec("PRAGMA busy_timeout=2000;")
        let version = queryInt("PRAGMA user_version;")
        if version < 1 {
            if !exec(ObservationStore.schemaV1) {
                exec("ROLLBACK;")
            }
        }
        // Schema version 2 and later: add one migration block per version here
        // and raise AppInfo.dbSchema.
    }

    // Writes any batched records now (called when the app goes to the
    // background, so a restart loses nothing that was already captured).
    func flushNow() {
        guard started else { return }
        queue.async { [weak self] in
            self?.flushOnQueue()
        }
    }

    // MARK: - Capture (main thread)

    // Called every two seconds with the live device list. Counts are tracked
    // per session so each row holds the number of adverts that session heard.
    func captureBle(devices: [BleDevice], fix: (lat: Double, lon: Double, acc: Double)?, sessionKey: String) {
        guard started else { return }
        let key = sessionKey.isEmpty ? "live" : sessionKey
        if key != liveSession {
            liveSession = key
            // Per-session advert totals restart. The last advert count seen per
            // device is kept so a new session row counts only the adverts heard
            // after the scan restarted, not the device's earlier total.
            liveTotals = [:]
        }
        var batch: [ObservationRecord] = []
        for device in devices {
            // A device heard again after a 45 s gap comes back as a new
            // BleDevice whose advert count restarts from 1. A new first-seen
            // time marks that case, so all of its new adverts count again.
            let sameInstance = lastFirstSeen[device.id] == device.firstSeen
            let delta = AdvertCounter.delta(adverts: device.adverts, previousAdverts: lastAdverts[device.id], sameInstance: sameInstance)
            lastAdverts[device.id] = device.adverts
            lastFirstSeen[device.id] = device.firstSeen
            // Write only when new adverts arrived since the last tick. Without
            // this, a paused scan would rewrite the same row every 2 seconds.
            if delta <= 0 { continue }
            let total = (liveTotals[device.id] ?? 0) + delta
            liveTotals[device.id] = total
            let factors = ClassificationScorer.factors(
                mfgId: device.mfgId,
                mfgName: device.mfgName,
                services: device.servicesText,
                name: device.name,
                hint: device.hint
            )
            let classification = device.match.map { match in
                ClassificationScorer.make(
                    type: match.type,
                    title: match.title,
                    vendor: match.vendor,
                    grade: match.conf,
                    factors: factors
                )
            }
            let quality = QualityAssessor.assess(
                rssi: device.rssi,
                acc: fix?.acc,
                count: device.adverts,
                hasLocation: fix != nil
            )
            let type = device.match?.type ?? ""
            let fp = Fingerprint.ble(
                type: type,
                mfgId: device.mfgId,
                services: device.servicesText,
                name: device.name
            )
            batch.append(ObservationRecord(
                id: "ble:" + device.id + ":" + key,
                kind: .ble,
                source: .bluetooth,
                origin: .production,
                firstSeen: device.firstSeen,
                lastSeen: device.seen,
                count: total,
                bestRssi: device.bestRssi,
                lastRssi: device.rssi,
                lat: fix?.lat,
                lon: fix?.lon,
                acc: fix?.acc,
                deviceKey: device.id,
                sessionKey: key,
                name: device.name,
                category: device.category.rawValue,
                classification: classification,
                quality: quality,
                fingerprint: fp,
                rawRef: "session:" + key,
                note: device.hint
            ))
        }
        guard !batch.isEmpty else { return }
        lock.lock()
        for record in batch {
            if let old = pending[record.id] {
                pending[record.id] = ObservationStore.merge(old, record)
            } else {
                pending[record.id] = record
            }
        }
        lock.unlock()
    }

    // Called on the main thread when a joined-network sweep publishes its
    // host list. One row per host per day; fields update in place.
    func captureWifi(devices: [WifiLanDevice]) {
        guard started else { return }
        let now = Date()
        let day = ObservationStore.dayFormatter.string(from: now)
        var batch: [ObservationRecord] = []
        for device in devices {
            var factors: [String] = ["Wi-Fi host " + device.ip]
            if !device.services.isEmpty { factors.append("Services " + device.services) }
            if !device.reason.isEmpty { factors.append("Rule " + device.reason) }
            let classification = device.flagged
                ? ClassificationScorer.make(
                    type: device.type,
                    title: device.heading.isEmpty ? device.kind : device.heading,
                    vendor: device.vendor,
                    grade: device.conf,
                    factors: factors
                )
                : nil
            batch.append(ObservationRecord(
                id: "wifi:" + device.ip + ":" + day,
                kind: .wifiHost,
                source: .wifi,
                origin: .production,
                firstSeen: device.firstSeen,
                lastSeen: device.lastSeen,
                count: 1,
                deviceKey: device.ip,
                sessionKey: day,
                name: device.name.isEmpty ? device.ip : device.name,
                category: device.kind,
                classification: classification,
                quality: ObservationQuality(label: classification == nil ? "Good" : "Fair", notes: device.evidence.isEmpty ? [] : [device.evidence]),
                fingerprint: "",
                rawRef: "wifi:" + day,
                note: device.subtitle
            ))
        }
        guard !batch.isEmpty else { return }
        lock.lock()
        for record in batch {
            if let old = pending[record.id] {
                pending[record.id] = ObservationStore.merge(old, record)
            } else {
                pending[record.id] = record
            }
        }
        lock.unlock()
    }

    func recordSiren(_ event: SirenEvent) {
        guard started else { return }
        let hasFix = event.lat != nil && event.lon != nil
        let note = String(format: "%.1f s · peak %.1f dBFS", event.duration, event.peakDb)
        enqueue(ObservationRecord(
            id: "siren:" + event.id.uuidString,
            kind: .siren,
            source: .audio,
            origin: .production,
            firstSeen: event.start,
            lastSeen: event.end,
            count: 1,
            lat: event.lat,
            lon: event.lon,
            acc: event.acc,
            name: event.pattern,
            category: event.proximity,
            quality: QualityAssessor.assess(rssi: nil, acc: event.acc, count: 1, hasLocation: hasFix),
            fingerprint: "",
            rawRef: "siren",
            note: note,
            metric: event.duration
        ))
    }

    private func enqueue(_ record: ObservationRecord) {
        lock.lock()
        if let old = pending[record.id] {
            pending[record.id] = ObservationStore.merge(old, record)
        } else {
            pending[record.id] = record
        }
        lock.unlock()
    }

    private static func merge(_ old: ObservationRecord, _ new: ObservationRecord) -> ObservationRecord {
        var m = old
        m.firstSeen = min(old.firstSeen, new.firstSeen)
        m.lastSeen = max(old.lastSeen, new.lastSeen)
        m.count = max(old.count, new.count)
        if let best = new.bestRssi {
            m.bestRssi = min(old.bestRssi ?? best, best)
        }
        if let last = new.lastRssi { m.lastRssi = last }
        if let lat = new.lat, let lon = new.lon {
            m.lat = lat
            m.lon = lon
            m.acc = new.acc
        }
        if !new.name.isEmpty { m.name = new.name }
        if !new.category.isEmpty { m.category = new.category }
        if let cls = new.classification {
            if old.classification == nil || cls.score >= (old.classification?.score ?? 0) {
                m.classification = cls
            }
        }
        if !new.quality.notes.isEmpty || m.quality.notes.isEmpty {
            m.quality = new.quality
        }
        if !new.fingerprint.isEmpty { m.fingerprint = new.fingerprint }
        if !new.rawRef.isEmpty { m.rawRef = new.rawRef }
        if !new.note.isEmpty { m.note = new.note }
        if let metric = new.metric { m.metric = metric }
        return m
    }

    // MARK: - Queries

    func history(deviceKey: String, fingerprint: String, completion: @escaping (DeviceHistory) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion(DeviceHistory()) }
                return
            }
            var h = DeviceHistory()
            if let stmt = self.prepare("SELECT COUNT(*), COALESCE(SUM(count), 0), MIN(first_ts), MAX(last_ts), MIN(best_rssi), COUNT(DISTINCT CASE WHEN session_key <> '' THEN session_key END) FROM observations WHERE kind = 'ble' AND device_key = ? AND origin = 'production';") {
                defer { sqlite3_finalize(stmt) }
                self.bindText(stmt, 1, deviceKey)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    h.records = self.colInt(stmt, 0)
                    h.adverts = self.colInt(stmt, 1)
                    let first = self.colDouble(stmt, 2)
                    let last = self.colDouble(stmt, 3)
                    h.firstSeen = first > 0 ? Date(timeIntervalSince1970: first) : nil
                    h.lastSeen = last > 0 ? Date(timeIntervalSince1970: last) : nil
                    h.bestRssi = self.colOptInt(stmt, 4)
                    h.sessions = self.colInt(stmt, 5)
                }
            }
            if !fingerprint.isEmpty {
                if let stmt = self.prepare("SELECT COUNT(DISTINCT device_key) FROM observations WHERE kind = 'ble' AND fingerprint = ? AND device_key <> '' AND device_key <> ? AND origin = 'production';") {
                    defer { sqlite3_finalize(stmt) }
                    self.bindText(stmt, 1, fingerprint)
                    self.bindText(stmt, 2, deviceKey)
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        h.otherAddresses = self.colInt(stmt, 0)
                    }
                }
            }
            DispatchQueue.main.async { completion(h) }
        }
    }

    func summary(window: PeriodWindow, now: Date = Date(), completion: @escaping (AnalysisStats) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                let bounds = window.bounds(now: now)
                let empty = AnalysisStats(periodStart: bounds.start, periodEnd: bounds.end)
                DispatchQueue.main.async { completion(empty) }
                return
            }
            let stats = self.buildSummary(bounds: window.bounds(now: now))
            DispatchQueue.main.async { completion(stats) }
        }
    }

    // MARK: - Field Kit queries (v20)

    // Flushes the write-ahead log so a copied database file is complete.
    func checkpoint(completion: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion() }
                return
            }
            _ = self.exec("PRAGMA wal_checkpoint(TRUNCATE);")
            DispatchQueue.main.async { completion() }
        }
    }

    func allProfiles(limit: Int = 300, completion: @escaping ([ObservationProfile]) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let list = self.loadProfilesOnQueue(limit: limit)
            DispatchQueue.main.async { completion(list) }
        }
    }

    // Rows for the history explorer, newest first. `to` is exclusive.
    func fetchObservations(
        kind: ObservationKind?,
        from: Date?,
        to: Date?,
        search: String = "",
        limit: Int = 100,
        offset: Int = 0,
        productionOnly: Bool = true,
        completion: @escaping ([StoredObservation]) -> Void
    ) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            var parts: [String] = []
            if kind != nil { parts.append("kind = ?") }
            if productionOnly { parts.append("origin = 'production'") }
            if from != nil { parts.append("last_ts >= ?") }
            if to != nil { parts.append("last_ts < ?") }
            let q = search.trimmingCharacters(in: .whitespaces).lowercased()
            if !q.isEmpty {
                parts.append("(LOWER(name) LIKE ? OR LOWER(sig_type) LIKE ? OR LOWER(category) LIKE ? OR LOWER(note) LIKE ? OR LOWER(device_key) LIKE ?)")
            }
            let clause = parts.isEmpty ? "" : " WHERE " + parts.joined(separator: " AND ")
            let sql = "SELECT id, kind, name, sig_title, sig_type, conf_level, origin, first_ts, last_ts, count, best_rssi, lat, lon, note, device_key, category FROM observations" + clause + " ORDER BY last_ts DESC LIMIT ? OFFSET ?;"
            guard let stmt = self.prepare(sql) else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            defer { sqlite3_finalize(stmt) }
            var idx: Int32 = 1
            if let kind = kind {
                self.bindText(stmt, idx, kind.rawValue)
                idx += 1
            }
            if let from = from {
                sqlite3_bind_double(stmt, idx, from.timeIntervalSince1970)
                idx += 1
            }
            if let to = to {
                sqlite3_bind_double(stmt, idx, to.timeIntervalSince1970)
                idx += 1
            }
            if !q.isEmpty {
                let like = "%" + q + "%"
                for _ in 0..<5 {
                    self.bindText(stmt, idx, like)
                    idx += 1
                }
            }
            sqlite3_bind_int64(stmt, idx, Int64(max(1, limit)))
            sqlite3_bind_int64(stmt, idx + 1, Int64(max(0, offset)))
            var rows: [StoredObservation] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                rows.append(StoredObservation(
                    id: self.colText(stmt, 0),
                    kind: ObservationKind.from(self.colText(stmt, 1)),
                    name: self.colText(stmt, 2),
                    title: self.colText(stmt, 3),
                    type: self.colText(stmt, 4),
                    level: ConfidenceLevel.from(self.colText(stmt, 5)),
                    origin: ObservationOrigin.from(self.colText(stmt, 6)),
                    firstSeen: Date(timeIntervalSince1970: self.colDouble(stmt, 7)),
                    lastSeen: Date(timeIntervalSince1970: self.colDouble(stmt, 8)),
                    count: self.colInt(stmt, 9),
                    bestRssi: self.colOptInt(stmt, 10),
                    lat: self.colOptDouble(stmt, 11),
                    lon: self.colOptDouble(stmt, 12),
                    note: self.colText(stmt, 13),
                    deviceKey: self.colText(stmt, 14),
                    category: self.colText(stmt, 15)
                ))
            }
            DispatchQueue.main.async { completion(rows) }
        }
    }

    // Production rows per local day for the last `days` days, oldest first.
    func dayCounts(days: Int = 14, completion: @escaping ([DayCount]) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let cal = Calendar.current
            let count = max(1, days)
            let start = cal.startOfDay(for: Date()).addingTimeInterval(-Double(count - 1) * 86400)
            let sql = "SELECT strftime('%Y-%m-%d', last_ts, 'unixepoch', 'localtime') AS d, COUNT(*) FROM observations WHERE origin = 'production' AND last_ts >= ? GROUP BY d ORDER BY d;"
            guard let stmt = self.prepare(sql) else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
            var map: [String: Int] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                map[self.colText(stmt, 0)] = self.colInt(stmt, 1)
            }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            var out: [DayCount] = []
            for i in 0..<count {
                let day = cal.date(byAdding: .day, value: i, to: start) ?? start
                let key = f.string(from: day)
                out.append(DayCount(day: key, date: day, count: map[key] ?? 0))
            }
            DispatchQueue.main.async { completion(out) }
        }
    }

    // Deletes stored history rows in a range (optionally one kind). CSV logs
    // and the area list are not touched. Returns how many rows were removed.
    func deleteObservations(from: Date, to: Date, kind: ObservationKind?, completion: @escaping (Int) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion(0) }
                return
            }
            let kindClause = kind.map { " AND kind = '\($0.rawValue)'" } ?? ""
            let range = "last_ts >= \(from.timeIntervalSince1970) AND last_ts < \(to.timeIntervalSince1970)" + kindClause
            let before = self.queryInt("SELECT COUNT(*) FROM observations WHERE \(range);")
            if before > 0 {
                self.exec("DELETE FROM observations WHERE \(range);")
            }
            self.needsRefresh = true
            self.profilesDirty = true
            self.lastProfileRebuild = Date.distantPast
            self.refreshOnQueue(forceProfiles: true)
            DispatchQueue.main.async { completion(before) }
        }
    }

    // Writes the rows of a range to a CSV file in SquachWatch-Logs/Reports.
    func exportObservationsCSV(from: Date, to: Date, kind: ObservationKind?, completion: @escaping (URL?) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let kindClause = kind.map { " AND kind = '\($0.rawValue)'" } ?? ""
            let sql = "SELECT id, kind, origin, first_ts, last_ts, count, best_rssi, lat, lon, device_key, name, category, sig_type, conf_level, match_score, note FROM observations WHERE last_ts >= \(from.timeIntervalSince1970) AND last_ts < \(to.timeIntervalSince1970)" + kindClause + " ORDER BY last_ts;"
            guard let stmt = self.prepare(sql) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            defer { sqlite3_finalize(stmt) }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            func esc(_ value: String) -> String {
                if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
                    return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                return value
            }
            var out = "id,kind,origin,first_utc,last_utc,count,best_rssi,lat,lon,device_key,name,category,sig_type,conf_level,match_score,note\n"
            while sqlite3_step(stmt) == SQLITE_ROW {
                let first = Date(timeIntervalSince1970: self.colDouble(stmt, 3))
                let last = Date(timeIntervalSince1970: self.colDouble(stmt, 4))
                let lat = self.colOptDouble(stmt, 8).map { String(format: "%.6f", $0) } ?? ""
                let lon = self.colOptDouble(stmt, 9).map { String(format: "%.6f", $0) } ?? ""
                let fields: [String] = [
                    self.colText(stmt, 0),
                    self.colText(stmt, 1),
                    self.colText(stmt, 2),
                    iso.string(from: first),
                    iso.string(from: last),
                    String(self.colInt(stmt, 5)),
                    self.colOptInt(stmt, 6).map { String($0) } ?? "",
                    lat,
                    lon,
                    self.colText(stmt, 10),
                    self.colText(stmt, 11),
                    self.colText(stmt, 12),
                    self.colText(stmt, 13),
                    self.colText(stmt, 14),
                    String(self.colInt(stmt, 15)),
                    self.colText(stmt, 16),
                ]
                out += fields.map(esc).joined(separator: ",") + "\n"
            }
            let folder = DriveReport.logsFolder().appendingPathComponent("Reports", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd-HHmmss"
            let url = folder.appendingPathComponent("history-\(f.string(from: Date())).csv")
            var ok = false
            do {
                try Data(out.utf8).write(to: url, options: .atomic)
                ok = true
            } catch {
                ok = false
            }
            DispatchQueue.main.async { completion(ok ? url : nil) }
        }
    }

    // Joined-network hosts stored on an earlier day: the baseline for the
    // "new here" tag on the current sweep.
    func wifiHostsSeenBefore(_ date: Date, completion: @escaping (Set<String>) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            var out: Set<String> = []
            if let stmt = self.prepare("SELECT DISTINCT device_key FROM observations WHERE kind = 'wifi_host' AND origin = 'production' AND device_key <> '' AND first_ts < ?;") {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    out.insert(self.colText(stmt, 0))
                }
            }
            DispatchQueue.main.async { completion(out) }
        }
    }

    // Stored Bluetooth rows with an advert shape and a position, for the
    // follow-me check.
    func fetchBleSightings(days: Int = 30, limit: Int = 4000, completion: @escaping ([FollowMeSighting]) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let cutoff = Date().addingTimeInterval(-Double(max(1, days)) * 86400).timeIntervalSince1970
            let sql = "SELECT fingerprint, device_key, name, sig_type, lat, lon, first_ts, last_ts FROM observations WHERE kind = 'ble' AND origin = 'production' AND fingerprint <> '' AND last_ts >= \(cutoff) ORDER BY last_ts DESC LIMIT \(max(1, limit));"
            guard let stmt = self.prepare(sql) else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            defer { sqlite3_finalize(stmt) }
            var out: [FollowMeSighting] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(FollowMeSighting(
                    fingerprint: self.colText(stmt, 0),
                    deviceKey: self.colText(stmt, 1),
                    name: self.colText(stmt, 2),
                    type: self.colText(stmt, 3),
                    lat: self.colOptDouble(stmt, 4),
                    lon: self.colOptDouble(stmt, 5),
                    firstSeen: Date(timeIntervalSince1970: self.colDouble(stmt, 6)),
                    lastSeen: Date(timeIntervalSince1970: self.colDouble(stmt, 7))
                ))
            }
            DispatchQueue.main.async { completion(out) }
        }
    }

    // Time-ordered lines for the Route report: matched Bluetooth rows, siren
    // events and flagged joined-network hosts of one period.
    func timelineLines(from: Date, to: Date, limit: Int = 400, completion: @escaping ([String]) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let sql = "SELECT kind, last_ts, name, sig_type, lat, lon FROM observations WHERE origin = 'production' AND last_ts >= \(from.timeIntervalSince1970) AND last_ts <= \(to.timeIntervalSince1970) AND ((kind = 'ble' AND sig_type <> '' AND conf_level NOT IN ('', 'unknown')) OR kind = 'siren' OR (kind = 'wifi_host' AND sig_type <> '')) ORDER BY last_ts ASC LIMIT \(max(1, limit));"
            guard let stmt = self.prepare(sql) else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            defer { sqlite3_finalize(stmt) }
            let clock = DateFormatter()
            clock.locale = Locale(identifier: "en_US_POSIX")
            clock.dateStyle = .none
            clock.timeStyle = .medium
            var lines: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let kind = self.colText(stmt, 0)
                let when = Date(timeIntervalSince1970: self.colDouble(stmt, 1))
                let name = self.colText(stmt, 2)
                let type = self.colText(stmt, 3)
                let lat = self.colOptDouble(stmt, 4)
                let lon = self.colOptDouble(stmt, 5)
                let tag: String
                if kind == "siren" {
                    tag = "SIREN"
                } else if kind == "wifi_host" {
                    tag = "WIFI " + type
                } else {
                    tag = type
                }
                var line = "\(clock.string(from: when))  \(tag)  \(name.isEmpty ? "(unnamed)" : name)"
                if let la = lat, let lo = lon {
                    line += String(format: "  at %.5f, %.5f", la, lo)
                }
                lines.append(line)
            }
            DispatchQueue.main.async { completion(lines) }
        }
    }

    func deleteTestRows(completion: @escaping (Int) -> Void) {
        queue.async { [weak self] in
            guard let self = self, self.db != nil else {
                DispatchQueue.main.async { completion(0) }
                return
            }
            let before = self.queryInt("SELECT COUNT(*) FROM observations WHERE origin = 'test';")
            if before > 0 {
                self.exec("DELETE FROM observations WHERE origin = 'test';")
                AuditLog.write("Test rows removed from history: \(before)")
            }
            self.needsRefresh = true
            self.profilesDirty = true
            self.lastProfileRebuild = Date.distantPast
            self.refreshOnQueue(forceProfiles: true)
            DispatchQueue.main.async { completion(before) }
        }
    }

    // Writes one explicit test row for a Diagnostics demo trigger. Real field
    // observations are never marked as test.
    func recordTestRow(name: String, note: String) {
        let now = Date()
        let record = ObservationRecord(
            id: "test:" + UUID().uuidString,
            kind: .ble,
            source: .bluetooth,
            origin: .test,
            firstSeen: now,
            lastSeen: now,
            deviceKey: "tester:demo",
            sessionKey: "tester",
            name: name,
            category: "tester",
            fingerprint: Fingerprint.ble(type: "DEMO", mfgId: "", services: "", name: name),
            rawRef: "tester",
            note: note
        )
        queue.async { [weak self] in
            guard let self = self, self.db != nil else { return }
            guard self.exec("BEGIN IMMEDIATE;") else { return }
            if self.upsert(record), self.exec("COMMIT;") {
                self.queueError = ""
            } else {
                self.exec("ROLLBACK;")
            }
            self.refreshOnQueue()
        }
    }

    // MARK: - Queue internals

    private func setQueueError(_ message: String) {
        queueError = message
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        guard let db = db else { return false }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "sqlite error"
            sqlite3_free(err)
            queueError = msg
            return false
        }
        return true
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        guard let db = db else { return nil }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            queueError = String(cString: sqlite3_errmsg(db))
            if let stmt = stmt { sqlite3_finalize(stmt) }
            return nil
        }
        return stmt
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqwSQLiteTransient)
    }

    private func bindOptInt(_ stmt: OpaquePointer?, _ index: Int32, _ value: Int?) {
        if let value = value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptDouble(_ stmt: OpaquePointer?, _ index: Int32, _ value: Double?) {
        if let value = value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func colText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let raw = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: UnsafeRawPointer(raw).assumingMemoryBound(to: CChar.self))
    }

    private func colDouble(_ stmt: OpaquePointer?, _ index: Int32) -> Double {
        sqlite3_column_double(stmt, index)
    }

    private func colInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }

    private func colOptInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, index))
    }

    private func colOptDouble(_ stmt: OpaquePointer?, _ index: Int32) -> Double? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, index)
    }

    private func queryInt(_ sql: String) -> Int {
        guard let stmt = prepare(sql) else { return 0 }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return colInt(stmt, 0)
        }
        return 0
    }

    private func queryDouble(_ sql: String) -> Double {
        guard let stmt = prepare(sql) else { return 0 }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return colDouble(stmt, 0)
        }
        return 0
    }

    private func metaValue(_ key: String) -> String {
        guard let stmt = prepare("SELECT v FROM meta WHERE k = ?;") else { return "" }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return colText(stmt, 0)
        }
        return ""
    }

    private func setMeta(_ key: String, _ value: String) {
        guard let stmt = prepare("INSERT INTO meta(k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v;") else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        bindText(stmt, 2, value)
        _ = sqlite3_step(stmt)
    }

    private func flushOnQueue() {
        guard db != nil else { return }
        lock.lock()
        let batch = pending
        pending.removeAll()
        lock.unlock()
        guard !batch.isEmpty else { return }
        if !exec("BEGIN IMMEDIATE;") {
            requeue(batch)
            return
        }
        var ok = true
        for record in batch.values {
            if !upsert(record) {
                ok = false
                break
            }
        }
        guard ok, exec("COMMIT;") else {
            exec("ROLLBACK;")
            requeue(batch)
            return
        }
        queueError = ""
        needsRefresh = true
        profilesDirty = true
    }

    private func requeue(_ batch: [String: ObservationRecord]) {
        lock.lock()
        for (key, value) in batch where pending[key] == nil {
            pending[key] = value
        }
        lock.unlock()
    }

    private func upsert(_ r: ObservationRecord) -> Bool {
        let columns = [
            "id", "kind", "source", "origin", "first_ts", "last_ts", "count",
            "best_rssi", "last_rssi", "lat", "lon", "acc", "device_key", "session_key",
            "name", "category", "sig_type", "sig_title", "sig_vendor", "sig_grade",
            "conf_level", "match_score", "match_factors", "quality", "quality_notes",
            "status", "fingerprint", "raw_ref", "note", "metric",
        ]
        let marks = Array(repeating: "?", count: columns.count).joined(separator: ",")
        let sql = """
        INSERT INTO observations (\(columns.joined(separator: ","))) VALUES (\(marks))
        ON CONFLICT(id) DO UPDATE SET
          first_ts = MIN(observations.first_ts, excluded.first_ts),
          last_ts = MAX(observations.last_ts, excluded.last_ts),
          count = MAX(observations.count, excluded.count),
          best_rssi = CASE WHEN observations.best_rssi IS NULL THEN excluded.best_rssi WHEN excluded.best_rssi IS NULL THEN observations.best_rssi ELSE MIN(observations.best_rssi, excluded.best_rssi) END,
          last_rssi = COALESCE(excluded.last_rssi, observations.last_rssi),
          lat = COALESCE(excluded.lat, observations.lat),
          lon = COALESCE(excluded.lon, observations.lon),
          acc = COALESCE(excluded.acc, observations.acc),
          name = CASE WHEN excluded.name <> '' THEN excluded.name ELSE observations.name END,
          category = CASE WHEN excluded.category <> '' THEN excluded.category ELSE observations.category END,
          sig_type = CASE WHEN excluded.sig_type <> '' THEN excluded.sig_type ELSE observations.sig_type END,
          sig_title = CASE WHEN excluded.sig_title <> '' THEN excluded.sig_title ELSE observations.sig_title END,
          sig_vendor = CASE WHEN excluded.sig_vendor <> '' THEN excluded.sig_vendor ELSE observations.sig_vendor END,
          sig_grade = CASE WHEN excluded.sig_grade <> '' THEN excluded.sig_grade ELSE observations.sig_grade END,
          conf_level = CASE WHEN excluded.conf_level <> '' AND excluded.conf_level <> 'unknown' THEN excluded.conf_level ELSE observations.conf_level END,
          match_score = MAX(observations.match_score, excluded.match_score),
          match_factors = CASE WHEN excluded.match_factors <> '' THEN excluded.match_factors ELSE observations.match_factors END,
          quality = CASE WHEN excluded.quality <> '' THEN excluded.quality ELSE observations.quality END,
          quality_notes = CASE WHEN excluded.quality_notes <> '' THEN excluded.quality_notes ELSE observations.quality_notes END,
          fingerprint = CASE WHEN excluded.fingerprint <> '' THEN excluded.fingerprint ELSE observations.fingerprint END,
          raw_ref = CASE WHEN excluded.raw_ref <> '' THEN excluded.raw_ref ELSE observations.raw_ref END,
          note = CASE WHEN excluded.note <> '' THEN excluded.note ELSE observations.note END,
          metric = COALESCE(excluded.metric, observations.metric)
        """
        guard let stmt = prepare(sql) else { return false }
        defer { sqlite3_finalize(stmt) }
        var idx: Int32 = 1
        func slot() -> Int32 {
            defer { idx += 1 }
            return idx
        }
        let cls = r.classification
        bindText(stmt, slot(), r.id)
        bindText(stmt, slot(), r.kind.rawValue)
        bindText(stmt, slot(), r.source.rawValue)
        bindText(stmt, slot(), r.origin.rawValue)
        sqlite3_bind_double(stmt, slot(), r.firstSeen.timeIntervalSince1970)
        sqlite3_bind_double(stmt, slot(), r.lastSeen.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, slot(), Int64(r.count))
        bindOptInt(stmt, slot(), r.bestRssi)
        bindOptInt(stmt, slot(), r.lastRssi)
        bindOptDouble(stmt, slot(), r.lat)
        bindOptDouble(stmt, slot(), r.lon)
        bindOptDouble(stmt, slot(), r.acc)
        bindText(stmt, slot(), r.deviceKey)
        bindText(stmt, slot(), r.sessionKey)
        bindText(stmt, slot(), r.name)
        bindText(stmt, slot(), r.category)
        bindText(stmt, slot(), cls?.type ?? "")
        bindText(stmt, slot(), cls?.title ?? "")
        bindText(stmt, slot(), cls?.vendor ?? "")
        bindText(stmt, slot(), cls?.grade ?? "")
        bindText(stmt, slot(), cls?.level.rawValue ?? "")
        sqlite3_bind_int64(stmt, slot(), Int64(cls?.score ?? 0))
        bindText(stmt, slot(), (cls?.factors ?? []).joined(separator: "\n"))
        bindText(stmt, slot(), r.quality.label)
        bindText(stmt, slot(), r.quality.notes.joined(separator: "\n"))
        bindText(stmt, slot(), r.status)
        bindText(stmt, slot(), r.fingerprint)
        bindText(stmt, slot(), r.rawRef)
        bindText(stmt, slot(), r.note)
        bindOptDouble(stmt, slot(), r.metric)
        if sqlite3_step(stmt) != SQLITE_DONE {
            if let db = db {
                queueError = String(cString: sqlite3_errmsg(db))
            }
            return false
        }
        return true
    }

    // Rebuilds the profiles table with ProfileBuilder, the same code the Core
    // tests cover. Only the columns the builder needs are read. The table is
    // derived data: it is cleared and rewritten inside one transaction.
    private func rebuildProfilesOnQueue() {
        guard db != nil else { return }
        let sql = "SELECT kind, device_key, name, category, sig_type, sig_title, first_ts, last_ts, count, session_key, best_rssi, conf_level FROM observations WHERE origin = 'production' AND device_key <> '' AND kind IN ('ble', 'wifi_host');"
        guard let stmt = prepare(sql) else { return }
        defer { sqlite3_finalize(stmt) }
        var rows: [ObservationRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let kind = ObservationKind.from(colText(stmt, 0))
            let type = colText(stmt, 4)
            let level = ConfidenceLevel.from(colText(stmt, 11))
            let cls: Classification? = (type.isEmpty || level == .unknown) ? nil : Classification(
                type: type,
                title: colText(stmt, 5),
                vendor: "",
                grade: "",
                level: level,
                score: 0,
                factors: [],
                signatureVersion: AppInfo.signatureVersion
            )
            rows.append(ObservationRecord(
                id: "row:\(rows.count)",
                kind: kind,
                source: kind == .wifiHost ? .wifi : .bluetooth,
                firstSeen: Date(timeIntervalSince1970: colDouble(stmt, 6)),
                lastSeen: Date(timeIntervalSince1970: colDouble(stmt, 7)),
                count: colInt(stmt, 8),
                bestRssi: colOptInt(stmt, 10),
                deviceKey: colText(stmt, 1),
                sessionKey: colText(stmt, 9),
                name: colText(stmt, 2),
                category: colText(stmt, 3),
                classification: cls
            ))
        }
        let built = ProfileBuilder.build(from: rows)
        guard exec("BEGIN IMMEDIATE;") else { return }
        var ok = exec("DELETE FROM profiles;")
        let insert = "INSERT INTO profiles(id, profile_key, label, sig_type, first_ts, last_ts, observations, adverts, sessions, best_rssi, conf_level, updated_ts) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
        let now = Date().timeIntervalSince1970
        if ok {
            for p in built {
                guard let ins = prepare(insert) else { ok = false; break }
                bindText(ins, 1, p.id)
                bindText(ins, 2, p.key)
                bindText(ins, 3, p.label)
                bindText(ins, 4, p.type)
                sqlite3_bind_double(ins, 5, p.firstSeen.timeIntervalSince1970)
                sqlite3_bind_double(ins, 6, p.lastSeen.timeIntervalSince1970)
                sqlite3_bind_int64(ins, 7, Int64(p.observationCount))
                sqlite3_bind_int64(ins, 8, Int64(p.advertCount))
                sqlite3_bind_int64(ins, 9, Int64(p.sessionCount))
                bindOptInt(ins, 10, p.bestRssi)
                bindText(ins, 11, p.bestLevel.rawValue)
                sqlite3_bind_double(ins, 12, now)
                if sqlite3_step(ins) != SQLITE_DONE { ok = false }
                sqlite3_finalize(ins)
                if !ok { break }
            }
        }
        if ok {
            if !exec("COMMIT;") { exec("ROLLBACK;") }
        } else {
            exec("ROLLBACK;")
        }
    }

    private func refreshOnQueue(forceProfiles: Bool = false) {
        guard db != nil else { return }
        needsRefresh = false
        // Profiles are rebuilt after the import, when test rows are removed,
        // on the heartbeat, and otherwise at most every 20 s. Live capture
        // writes a batch every 2 s; rebuilding on every batch would get slow
        // as the history grows.
        let nowDate = Date()
        if profilesDirty && (forceProfiles || nowDate.timeIntervalSince(lastProfileRebuild) >= 20) {
            rebuildProfilesOnQueue()
            lastProfileRebuild = nowDate
            profilesDirty = false
        }
        var s = StoreStats()
        s.schemaVersion = queryInt("PRAGMA user_version;")
        // Field observations only; test rows are counted in testRows.
        s.observations = queryInt("SELECT COUNT(*) FROM observations WHERE origin = 'production';")
        s.profiles = queryInt("SELECT COUNT(*) FROM profiles;")
        let keyExpr = "CASE WHEN device_key <> '' THEN 'd' || device_key WHEN fingerprint <> '' THEN 'f' || fingerprint ELSE NULL END"
        s.bleGroups = queryInt("SELECT COUNT(DISTINCT \(keyExpr)) FROM observations WHERE kind = 'ble' AND origin = 'production';")
        s.matches = queryInt("SELECT COUNT(DISTINCT \(keyExpr)) FROM observations WHERE kind = 'ble' AND origin = 'production' AND sig_type <> '' AND conf_level NOT IN ('', 'unknown');")
        s.wifiHosts = queryInt("SELECT COUNT(DISTINCT device_key) FROM observations WHERE kind = 'wifi_host';")
        s.sirenEvents = queryInt("SELECT COUNT(*) FROM observations WHERE kind = 'siren';")
        s.testRows = queryInt("SELECT COUNT(*) FROM observations WHERE origin = 'test';")
        let dayStart = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        s.todayAdverts = queryInt("SELECT COALESCE(SUM(count), 0) FROM observations WHERE kind = 'ble' AND origin = 'production' AND last_ts >= \(dayStart);")
        s.todayGroups = queryInt("SELECT COUNT(DISTINCT \(keyExpr)) FROM observations WHERE kind = 'ble' AND origin = 'production' AND last_ts >= \(dayStart);")
        s.todayMatches = queryInt("SELECT COUNT(DISTINCT \(keyExpr)) FROM observations WHERE kind = 'ble' AND origin = 'production' AND last_ts >= \(dayStart) AND sig_type <> '' AND conf_level NOT IN ('', 'unknown');")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = (attrs[.size] as? NSNumber)?.intValue {
            s.databaseBytes = size
        }
        s.lastError = queueError
        let list = loadProfilesOnQueue(limit: 50)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.stats != s { self.stats = s }
            if self.profiles != list { self.profiles = list }
        }
    }

    private func loadProfilesOnQueue(limit: Int) -> [ObservationProfile] {
        let sql = "SELECT id, profile_key, label, sig_type, first_ts, last_ts, observations, adverts, sessions, best_rssi, conf_level FROM profiles ORDER BY last_ts DESC LIMIT ?;"
        guard let stmt = prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))
        var out: [ObservationProfile] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let key = colText(stmt, 1)
            out.append(ObservationProfile(
                id: colText(stmt, 0),
                key: key,
                label: colText(stmt, 2),
                type: colText(stmt, 3),
                kind: key.hasPrefix("wifi_host:") ? .wifiHost : .ble,
                firstSeen: Date(timeIntervalSince1970: colDouble(stmt, 4)),
                lastSeen: Date(timeIntervalSince1970: colDouble(stmt, 5)),
                observationCount: colInt(stmt, 6),
                advertCount: colInt(stmt, 7),
                sessionCount: colInt(stmt, 8),
                bestRssi: colOptInt(stmt, 9),
                bestLevel: ConfidenceLevel.from(colText(stmt, 10))
            ))
        }
        return out
    }

    private func splitLines(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    private func buildSummary(bounds: PeriodBounds) -> AnalysisStats {
        var s = AnalysisStats(periodStart: bounds.start, periodEnd: bounds.end)
        let a = bounds.start.timeIntervalSince1970
        let b = bounds.end.timeIntervalSince1970
        let keyExpr = "CASE WHEN device_key <> '' THEN 'd' || device_key WHEN fingerprint <> '' THEN 'f' || fingerprint ELSE id END"
        let range = "origin = 'production' AND last_ts >= \(a) AND last_ts <= \(b)"
        s.adverts = queryInt("SELECT COALESCE(SUM(count), 0) FROM observations WHERE kind = 'ble' AND \(range);")
        if let stmt = prepare("SELECT \(keyExpr), MAX(CASE WHEN sig_type <> '' AND conf_level NOT IN ('', 'unknown') THEN sig_type END) FROM observations WHERE kind = 'ble' AND \(range) GROUP BY 1;") {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                s.groupKeys.append(colText(stmt, 0))
                s.groups += 1
                let type = colText(stmt, 1)
                if !type.isEmpty {
                    s.matchedGroups += 1
                    s.matchCountsByType[type, default: 0] += 1
                }
            }
        }
        if let stmt = prepare("SELECT DISTINCT \(keyExpr) FROM observations WHERE kind = 'ble' AND origin = 'production' AND first_ts < \(a);") {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                s.previousKeys.append(colText(stmt, 0))
            }
        }
        s.wifiHosts = queryInt("SELECT COUNT(DISTINCT device_key) FROM observations WHERE kind = 'wifi_host' AND \(range);")
        s.flaggedHosts = queryInt("SELECT COUNT(DISTINCT device_key) FROM observations WHERE kind = 'wifi_host' AND \(range) AND sig_type <> '' AND conf_level NOT IN ('', 'unknown');")
        s.sirenEvents = queryInt("SELECT COUNT(*) FROM observations WHERE kind = 'siren' AND \(range);")
        s.sirenSeconds = queryDouble("SELECT COALESCE(SUM(metric), 0) FROM observations WHERE kind = 'siren' AND \(range);")
        if let stmt = prepare("SELECT name, COUNT(*) FROM observations WHERE kind = 'siren' AND \(range) AND name <> '' GROUP BY name;") {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                s.sirenPatterns[colText(stmt, 0)] = colInt(stmt, 1)
            }
        }
        s.sessions = queryInt("SELECT COUNT(DISTINCT session_key) FROM observations WHERE kind = 'ble' AND \(range) AND session_key <> '' AND session_key NOT LIKE 'legacy:%';")
        let last = queryDouble("SELECT COALESCE(MAX(last_ts), 0) FROM observations WHERE \(range);")
        s.lastSeen = last > 0 ? Date(timeIntervalSince1970: last) : nil
        return s
    }

    // MARK: - Legacy CSV backfill (runs once)

    private func backfillLegacyIfNeeded() {
        guard db != nil else { return }
        if metaValue("backfill_v1") == "done" { return }
        let fm = FileManager.default
        let docs = (try? fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)) ?? fm.temporaryDirectory
        let logs = docs.appendingPathComponent("SquachWatch-Logs", isDirectory: true)
        let names = ((try? fm.contentsOfDirectory(atPath: logs.path)) ?? []).sorted()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        guard exec("BEGIN IMMEDIATE;") else { return }
        var ok = true
        var imported = 0
        for name in names {
            if ok && name.hasPrefix("squachwatch-") && name.hasSuffix(".log") {
                let url = logs.appendingPathComponent(name)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
                for (offset, rawLine) in lines.enumerated() {
                    let line = String(rawLine)
                    if line.isEmpty || line.hasPrefix("#") { continue }
                    let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                    if fields.count < 7 || fields[0].lowercased() == "when" { continue }
                    // Rows carry an ISO UTC time when the clock was set, or a
                    // millisecond counter when it was not. Skip rows whose
                    // time cannot be read instead of storing them at 1970.
                    let when: Date
                    if let parsed = iso.date(from: fields[0]) {
                        when = parsed
                    } else if let ms = Double(fields[0]), ms > 1_000_000_000_000 {
                        when = Date(timeIntervalSince1970: ms / 1000)
                    } else if let seconds = Double(fields[0]), seconds > 1_000_000_000 {
                        when = Date(timeIntervalSince1970: seconds)
                    } else {
                        continue
                    }
                    let type = fields[1].trimmingCharacters(in: .whitespaces)
                    let rssi = Int(fields[2]) ?? 0
                    let vendor = fields[5]
                    let devName = fields[6]
                    let lat = fields.count > 7 ? Double(fields[7]) : nil
                    let lon = fields.count > 8 ? Double(fields[8]) : nil
                    let accRaw = fields.count > 9 ? fields[9] : ""
                    let acc: Double? = (accRaw.isEmpty || accRaw == "FAKE") ? nil : Double(accRaw)
                    var factors: [String] = []
                    if !vendor.isEmpty { factors.append("Vendor label \(vendor)") }
                    if !devName.isEmpty { factors.append("Local name \"\(devName)\"") }
                    factors.append("Row \(offset + 1) of \(name)")
                    let cls = type.isEmpty ? nil : ClassificationScorer.legacy(type: type, vendor: vendor, factors: factors)
                    let hasFix = lat != nil && lon != nil && !(lat == 0 && lon == 0)
                    // Demo rows written by the Diagnostics trigger carry the
                    // reserved test address: they are imported as test data,
                    // never as field records.
                    let isTest = TestMarker.isTestRow(mac: fields[3])
                    let rec = ObservationRecord(
                        id: "legacy:ble:\(name):\(offset + 1)",
                        kind: .ble,
                        source: .bluetooth,
                        origin: isTest ? .test : .production,
                        firstSeen: when,
                        lastSeen: when,
                        count: 1,
                        bestRssi: rssi,
                        lastRssi: rssi,
                        lat: lat,
                        lon: lon,
                        acc: acc,
                        deviceKey: "",
                        sessionKey: "legacy:" + name,
                        name: devName,
                        category: type,
                        classification: cls,
                        quality: QualityAssessor.assess(rssi: rssi, acc: acc, count: 1, hasLocation: hasFix),
                        fingerprint: Fingerprint.ble(type: type, mfgId: "", services: "", name: devName),
                        rawRef: "\(name):\(offset + 1)",
                        note: "Imported from a firmware detection log"
                    )
                    if upsert(rec) { imported += 1 } else { ok = false; break }
                }
            } else if ok && name.hasPrefix("siren-") && name.hasSuffix(".log") {
                let url = logs.appendingPathComponent(name)
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
                for (offset, rawLine) in lines.enumerated() {
                    let line = String(rawLine)
                    if line.isEmpty || line.hasPrefix("start_utc") { continue }
                    let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                    if fields.count < 6 { continue }
                    guard let start = iso.date(from: fields[0]) else { continue }
                    let end = iso.date(from: fields[1]) ?? start
                    let duration = Double(fields[2]) ?? 0
                    let pattern = fields[3]
                    let peak = fields[4]
                    let proximity = fields[5]
                    let lat = fields.count > 6 ? Double(fields[6]) : nil
                    let lon = fields.count > 7 ? Double(fields[7]) : nil
                    let acc = fields.count > 8 ? Double(fields[8]) : nil
                    let hasFix = lat != nil && lon != nil
                    let rec = ObservationRecord(
                        id: "legacy:siren:\(name):\(offset + 1)",
                        kind: .siren,
                        source: .audio,
                        origin: .production,
                        firstSeen: start,
                        lastSeen: end,
                        count: 1,
                        lat: lat,
                        lon: lon,
                        acc: acc,
                        name: pattern,
                        category: proximity,
                        quality: QualityAssessor.assess(rssi: nil, acc: acc, count: 1, hasLocation: hasFix),
                        fingerprint: "",
                        rawRef: "\(name):\(offset + 1)",
                        note: "\(String(format: "%.1f", duration)) s · peak \(peak) dBFS",
                        metric: duration
                    )
                    if upsert(rec) { imported += 1 } else { ok = false; break }
                }
            }
        }
        if ok, exec("COMMIT;") {
            setMeta("backfill_v1", "done")
            setMeta("backfill_rows", "\(imported)")
            rebuildProfilesOnQueue()
            lastProfileRebuild = Date()
            profilesDirty = false
        } else {
            exec("ROLLBACK;")
        }
    }
}
