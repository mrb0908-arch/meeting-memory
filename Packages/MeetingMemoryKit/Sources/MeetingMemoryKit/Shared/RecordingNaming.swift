import Foundation

/// File naming shared by the iPhone recorder and the Mac importer, so the Mac can tell
/// when an iPhone recording was made from its file name alone.
public enum RecordingNaming {
    public static let iCloudFolderName = "Meeting Memory"
    public static let importedSubfolderName = "Imported on Mac"
    public static let iPhonePrefix = "iPhone Recording"

    public static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "aifc", "caf", "aac", "flac"]
    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    public static var supportedExtensions: Set<String> { audioExtensions.union(videoExtensions) }

    private static func stampFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }

    /// "iPhone Recording 2026-12-09 at 14.32.05.m4a"
    public static func iPhoneFileName(for date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = stampFormatter()
        formatter.timeZone = timeZone
        return "\(iPhonePrefix) \(formatter.string(from: date)).m4a"
    }

    /// The recording date encoded in a file name, if any.
    public static func date(fromFileName name: String, timeZone: TimeZone = .current) -> Date? {
        let rx = Rx(#"(\d{4}-\d{2}-\d{2} at \d{2}\.\d{2}\.\d{2})"#)
        guard let stamp = rx.firstMatch(in: name)?.group(1) else { return nil }
        let formatter = stampFormatter()
        formatter.timeZone = timeZone
        return formatter.date(from: stamp)
    }

    public static func isIPhoneRecording(_ name: String) -> Bool {
        name.hasPrefix(iPhonePrefix)
    }

    /// "Meeting – Dec 9, 2:32 PM"
    public static func defaultTitle(for date: Date, source: MeetingSource) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd jmm")
        let stamp = formatter.string(from: date)
        switch source {
        case .iphone: return "iPhone recording – \(stamp)"
        case .recorded: return "Meeting – \(stamp)"
        case .imported, .sample: return "Meeting – \(stamp)"
        }
    }

    /// A readable title from an imported file's name ("q3_budget-review.m4a" → "Q3 budget review").
    public static func title(fromFileName name: String) -> String {
        var base = (name as NSString).deletingPathExtension
        let bare = base.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if supportedExtensions.contains(bare.lowercased()) { base = "" } // a file named just ".m4a"
        let spaced = base.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let cleaned = TextTools.collapseWhitespace(spaced)
        return cleaned.isEmpty ? "Imported meeting" : TextTools.capitalizeFirst(cleaned)
    }
}
