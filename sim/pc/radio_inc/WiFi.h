// SquachWatch-PC -- Windows-friendly WiFi class stub (adapted from the
// Cardputer Zero radio headers). The raw scan getters are backed by the PC
// radio bridge (sim/pc/radio_win.cpp), which fills its table from real
// Windows WLAN scan results.
#pragma once
#include <cstdint>
#include <cstring>
#include <string>

using String = std::string;

enum WIFICIPHER {
    WIFI_AUTH_OPEN = 0,
    WIFI_AUTH_WPA_PSK,
    WIFI_AUTH_WPA2_PSK,
    WIFI_AUTH_WPA_WPA2_PSK
};

enum WiFiMode_t { WIFI_OFF = 0, WIFI_STA, WIFI_AP, WIFI_APSTA };

enum WiFiStatus_t {
    WL_IDLE_STATUS = 0,
    WL_SCAN_COMPLETED,
    WL_NO_SSID_FOUND,
    WL_GOT_IP,
    WL_CONNECTION_LOST,
    WL_AUTH_FAILED
};
#define WL_CONNECTED WL_GOT_IP

class WiFiClass {
public:
    bool begin(const char*, const char* = nullptr, int = 0) { return false; }
    bool mode(WiFiMode_t m) { _mode = m; return true; }
    WiFiMode_t mode() { return _mode; }
    WiFiStatus_t status() { return WL_GOT_IP; }

    int scanNetworks(bool async = false, bool showHiddenAPs = false,
                     bool passive = true, uint32_t maxMsPerChan = 300);
    int8_t scanComplete();
    void scanDelete();
    bool scanInProgress() const { return _scanning; }

    String SSID() { return String(); }
    String SSID(uint8_t i);
    int RSSI() { return -127; }
    int RSSI(uint8_t i);
    uint8_t channel() { return 1; }
    uint8_t channel(uint8_t i);
    WIFICIPHER encryptionType(uint8_t i);
    const uint8_t* BSSID() { return nullptr; }
    const uint8_t* BSSID(uint8_t i);
    bool disconnect() { return true; }
    bool setTxPower(int8_t) { return false; }

private:
    WiFiMode_t _mode = WIFI_OFF;
    bool _scanning = false;
    uint32_t _scanAt = 0;
};

extern WiFiClass WiFi;
