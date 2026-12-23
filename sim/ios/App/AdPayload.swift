import Foundation
import CoreBluetooth

// Turns the advertisement dictionary CoreBluetooth gives us into the standard
// AD structures (length, type, data) that the firmware's parser walks.
//
// CoreBluetooth already merges a primary advertisement and its scan response
// into one dictionary, which is what an ESP32 active scan reports after the
// reply arrives. iOS never exposes the peripheral's Bluetooth MAC address, so
// a per-app UUID is turned into six pseudo-address bytes. Dedupe and logs work
// with that stable pseudonym; signatures that require a real MAC OUI cannot.
enum AdPayload {
    // fallbackName is CoreBluetooth's cached peripheral name, used when the
    // advertisement carries no local name of its own, so the watch can show
    // what the device is called.
    static func build(from data: [String: Any], fallbackName: String = "") -> [UInt8] {
        var out: [UInt8] = []
        let connectable = (data[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? false
        append(0x01, connectable ? [0x06] : [0x04], to: &out)

        if let mfg = data[CBAdvertisementDataManufacturerDataKey] as? Data {
            append(0xFF, [UInt8](mfg), to: &out)
        }

        appendUUIDList(data[CBAdvertisementDataServiceUUIDsKey], to: &out)
        appendUUIDList(data[CBAdvertisementDataOverflowServiceUUIDsKey], to: &out)

        if let serviceData = data[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (uuid, value) in serviceData {
                var payload = uuidLittleEndian(uuid)
                payload.append(contentsOf: [UInt8](value))
                append(0x16, payload, to: &out)
            }
        }

        if let name = data[CBAdvertisementDataLocalNameKey] as? String {
            append(0x09, Array(name.utf8), to: &out)
        } else if !fallbackName.isEmpty {
            append(0x09, Array(fallbackName.utf8), to: &out)
        }

        if let tx = data[CBAdvertisementDataTxPowerLevelKey] as? NSNumber {
            append(0x0A, [UInt8(bitPattern: tx.int8Value)], to: &out)
        }

        return out
    }

    // A stable six-byte pseudonym for this app install. iOS hides the real
    // Bluetooth address; CoreBluetooth gives each peripheral a UUID instead.
    // Returned in NimBLE order (least-significant byte first), because the
    // engine reverses it into printable order before its checks.
    static func pseudoAddress(_ id: UUID) -> [UInt8] {
        var raw = id.uuid
        var printed = withUnsafeBytes(of: &raw) { Array($0.prefix(6)) }
        // A set-up AirTag is accepted only from a random static address: the
        // top two bits of its printable first byte must be 11 (detection.cpp).
        printed[0] = (printed[0] & 0x3F) | 0xC0
        return Array(printed.reversed())
    }

    private static func append(_ type: UInt8, _ value: [UInt8], to out: inout [UInt8]) {
        let len = value.count + 1
        guard len <= 255, out.count + 1 + len <= 62 else { return }
        out.append(UInt8(len))
        out.append(type)
        out.append(contentsOf: value)
    }

    // BLE UUIDs travel least-significant byte first on air.
    private static func uuidLittleEndian(_ id: CBUUID) -> [UInt8] {
        Array(id.data.reversed())
    }

    private static func appendUUIDList(_ value: Any?, to out: inout [UInt8]) {
        guard let ids = value as? [CBUUID] else { return }
        for id in ids {
            let le = uuidLittleEndian(id)
            let type: UInt8
            switch le.count {
            case 2: type = 0x03    // complete list of 16-bit Service UUIDs
            case 4: type = 0x05    // complete list of 32-bit Service UUIDs
            case 16: type = 0x07   // complete list of 128-bit Service UUIDs
            default: continue
            }
            append(type, le, to: &out)
        }
    }
}
