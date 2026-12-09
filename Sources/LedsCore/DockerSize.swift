import Foundation

/// Parses the human-readable sizes the Docker CLI prints ("1.23GB",
/// "512kB", "0B", "2.1GB (45%)"). Docker formats with decimal units.
public enum DockerSize {
    private static let multipliers: [(suffix: String, factor: Double)] = [
        ("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1),
    ]

    public static func parse(_ text: String) -> Int64? {
        // Drop a trailing percentage such as " (45%)".
        let head = text.split(separator: "(").first.map(String.init) ?? text
        let trimmed = head.trimmingCharacters(in: .whitespaces)
        for (suffix, factor) in multipliers where trimmed.hasSuffix(suffix) {
            let number = trimmed.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard let value = Double(number), value.isFinite, value >= 0 else { return nil }
            return Int64((value * factor).rounded())
        }
        return nil
    }
}
