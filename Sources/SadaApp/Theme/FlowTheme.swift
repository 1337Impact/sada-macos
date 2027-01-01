import SwiftUI

enum FlowTheme {
    // Warm alabaster & crisp white palette
    static let canvas = Color(red: 0.965, green: 0.961, blue: 0.945)  // #F6F5F1
    static let surface = Color.white  // #FFFFFF
    static let warmCard = Color(red: 0.969, green: 0.965, blue: 0.949)  // #F7F6F2
    static let pillTrack = Color(red: 0.925, green: 0.918, blue: 0.894)  // #ECEAE4
    static let sidebarActive = Color(red: 0.922, green: 0.914, blue: 0.890)  // #EBE9E3
    static let border = Color(red: 0.910, green: 0.900, blue: 0.878)  // #E8E6E0
    static let divider = Color(red: 0.929, green: 0.922, blue: 0.902)  // #EDEBE6

    static let textPrimary = Color(red: 0.110, green: 0.106, blue: 0.098)  // #1C1B19
    static let textSecondary = Color(red: 0.427, green: 0.416, blue: 0.392)  // #6D6A64
    static let textMuted = Color(red: 0.588, green: 0.573, blue: 0.541)  // #96928A

    static let creditAccent = Color(red: 0.427, green: 0.329, blue: 0.808)  // #6D54CE
    static let creditTint = Color(red: 0.945, green: 0.929, blue: 0.996)  // #F1EDFE
    static let readyGreen = Color(red: 0.145, green: 0.588, blue: 0.380)  // #259661
    static let recordingRed = Color(red: 0.898, green: 0.282, blue: 0.302)  // #E5484D
    static let warningAmber = Color(red: 0.851, green: 0.467, blue: 0.024)  // #D97706
    static let darkButton = Color(red: 0.118, green: 0.114, blue: 0.106)  // #1E1D1B

    static func editorialMetricFont(size: CGFloat = 28) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }
}

/// Crisp 5-bar waveform brand icon matching the minimal equalizer mark.
struct FlowBrandIcon: View {
    var color: Color = FlowTheme.textPrimary
    var height: CGFloat = 15

    private let ratios: [CGFloat] = [0.55, 0.95, 0.45, 1.0, 0.65]

    var body: some View {
        HStack(alignment: .center, spacing: 2.2) {
            ForEach(0..<ratios.count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.2)
                    .fill(color)
                    .frame(width: 2.2, height: height * ratios[index])
            }
        }
        .frame(height: height)
    }
}

struct DarkPrimaryButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12.5 : 13, weight: .medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, compact ? 12 : 16)
            .padding(.vertical, compact ? 6 : 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(FlowTheme.darkButton.opacity(configuration.isPressed ? 0.82 : 1.0))
            )
    }
}

struct SubtleOutlineButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .foregroundStyle(FlowTheme.textPrimary)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 5.5 : 7.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? FlowTheme.pillTrack : FlowTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )
    }
}

struct KeycapBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(FlowTheme.textPrimary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(FlowTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 0.5, x: 0, y: 1)
            .fixedSize()
    }
}
