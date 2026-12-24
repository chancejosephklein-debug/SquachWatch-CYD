import Foundation

// The firmware's BLE signature categories, with what each one means and what
// it does not prove. The matching itself stays in the firmware tables
// (SquatchWatch-CYD 1.56.0); this catalog only explains the result.

struct SignatureInfo: Equatable {
    let type: String
    let name: String
    let category: String
    let summary: String
    let limitation: String
}

enum SignatureCatalog {
    static let version = AppInfo.signatureVersion

    static let all: [SignatureInfo] = [
        SignatureInfo(
            type: "FLOCK",
            name: "Flock Safety",
            category: "ALPR / camera",
            summary: "Flock Safety cameras, sensors and power units that advertise with a Flock device name or a registered signature block.",
            limitation: "Generic Espressif and other silicon are kept out of FLOCK. A match points to a Flock device, but it is not a confirmed camera."
        ),
        SignatureInfo(
            type: "AXON",
            name: "Axon",
            category: "Body camera / LE gear",
            summary: "Axon body cameras, docks and field equipment (Axon-Body, Axon-BWC, Axon-Field, Axon-Signal and related names).",
            limitation: "The match comes from advert names and patterns. Nearby police gear can be a camera, a dock or a charger."
        ),
        SignatureInfo(
            type: "META",
            name: "Ray-Ban Meta",
            category: "Smart glasses",
            summary: "Ray-Ban Meta smart glasses advertisements.",
            limitation: "A match shows Meta glasses nearby, not who is wearing them or whether they are recording."
        ),
        SignatureInfo(
            type: "SKIMMER",
            name: "Bluetooth skimmer module",
            category: "Card skimmer clue",
            summary: "HC-03, HC-05 and HC-06 Bluetooth serial modules, often used in card skimmers and DIY electronics.",
            limitation: "The module is common in hobby projects and prototypes too. Treat it as a clue, not proof of a skimmer."
        ),
        SignatureInfo(
            type: "RAVEN",
            name: "Raven",
            category: "Gunshot detector",
            summary: "Raven acoustic gunshot detection equipment.",
            limitation: "The firmware table matches the advert, not a confirmed installation."
        ),
        SignatureInfo(
            type: "AIRTAG",
            name: "Apple AirTag / Find My",
            category: "Tracker",
            summary: "Apple AirTag or another Find My network tag advertising nearby.",
            limitation: "Find My tags are common. A single sighting does not show that a tag is following you."
        ),
        SignatureInfo(
            type: "DRONE",
            name: "Drone Remote ID",
            category: "Drone",
            summary: "OpenDroneID / Remote ID broadcasts from drones.",
            limitation: "Only drones that broadcast Remote ID appear. Many drones stay silent."
        ),
        SignatureInfo(
            type: "ALPR",
            name: "Motorola / Vigilant ALPR",
            category: "ALPR",
            summary: "Motorola and Vigilant fixed or mobile license plate readers.",
            limitation: "A match identifies equipment from the firmware tables, not its owner or use."
        ),
        SignatureInfo(
            type: "CAMERA",
            name: "Camera",
            category: "Camera",
            summary: "Cameras recognized by the firmware's OUI and advertisement rules.",
            limitation: "Many cameras share chips with other devices. Check the detail card before treating one as a camera."
        ),
        SignatureInfo(
            type: "RING",
            name: "Ring",
            category: "Doorbell / camera",
            summary: "Ring doorbells and cameras.",
            limitation: "A match is a nearby Ring product, not proof that it is recording."
        ),
        SignatureInfo(
            type: "SAMSUNG_TAG",
            name: "Samsung SmartTag",
            category: "Tracker",
            summary: "Samsung Galaxy SmartTag and SmartTag+ trackers.",
            limitation: "Trackers are common. One sighting does not show that a tag is following you."
        ),
        SignatureInfo(
            type: "GOOGLE_TAG",
            name: "Google Find My Device tag",
            category: "Tracker",
            summary: "Google Find My Device network trackers (Chipolo, Pebblebee, Motorola Tag and others).",
            limitation: "Several brands share this network. A single sighting does not show that a tag is following you."
        ),
        SignatureInfo(
            type: "TILE",
            name: "Tile",
            category: "Tracker",
            summary: "Tile Bluetooth trackers.",
            limitation: "Trackers are common. One sighting does not show that a tag is following you."
        ),
        SignatureInfo(
            type: "IBEACON",
            name: "iBeacon",
            category: "Beacon",
            summary: "Apple iBeacon proximity beacons used by retail and venues. Ships off by default in the firmware.",
            limitation: "Beacons are usually retail or venue infrastructure, not police kit."
        ),
        SignatureInfo(
            type: "HACKER",
            name: "Radio-audit tool",
            category: "Pentest hardware",
            summary: "Exact signatures for Flipper Zero, Pwnagotchi, Wi-Fi Pineapple and similar radio-audit hardware.",
            limitation: "Only exact signatures are included. Bare Espressif and other generic modules are not treated as tools."
        ),
        SignatureInfo(
            type: "LISTENER",
            name: "Smart speaker",
            category: "Speaker with microphones",
            summary: "Smart speakers with microphones: Sonos, Apple HomePod, and Echo or Google speakers in setup mode. Ships off by default.",
            limitation: "A speaker in a home or hotel room is not a threat. The room check is a reminder, not a finding."
        ),
    ]

    static func info(for type: String) -> SignatureInfo? {
        let code = type.trimmingCharacters(in: .whitespaces).uppercased()
        return all.first { $0.type == code }
    }

    static func category(for type: String) -> String {
        info(for: type)?.category ?? "Firmware match"
    }
}
