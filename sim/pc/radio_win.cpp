// SquachWatch-PC -- Windows radio layer for the firmware's real engine.
//
// The firmware's src/detection.cpp compiles unchanged against the ESP32 /
// NimBLE headers in radio_inc/. This file supplies the definitions those
// headers declare. Instead of a Linux monitor interface, the observations
// come from the PC radio bridge (Windows WLAN scan + WinRT BLE watcher,
// driven by squachwatch_pc.py):
//
//   pcradio::feedBle()     one raw BLE advertisement -> NimBLE scan callbacks
//                          -> BleScanCallbacks::handle() in detection.cpp
//   pcradio::feedBeacon()  one AP (BSSID, SSID, RSSI, channel, security)
//                          wrapped in a valid 802.11 beacon -> the registered
//                          promiscuous callback -> onWifiFrame() in detection.cpp
//
// The real signature tables, confidence grades, dedupe/merge, type filters,
// AP evil-twin tracker, MY ALERTS, log rotation, raw scan, watch/hunt and
// SquachMesh state machine all run above these two entry points.
#include "WiFi.h"
#include "SD.h"
#include "esp_wifi.h"
#include "esp_netif.h"
#include "esp_bt.h"
#include "NimBLEDevice.h"
#include "NimBLEScan.h"
#include "NimBLEAdvertising.h"
#include "NimBLEAdvertisedDevice.h"
#include "nimble/porting/nimble/include/nimble/nimble_port.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <string>
#include <vector>

// ------------------------------------------------------------------ esp_wifi
namespace {
struct WifiState {
    wifi_mode_t  mode = WIFI_MODE_NULL;
    bool         started = false;
    bool         promisc = false;
    uint8_t      channel = 1;
    uint32_t     filterMask = 0;
    wifi_promiscuous_rx_cb_t rxCb = nullptr;
};
WifiState& wifiSt() {
    static WifiState s;
    return s;
}
}   // namespace

esp_err_t esp_wifi_init(const wifi_init_config_t*) { return ESP_OK; }
esp_err_t esp_wifi_deinit(void) {
    WifiState& s = wifiSt();
    s.started = false;
    s.promisc = false;
    s.mode = WIFI_MODE_NULL;
    return ESP_OK;
}
esp_err_t esp_wifi_start(void) { wifiSt().started = true; return ESP_OK; }
esp_err_t esp_wifi_stop(void) {
    WifiState& s = wifiSt();
    s.started = false;
    s.promisc = false;
    return ESP_OK;
}
esp_err_t esp_wifi_set_mode(wifi_mode_t mode) { wifiSt().mode = mode; return ESP_OK; }
esp_err_t esp_wifi_get_mode(wifi_mode_t* mode) {
    if (mode) *mode = wifiSt().mode;
    return ESP_OK;
}
esp_err_t esp_wifi_set_channel(uint8_t primary, wifi_second_chan_t) {
    if (primary) wifiSt().channel = primary;
    return ESP_OK;
}
esp_err_t esp_wifi_get_channel(uint8_t* primary, wifi_second_chan_t* secondary) {
    if (primary) *primary = wifiSt().channel;
    if (secondary) *secondary = WIFI_SECOND_CHAN_NONE;
    return ESP_OK;
}
esp_err_t esp_wifi_set_band_mode(wifi_band_mode_t) { return ESP_OK; }
esp_err_t esp_wifi_set_promiscuous(bool enable) {
    wifiSt().promisc = enable;
    return ESP_OK;
}
esp_err_t esp_wifi_get_promiscuous(bool* enable) {
    if (enable) *enable = wifiSt().promisc;
    return ESP_OK;
}
esp_err_t esp_wifi_set_promiscuous_filter(const wifi_promiscuous_filter_t* filter) {
    if (filter) wifiSt().filterMask = filter->filter_mask;
    return ESP_OK;
}
esp_err_t esp_wifi_set_promiscuous_rx_cb(wifi_promiscuous_rx_cb_t cb) {
    wifiSt().rxCb = cb;
    return ESP_OK;
}
esp_err_t esp_wifi_scan_start(const wifi_scan_config_t*, bool) { return ESP_OK; }
esp_err_t esp_wifi_scan_get_ap_num(uint16_t* num) {
    if (num) *num = 0;
    return ESP_OK;
}
esp_err_t esp_wifi_scan_get_ap_records(uint16_t* num, wifi_ap_record_t*) {
    if (num) *num = 0;
    return ESP_OK;
}
esp_err_t esp_wifi_clear_ap_list(void) { return ESP_OK; }
esp_err_t esp_wifi_get_max_tx_power(int8_t* tx_power) {
    if (tx_power) *tx_power = 20;
    return ESP_OK;
}
esp_err_t esp_wifi_get_country(wifi_country_t* country) {
    if (country) {
        country->cc[0] = 'U'; country->cc[1] = 'S'; country->cc[2] = '\0';
        country->schan = 1; country->nchan = 13; country->max_txpwr = 20;
    }
    return ESP_OK;
}

// -------------------------------------------------------------- esp_netif
static esp_netif_t s_staNetif;
esp_netif_t* esp_netif_get_handle_from_ifkey(const char*) { return &s_staNetif; }
esp_err_t esp_netif_attach_wifi_station(esp_netif_t*) { return ESP_OK; }

// ----------------------------------------------------------------- esp_bt
int esp_bt_controller_get_status(void) { return ESP_BT_CONTROLLER_STATUS_ENABLED; }

// ------------------------------------------------------------------ WiFi
WiFiClass WiFi;

namespace {
struct PcAp {
    uint8_t bssid[6];
    char    ssid[33];
    int8_t  rssi;
    uint8_t channel;
    bool    privacy;
};
std::vector<PcAp> s_scanCache;      // latest real scan sent by the PC bridge
std::vector<PcAp> s_scanSnap;       // snapshot handed to the UI when done
bool s_scanValid = false;
bool s_scanRequested = false;
uint32_t s_scanDoneAt = 0;
uint32_t s_scanStartedAt = 0;
}   // namespace

int WiFiClass::scanNetworks(bool async, bool, bool, uint32_t) {
    s_scanSnap.clear();
    s_scanValid = false;
    s_scanRequested = true;
    _scanning = true;
    _scanAt = millis();
    s_scanStartedAt = millis();
    // 1.2 s is enough for the orchestrator to deliver a fresh WLAN sweep.
    s_scanDoneAt = _scanAt + 1200;
    std::fprintf(stderr, "[pc] WIFI_SCAN_REQUEST\n");
    std::fflush(stderr);
    (void)async;
    return -1;   // WIFI_SCAN_RUNNING
}

int8_t WiFiClass::scanComplete() {
    if (!_scanning) return s_scanValid ? (int8_t)s_scanSnap.size() : -2;
    if ((int32_t)(millis() - s_scanDoneAt) < 0) return -1;
    _scanning = false;
    s_scanSnap = s_scanCache;
    // Strongest first, like the firmware's own scan display expects.
    std::sort(s_scanSnap.begin(), s_scanSnap.end(),
              [](const PcAp& a, const PcAp& b) { return a.rssi > b.rssi; });
    s_scanValid = true;
    std::fprintf(stderr, "[wifi_scan] PC WLAN sweep: %u network(s)\n", (unsigned)s_scanSnap.size());
    return (int8_t)s_scanSnap.size();
}

void WiFiClass::scanDelete() {
    _scanning = false;
    s_scanSnap.clear();
    s_scanValid = false;
    s_scanRequested = false;
}

namespace {
const PcAp* scanAp(uint8_t i) {
    return (s_scanValid && i < s_scanSnap.size()) ? &s_scanSnap[i] : nullptr;
}
}

String WiFiClass::SSID(uint8_t i) { const PcAp* a = scanAp(i); return a ? String(a->ssid) : String(); }
int WiFiClass::RSSI(uint8_t i) { const PcAp* a = scanAp(i); return a ? a->rssi : 0; }
uint8_t WiFiClass::channel(uint8_t i) { const PcAp* a = scanAp(i); return a ? a->channel : 0; }
WIFICIPHER WiFiClass::encryptionType(uint8_t i) {
    const PcAp* a = scanAp(i);
    return (a && a->privacy) ? WIFI_AUTH_WPA2_PSK : WIFI_AUTH_OPEN;
}
const uint8_t* WiFiClass::BSSID(uint8_t i) { const PcAp* a = scanAp(i); return a ? a->bssid : nullptr; }

// ------------------------------------------------------------------ NimBLE
namespace {
NimBLEScan s_scan;
NimBLEAdvertising s_adv;
bool s_bleInit = false;
bool s_advWarned = false;
}   // namespace

bool NimBLEDevice::init(const std::string&) { s_bleInit = true; return true; }
bool NimBLEDevice::isInitialized() { return s_bleInit; }
NimBLEScan* NimBLEDevice::getScan() { return &s_scan; }
NimBLEAdvertising* NimBLEDevice::getAdvertising() { return &s_adv; }
NimBLEAddress NimBLEDevice::getAddress() {
    // A stable locally-administered address for this PC build. It names the
    // board in SquachMesh frames; it is not the Wi-Fi adapter's MAC.
    static const uint8_t pcAddr[6] = { 0x02, 0x50, 0x43, 0xC0, 0xFF, 0xEE };
    static NimBLEAddress a(pcAddr);
    return a;
}

bool NimBLEAdvertising::start() {
    // Windows' WinRT publisher is not wired in this build. Report failure
    // rather than claiming the radio is advertising when nothing is sent.
    if (!s_advWarned) {
        s_advWarned = true;
        std::fprintf(stderr, "[pc] BLE transmit is not available on the PC port; SquachMesh receive only\n");
    }
    _advertising = false;
    return false;
}
bool NimBLEAdvertising::stop() { _advertising = false; return true; }

bool NimBLEScan::start(uint32_t, bool, bool) {
    _scanning = true;
    std::fprintf(stderr, "[pc] BLE scanner armed (observations arrive from the PC bridge)\n");
    return true;
}
bool NimBLEScan::stop() {
    _scanning = false;
    return true;
}

// ------------------------------------------------- NimBLEAdvertisedDevice
NimBLEAdvertisedDevice::NimBLEAdvertisedDevice(const uint8_t* advData, size_t len, int rssi,
                                               const uint8_t* addr, uint8_t advType)
    : _rssi((int16_t)rssi), _advType(advType) {
    if (advData && len) _payload.assign(advData, advData + len);
    if (addr) _addr = NimBLEAddress(addr);

    size_t off = 0;
    while (off + 2 <= len) {
        const uint8_t fLen = advData[off];
        if (fLen == 0) break;
        if (off + 1 + fLen > len) break;
        const uint8_t fType = advData[off + 1];
        const uint8_t* d = advData + off + 2;
        const size_t dLen = (size_t)fLen - 1;
        if (fType == 0x09 || (fType == 0x08 && _name.empty())) {
            _name.assign(reinterpret_cast<const char*>(d), dLen);
        } else if (fType == 0xFF && dLen >= 2) {
            _mfgData.emplace_back(reinterpret_cast<const char*>(d), dLen);
        } else if (fType == 0x02 || fType == 0x03) {
            for (size_t i = 0; i + 1 < dLen; i += 2)
                _uuids.emplace_back((uint16_t)((uint16_t)d[i] | ((uint16_t)d[i + 1] << 8)));
        } else if (fType == 0x06 || fType == 0x07) {
            for (size_t i = 0; i + 15 < dLen; i += 16) {
                uint8_t be[16];
                for (int k = 0; k < 16; k++) be[k] = d[i + 15 - k];
                _uuids.emplace_back(be, 16);
            }
        }
        off += 1 + fLen;
    }
}

// ---------------------------------------------------------- NimBLEUUID
namespace {
uint8_t hexVal(char c) {
    if (c >= '0' && c <= '9') return (uint8_t)(c - '0');
    if (c >= 'a' && c <= 'f') return (uint8_t)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (uint8_t)(c - 'A' + 10);
    return 0xFF;
}
}
NimBLEUUID::NimBLEUUID(const uint8_t* data, size_t len) : _size(0) {
    if (len == 2) {
        _u16 = (uint16_t)((uint16_t)data[0] | ((uint16_t)data[1] << 8));
        _size = 2;
    } else if (len == 16) {
        for (size_t i = 0; i < 16; i++) _u128[i] = data[i];
        _size = 16;
    }
}
NimBLEUUID::NimBLEUUID(const std::string& s) : _size(0) { parseString(s); }
void NimBLEUUID::parseString(const std::string& s) {
    std::string hex;
    for (char c : s)
        if (isxdigit((unsigned char)c)) hex += (char)tolower((unsigned char)c);
    if (hex.size() == 4) {
        _u16 = (uint16_t)strtol(hex.c_str(), nullptr, 16);
        _size = 2;
    } else if (hex.size() == 32) {
        for (int i = 0; i < 16; i++) {
            char two[3] = { hex[2 * i], hex[2 * i + 1], 0 };
            _u128[i] = (uint8_t)(hexVal(two[0]) * 16 + hexVal(two[1]));
        }
        _size = 16;
    }
}
bool NimBLEUUID::equals(const NimBLEUUID& other) const {
    if (_size != other._size) return false;
    if (_size == 2) return _u16 == other._u16;
    if (_size == 16) return memcmp(_u128, other._u128, 16) == 0;
    return true;
}
std::string NimBLEUUID::toString() const {
    char buf[37];
    if (_size == 2) snprintf(buf, sizeof buf, "%04x", _u16);
    else if (_size == 16) { for (int i = 0; i < 16; i++) snprintf(buf + 2 * i, 3, "%02x", _u128[i]); }
    else buf[0] = 0;
    return std::string(buf);
}

// -------------------------------------------------------- nimble_port
namespace {
struct PendingEvent { ble_npl_event* ev; };
std::vector<PendingEvent> s_events;
}
void ble_npl_event_init(struct ble_npl_event* ev, ble_npl_event_fn_t fn, void* arg) {
    ev->fn = fn;
    ev->arg = arg;
    ev->link.next = nullptr;
}
void ble_npl_eventq_put(void*, struct ble_npl_event* ev) {
    // Host events (scan flush stop/start) deferred to pump() on the UI thread.
    if (ev && std::find_if(s_events.begin(), s_events.end(),
                           [ev](const PendingEvent& p) { return p.ev == ev; }) == s_events.end())
        s_events.push_back({ ev });
}
void* nimble_port_get_dflt_eventq(void) {
    static int q;
    return &q;
}

// ------------------------------------------------------------- PC bridge
namespace pcradio {

struct ScanAp {
    uint8_t bssid[6];
    char    ssid[33];
    int8_t  rssi;
    uint8_t channel;
    bool    privacy;
};

void clearWifiScanRecords() { s_scanCache.clear(); }

void addWifiScanRecord(const ScanAp& r) {
    PcAp p{};
    memcpy(p.bssid, r.bssid, 6);
    strncpy(p.ssid, r.ssid, sizeof(p.ssid) - 1);
    p.rssi = r.rssi;
    p.channel = r.channel;
    p.privacy = r.privacy;
    s_scanCache.push_back(p);
}

void pump() {
    if (s_events.empty()) return;
    std::vector<PendingEvent> now;
    now.swap(s_events);
    for (const PendingEvent& p : now) {
        if (p.ev && p.ev->fn) p.ev->fn(p.ev);
    }
}

// Deliver one raw BLE advertisement (addr is LSB-first, like NimBLE's
// ble_addr_t::val; payload is the AD structures, no AdvA header).
//
// The radio helper pairs a primary advert with its scan response and sends
// the merged AD payload plus the primary HCI advertisement type. NimBLE's
// active scan reports the same device twice: onDiscovered when the advert
// arrives, then onResult with the complete data. The firmware counts adverts
// in onDiscovered and runs handle() in onResult; for legacy scannable adverts
// onDiscovered also runs handle() at first sight. Its dedupe turns the second
// handle() into an update of the same entry, which is the device behaviour.
bool feedBle(const uint8_t addr[6], uint8_t addrType, int8_t rssi, uint8_t advType,
             const uint8_t* payload, size_t len) {
    NimBLEScanCallbacks* cbs = s_scan.callbacks();
    if (!cbs || !s_scan.isScanning()) return false;
    if (len > 62) len = 62;
    NimBLEAdvertisedDevice dev(payload, len, rssi, addr, advType);
    (void)addrType;   // legacy scanners do not need the type for these signatures
    cbs->onDiscovered(&dev);
    cbs->onResult(&dev);
    return true;
}

// Build a valid 802.11 beacon with a DS Parameter Set IE and the four-byte
// FCS the firmware's parser expects, then hand it to the registered
// promiscuous callback. This exercises onWifiFrame() and processWiFiQ()
// exactly as an 802.11 beacon heard by the ESP32 would.
bool feedBeacon(const uint8_t bssid[6], int8_t rssi, uint8_t channel, bool encrypted,
                const char* ssid, size_t ssidLen) {
    WifiState& w = wifiSt();
    if (!w.promisc || !w.rxCb) return false;
    if (ssidLen > 32) ssidLen = 32;
    uint8_t frame[36 + 2 + 32 + 3 + 4];   // header+fixed, SSID IE, DS IE, FCS
    memset(frame, 0, sizeof frame);
    // 802.11 header: FC(2) duration(2) DA(6) SA(6) BSSID(6) seq(2) = 24.
    frame[0] = 0x80; frame[1] = 0x00;                 // management / beacon
    memset(frame + 4, 0xFF, 6);                       // DA broadcast
    memcpy(frame + 10, bssid, 6);                     // SA
    memcpy(frame + 16, bssid, 6);                     // BSSID
    // Fixed parameters (offsets 24..35): timestamp zero, interval 100 TU,
    // capability ESS (+ Privacy when encrypted) = 0x0411 / 0x0401 little-endian.
    frame[32] = 0x64; frame[33] = 0x00;
    frame[34] = encrypted ? 0x11 : 0x01;
    frame[35] = 0x04;
    size_t n = 36;
    frame[n++] = 0x00; frame[n++] = (uint8_t)ssidLen;
    if (ssid && ssidLen) memcpy(frame + n, ssid, ssidLen);
    n += ssidLen;
    if (channel >= 1 && channel <= 13) { frame[n++] = 0x03; frame[n++] = 0x01; frame[n++] = channel; }
    frame[n++] = 0; frame[n++] = 0; frame[n++] = 0; frame[n++] = 0;   // FCS
    wifi_promiscuous_pkt_t pkt{};
    pkt.payload = frame;
    pkt.rx_ctrl.sig_len = (uint16_t)n;
    pkt.rx_ctrl.rssi = rssi;
    pkt.rx_ctrl.channel = channel ? channel : 1;
    w.rxCb(&pkt, WIFI_PROMISC_RX_MGMT);
    return true;
}

// Deliver a complete 802.11 frame (without FCS; this adds four zero bytes).
bool feedFrame(const uint8_t* body, size_t bodyLen, int8_t rssi, uint8_t channel) {
    WifiState& w = wifiSt();
    if (!w.promisc || !w.rxCb || !body || bodyLen < 24) return false;
    if (bodyLen > 4096) bodyLen = 4096;
    static uint8_t frame[4104];
    memcpy(frame, body, bodyLen);
    memset(frame + bodyLen, 0, 4);
    const size_t n = bodyLen + 4;
    wifi_promiscuous_pkt_t pkt{};
    pkt.payload = frame;
    pkt.rx_ctrl.sig_len = (uint16_t)n;
    pkt.rx_ctrl.rssi = rssi;
    pkt.rx_ctrl.channel = channel ? channel : 1;
    const uint8_t type = (uint8_t)((body[0] >> 2) & 0x03);
    const wifi_promiscuous_pkt_type_t pt = type == 0 ? WIFI_PROMISC_RX_MGMT
                                          : type == 2 ? WIFI_PROMISC_RX_DATA
                                                      : WIFI_PROMISC_RX_CTL;
    w.rxCb(&pkt, pt);
    return true;
}

}   // namespace pcradio
