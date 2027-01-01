import SwiftUI

enum ProviderBrand {
    case gemini, openAI, groq
    case other(initial: String)

    init(providerName: String?, modelId: String) {
        let name = (providerName ?? "Google AI Studio").lowercased()
        let model = modelId.lowercased()
        if name.contains("google") || name.contains("gemini") || model.hasPrefix("gemini") {
            self = .gemini
        } else if name.contains("openai") || model.hasPrefix("gpt") || model == "whisper-1" {
            self = .openAI
        } else if name.contains("groq") {
            self = .groq
        } else {
            self = .other(initial: String((providerName ?? modelId).prefix(1)).uppercased())
        }
    }
}

struct ProviderMark: View {
    let brand: ProviderBrand

    var body: some View {
        switch brand {
        case .gemini:
            SparkleShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.26, green: 0.52, blue: 0.96),
                            Color(red: 0.57, green: 0.47, blue: 0.86),
                            Color(red: 0.82, green: 0.42, blue: 0.55),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
        case .openAI:
            monogram("O", fill: FlowTheme.textPrimary)
        case .groq:
            monogram("g", fill: Color(red: 0.96, green: 0.34, blue: 0.21))
        case .other(let initial):
            monogram(initial.isEmpty ? "•" : initial, fill: FlowTheme.textSecondary)
        }
    }

    private func monogram(_ letter: String, fill: Color) -> some View {
        GeometryReader { geo in
            Circle()
                .fill(fill)
                .overlay(
                    Text(letter)
                        .font(.system(size: geo.size.height * 0.62, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                )
        }
    }
}

/// Four-pointed sparkle with concave sides.
struct SparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        // Pull the control points slightly off-centre so the waist isn't needle-thin.
        let k = min(rect.width, rect.height) * 0.06
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.midY), control: CGPoint(x: c.x + k, y: c.y - k))
        p.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY), control: CGPoint(x: c.x + k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.midY), control: CGPoint(x: c.x - k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.minY), control: CGPoint(x: c.x - k, y: c.y - k))
        p.closeSubpath()
        return p
    }
}
