// SquachWatch-PC -- interface between the harness/orchestrator and the
// Windows radio layer that feeds the real detection engine.
#pragma once
#include <cstddef>
#include <cstdint>

namespace pcradio {

struct ScanAp {
    uint8_t bssid[6];
    char    ssid[33];
    int8_t  rssi;
    uint8_t channel;
    bool    privacy;
};

void clearWifiScanRecords();
void addWifiScanRecord(const ScanAp& record);
void pump();

bool feedBle(const uint8_t addr[6], uint8_t addrType, int8_t rssi, uint8_t advType,
             const uint8_t* payload, size_t len);
bool feedBeacon(const uint8_t bssid[6], int8_t rssi, uint8_t channel, bool encrypted,
                const char* ssid, size_t ssidLen);
bool feedFrame(const uint8_t* body, size_t bodyLen, int8_t rssi, uint8_t channel);


}   // namespace pcradio
