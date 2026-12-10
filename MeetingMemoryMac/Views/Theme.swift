import MeetingMemoryKit
import SwiftUI

/// Shared colors and small styles.
enum Theme {
    static let accent = Color("AccentColor")
    static let record = Color(red: 0.93, green: 0.24, blue: 0.26)
    static let amber = Color(red: 0.98, green: 0.71, blue: 0.20)

    /// Distinct, readable speaker colors for both light and dark mode.
    static let speakerColors: [Color] = [
        Color(red: 0.36, green: 0.42, blue: 0.95),
        Color(red: 0.90, green: 0.45, blue: 0.20),
        Color(red: 0.18, green: 0.64, blue: 0.52),
        Color(red: 0.78, green: 0.30, blue: 0.62),
        Color(red: 0.55, green: 0.47, blue: 0.86),
        Color(red: 0.24, green: 0.60, blue: 0.84),
        Color(red: 0.70, green: 0.55, blue: 0.16),
        Color(red: 0.86, green: 0.31, blue: 0.36),
    ]

    static func speakerColor(_ index: Int) -> Color {
        speakerColors[((index % speakerColors.count) + speakerColors.count) % speakerColors.count]
    }
}

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

/// Small rounded label ("On-device", "Claude", "Sample").
struct Badge: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(tint)
        .background(tint.opacity(0.12), in: Capsule())
    }
}

/// Timestamp button that jumps the player to a moment.
struct TimestampButton: View {
    let time: TimeInterval
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(TimeFormat.clock(time))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help("Play from \(TimeFormat.clock(time))")
    }
}

/// Live input level as a row of bars.
struct LevelMeter: View {
    let level: Float
    var bars = 8
    var tint: Color = Theme.record

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<bars, id: \.self) { index in
                let threshold = Float(index) / Float(bars)
                Capsule()
                    .fill(level > threshold ? tint : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: 6 + CGFloat(index) * 1.6)
            }
        }
        .animation(.linear(duration: 0.08), value: level)
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }
}

extension Meeting {
    var dateLine: String {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
