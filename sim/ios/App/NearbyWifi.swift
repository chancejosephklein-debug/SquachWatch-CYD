import Foundation
import Combine
import SwiftUI

// v20 Wi-Fi workaround. iPhone gives apps no way to list nearby Wi-Fi
// networks (Apple TN3111). The honest way around it is a second radio: a
// laptop on the same Wi-Fi runs sim/ios/tools/wifi_sensor.py, scans with its
// own adapter and answers GET /networks with JSON. This phone app polls that
// URL while it is in the front and shows the networks, flagged with the same
// firmware Wi-Fi rules the joined-network scan uses. The iPhone itself still
// does not scan Wi-Fi; the laptop does.

struct NearbyAP: Equatable, Decodable {
    let ssid: String
    let bssid: String
    let rssi: Int
    let channel: Int
    let band: String
    let security: String
    let vendor: String

    private enum CodingKeys: String, CodingKey {
        case ssid, bssid, rssi, channel, band, security, vendor
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ssid = try c.decodeIfPresent(String.self, forKey: .ssid) ?? ""
        bssid = try c.decodeIfPresent(String.self, forKey: .bssid) ?? ""
        rssi = try c.decodeIfPresent(Int.self, forKey: .rssi) ?? -100
        channel = try c.decodeIfPresent(Int.self, forKey: .channel) ?? 0
        band = try c.decodeIfPresent(String.self, forKey: .band) ?? ""
        security = try c.decodeIfPresent(String.self, forKey: .security) ?? ""
        vendor = try c.decodeIfPresent(String.self, forKey: .vendor) ?? ""
    }

    var id: String { bssid.isEmpty ? ssid : bssid }
    var displayName: String { ssid.isEmpty ? "(hidden network)" : ssid }
}

struct NearbyWifiPayload: Decodable {
    let sensor: String?
    let interface: String?
    let scanned_at: String?
    let networks: [NearbyAP]
}

// One network with the firmware Wi-Fi rule result attached.
struct NearbyWifiRow: Identifiable, Equatable {
    let ap: NearbyAP
    let type: String
    let vendor: String
    let conf: String

    var id: String { ap.id }
    var flagged: Bool { !type.isEmpty }
}

struct NearbyWifiError: Error {
    let message: String
}

final class NearbyWifiSensor: ObservableObject {
    @Published private(set) var rows: [NearbyWifiRow] = []
    @Published private(set) var status = "No sensor URL set"
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var sensorName = ""

    private var urlString = ""
    private var active = false
    private var inFlight = false
    private var timer: Timer?

    init() {
        urlString = NearbyWifiSensor.normalize(UserDefaults.standard.string(forKey: FieldKitKeys.wifiSensorURL) ?? "")
        if urlString.isEmpty {
            status = "No sensor URL set"
        } else {
            status = "Not checked yet"
        }
    }

    deinit {
        timer?.invalidate()
    }

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func endpoint(from raw: String) -> URL? {
        let base = normalize(raw)
        guard !base.isEmpty else { return nil }
        return URL(string: base + "/networks")
    }

    func setURL(_ raw: String) {
        let clean = NearbyWifiSensor.normalize(raw)
        guard clean != urlString else {
            if active { poll() }
            return
        }
        urlString = clean
        UserDefaults.standard.set(clean, forKey: FieldKitKeys.wifiSensorURL)
        rows = []
        lastUpdate = nil
        sensorName = ""
        status = clean.isEmpty ? "No sensor URL set" : "Waiting for first check"
        if active, !clean.isEmpty { poll() }
    }

    // Called by AppModel when the app becomes active or leaves the front.
    func setActive(_ on: Bool) {
        active = on
        timer?.invalidate()
        timer = nil
        guard on else { return }
        if urlString.isEmpty {
            status = "No sensor URL set"
            return
        }
        poll()
        let t = Timer(timeInterval: 15.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // Called from the Refresh / Test buttons even when the sensor is idle.
    func poll() {
        guard !urlString.isEmpty, let url = NearbyWifiSensor.endpoint(from: urlString) else {
            status = "No sensor URL set"
            return
        }
        guard !inFlight else { return }
        inFlight = true
        NearbyWifiSensor.fetch(url: url) { [weak self] result in
            guard let self = self else { return }
            self.inFlight = false
            switch result {
            case .success(let payload):
                let classified = payload.networks.map { ap -> NearbyWifiRow in
                    let rule = NearbyWifiSensor.classify(ssid: ap.ssid, bssid: ap.bssid)
                    return NearbyWifiRow(ap: ap, type: rule?.type ?? "", vendor: rule?.vendor ?? "", conf: rule?.conf ?? "")
                }.sorted { a, b in
                    if a.flagged != b.flagged { return a.flagged }
                    return a.ap.rssi > b.ap.rssi
                }
                self.rows = classified
                self.lastUpdate = Date()
                let host = NearbyWifiSensor.host(of: self.urlString)
                self.sensorName = payload.sensor ?? host
                self.status = "\(classified.count) networks · sensor \(self.sensorName)"
                self.saveSnapshot(classified, sensor: self.sensorName)
            case .failure:
                self.status = "Sensor not reachable. Check the laptop script and the URL."
            }
        }
    }

    var title: String {
        if urlString.isEmpty { return "Wi-Fi sensor not set" }
        if rows.isEmpty { return "Wi-Fi sensor" }
        return "\(sensorName.isEmpty ? "Laptop" : sensorName) · \(rows.count) nearby"
    }

    var subtitle: String {
        if urlString.isEmpty { return "Run tools/wifi_sensor.py on a laptop on this Wi-Fi, then set its URL in Settings." }
        if let last = lastUpdate {
            return "Updated \(Freshness.ageText(since: last)) · \(urlString)"
        }
        return "\(status) · \(urlString)"
    }

    var flaggedCount: Int {
        rows.filter { $0.flagged }.count
    }

    private static func host(of raw: String) -> String {
        if let host = URL(string: raw)?.host { return host }
        return raw
    }

    static func fetch(url: URL, completion: @escaping (Result<NearbyWifiPayload, NearbyWifiError>) -> Void) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            guard error == nil,
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let data = data,
                  let payload = try? JSONDecoder().decode(NearbyWifiPayload.self, from: data) else {
                DispatchQueue.main.async { completion(.failure(NearbyWifiError(message: error?.localizedDescription ?? "Bad answer"))) }
                return
            }
            DispatchQueue.main.async { completion(.success(payload)) }
        }.resume()
    }

    // One quick check for the Settings test button: returns a short sentence.
    static func test(_ raw: String, completion: @escaping (String) -> Void) {
        guard let url = endpoint(from: raw) else {
            completion("Enter a URL such as http://192.168.1.20:8787")
            return
        }
        fetch(url: url) { result in
            switch result {
            case .success(let payload):
                let flagged = payload.networks.filter { ap in
                    classify(ssid: ap.ssid, bssid: ap.bssid) != nil
                }.count
                let name = payload.sensor ?? host(of: normalize(raw))
                completion("Sensor \(name) answered: \(payload.networks.count) networks, \(flagged) flagged by firmware rules.")
            case .failure:
                completion("No answer from \(url.absoluteString). Is the script running on a laptop on this Wi-Fi?")
            }
        }
    }

    // The firmware's Wi-Fi name rules through sqw_ios_classify_wifi, the same
    // call the joined-network scan uses. Only the name is checked; a name is
    // set by the network owner and can be wrong.
    static func classify(ssid: String, bssid: String) -> (type: String, vendor: String, conf: String)? {
        guard !ssid.isEmpty else { return nil }
        guard let p = sqw_ios_classify_wifi(ssid, bssid) else { return nil }
        let json = String(cString: p)
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String, !type.isEmpty else { return nil }
        return (type, obj["vendor"] as? String ?? "", obj["conf"] as? String ?? "")
    }

    // The latest snapshot replaces SquachWatch-Logs/wifi-nearby-<day>.csv, so
    // the file always matches what the screen showed last.
    private func saveSnapshot(_ list: [NearbyWifiRow], sensor: String) {
        guard !list.isEmpty else { return }
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyyMMdd"
        let stamp = iso.string(from: now)
        func esc(_ value: String) -> String {
            if value.contains(",") || value.contains("\"") || value.contains("\n") {
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return value
        }
        var text = "time_utc,sensor,ssid,bssid,rssi_dbm,channel,band,security,type,vendor,conf\n"
        for row in list {
            let fields: [String] = [
                stamp, sensor, row.ap.ssid, row.ap.bssid,
                String(row.ap.rssi), String(row.ap.channel), row.ap.band,
                row.ap.security, row.type, row.vendor, row.conf,
            ]
            text += fields.map(esc).joined(separator: ",") + "\n"
        }
        let url = DriveReport.logsFolder().appendingPathComponent("wifi-nearby-\(day.string(from: now)).csv")
        let payload = Data(text.utf8)
        DispatchQueue.global(qos: .utility).async {
            try? payload.write(to: url, options: .atomic)
        }
    }
}

// The Signals card for the laptop sensor.
struct NearbyWifiCardView: View {
    @ObservedObject var sensor: NearbyWifiSensor

    var body: some View {
        InstrumentSection(
            icon: "wifi.router",
            tint: Theme.sky,
            title: "Nearby Wi-Fi · laptop sensor",
            trailing: sensor.rows.isEmpty ? nil : "\(sensor.rows.count)",
            note: "iPhone cannot list nearby Wi-Fi networks, so a laptop on the same Wi-Fi scans with its own adapter (tools/wifi_sensor.py). The iPhone asks the laptop for the list every 15 s while Squatcher is in front. Names are checked with the firmware rules; a name can be set by its owner. Signal and channel come from the laptop adapter."
        ) {
            DotRow(
                color: sensor.rows.isEmpty ? Theme.textTertiary : (sensor.flaggedCount > 0 ? Theme.mint : Theme.sky),
                title: sensor.title,
                subtitle: sensor.subtitle,
                digits: true
            ) {
                SmallButton(title: "Refresh", systemImage: "arrow.clockwise", tint: Theme.sky) {
                    sensor.poll()
                }
                .accessibilityLabel("Ask the Wi-Fi sensor on the laptop again")
            }
            if !sensor.rows.isEmpty {
                ForEach(Array(sensor.rows.prefix(30).enumerated()), id: \.element.id) { item in
                    RowDivider()
                    row(item.element)
                }
                if sensor.rows.count > 30 {
                    RowDivider()
                    Text("\(sensor.rows.count - 30) more networks in the snapshot file.")
                        .font(.footnote)
                        .foregroundColor(Theme.textTertiary)
                        .padding(.horizontal, Metrics.rowPadding)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func row(_ row: NearbyWifiRow) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text(row.flagged ? row.type : (row.ap.band.isEmpty ? "WIFI" : row.ap.band.uppercased()))
                .font(.system(size: 9, weight: .heavy))
                .tracking(0.3)
                .foregroundColor(row.flagged ? Theme.onAccent : Theme.sky)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(row.flagged ? Theme.mint : Theme.sky.opacity(0.14), in: Capsule())
                .overlay(Capsule().stroke(row.flagged ? Color.clear : Theme.sky.opacity(0.28), lineWidth: 1))
                .fixedSize()
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.ap.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(metaLine(row))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(row.flagged ? Theme.mint : Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Text("\(row.ap.rssi)")
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundColor(row.ap.rssi >= -60 ? Theme.mint : (row.ap.rssi >= -75 ? Theme.amber : Theme.textSecondary))
                .padding(.top, 1)
        }
        .padding(.horizontal, Metrics.rowPadding)
        .padding(.vertical, 9)
    }

    private func metaLine(_ row: NearbyWifiRow) -> String {
        var parts: [String] = []
        if !row.ap.band.isEmpty { parts.append(row.ap.band) }
        if row.ap.channel > 0 { parts.append("ch \(row.ap.channel)") }
        parts.append("\(row.ap.rssi) dBm")
        if !row.ap.security.isEmpty { parts.append(row.ap.security) }
        if row.flagged {
            if !row.vendor.isEmpty { parts.append(row.vendor) }
            if !row.conf.isEmpty { parts.append(row.conf) }
        }
        if !row.ap.bssid.isEmpty { parts.append(row.ap.bssid) }
        return parts.joined(separator: " · ")
    }
}
