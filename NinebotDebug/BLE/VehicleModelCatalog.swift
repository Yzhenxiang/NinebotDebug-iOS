import Foundation

/// Port of VehicleModelCatalog.java — maps the first four characters of a
/// vehicle serial (its advertised BLE name) to a display model name.
enum VehicleModelCatalog {
    struct Match {
        let code: String
        let displayName: String
        let scanLabel: String
    }

    private static let models: [(code: String, names: [String])] = [
        ("2PDE", ["MzMIX 2025"]),
        ("2PDA", ["MzMAX 2025", "MMAX2 110P"]),
        ("0WDA", ["MzMIX 2024"]),
        ("2PDD", ["Mz110"]),
        ("2VDA", ["MMAX110 Mk2"]),
        ("1RDA", ["MMAX2 110P"]),
        ("1RDF", ["MMAX2 110P EVA"]),
        ("N4DE", ["Dz110P"]),
        ("N4DI", ["Dz110P Mk2"]),
        ("1PDB", ["Kz110"]),
        ("0KDK", ["F2z110 MAX"]),
        ("0MDA", ["Cz90"]),
        ("26DA", ["Fz1 60"]),
        ("36DC", ["Fz3 30"]),
        ("36DB", ["Fz3 110"]),
        ("3QDB", ["Fz5 110"]),
        ("4LDA", ["Mz3 30"]),
        ("4LDB", ["Mz3 30闪骑"]),
        ("2HDC", ["N3 70c"]),
    ]

    private static let serialPattern = try? NSRegularExpression(pattern: "^[A-Z0-9]{15}$")

    static func normalize(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    static func match(_ serial: String?) -> Match? {
        let normalized = normalize(serial)
        guard normalized.count >= 4 else { return nil }
        let code = String(normalized.prefix(4))
        guard let entry = models.first(where: { $0.code == code }) else { return nil }
        let display = entry.names.joined(separator: " / ")
        return Match(code: code, displayName: display, scanLabel: "\(display) (\(code))")
    }

    static func displayName(_ serial: String?) -> String? {
        match(serial)?.displayName
    }

    static func scanLabel(_ serial: String?) -> String? {
        match(serial)?.scanLabel
    }

    static func isKnownSerial(_ serial: String?) -> Bool {
        let normalized = normalize(serial)
        guard let regex = serialPattern else { return false }
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        guard regex.firstMatch(in: normalized, range: range) != nil else { return false }
        return models.contains { $0.code == String(normalized.prefix(4)) }
    }
}
