import SwiftUI

struct CelebrationOverlay: View {
    let milestone: Milestone
    let accentColor: Color
    @State private var appeared = false
    @State private var burst = false
    @State private var iconScale: CGFloat = 0.2
    @State private var ringScale1: CGFloat = 0.4
    @State private var ringScale2: CGFloat = 0.4
    @State private var ringOpacity: Double = 0.85
    @State private var opacity: Double = 0
    @State private var dismissed = false
    let onDismiss: () -> Void

    private struct ConfettiPiece: Identifiable {
        let id: Int
        let angle: Double
        let distance: CGFloat
        let size: CGFloat
        let isStar: Bool
        let rotation: Double
        let colorIndex: Int
    }

    private let confetti: [ConfettiPiece] = (0..<18).map { idx in
        let angle = (Double(idx) / 18.0) * 2.0 * .pi + (idx.isMultiple(of: 2) ? 0.08 : -0.08)
        let distance: CGFloat = idx.isMultiple(of: 3) ? 145 : (idx.isMultiple(of: 2) ? 115 : 92)
        let size: CGFloat = idx.isMultiple(of: 3) ? 11 : 8
        return ConfettiPiece(
            id: idx,
            angle: angle,
            distance: distance,
            size: size,
            isStar: idx.isMultiple(of: 3),
            rotation: Double(idx * 47),
            colorIndex: idx % 5
        )
    }

    private func confettiColor(_ index: Int) -> Color {
        switch index {
        case 0: return accentColor
        case 1: return .yellow
        case 2: return .orange
        case 3: return .pink
        default: return .cyan
        }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(appeared ? 0.16 : 0)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            ZStack {
                ForEach(confetti) { piece in
                    Group {
                        if piece.isStar {
                            Image(systemName: "sparkle")
                                .font(.system(size: piece.size, weight: .bold))
                                .foregroundStyle(confettiColor(piece.colorIndex))
                        } else {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(confettiColor(piece.colorIndex))
                                .frame(width: piece.size, height: piece.size * 0.55)
                        }
                    }
                    .rotationEffect(.degrees(burst ? piece.rotation + 160 : piece.rotation))
                    .offset(
                        x: burst ? cos(piece.angle) * piece.distance : 0,
                        y: burst ? sin(piece.angle) * piece.distance : 0
                    )
                    .scaleEffect(burst ? 1.0 : 0.2)
                    .opacity(burst ? 0.0 : (appeared ? 1.0 : 0.0))
                }
            }
            .allowsHitTesting(false)

            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .strokeBorder(accentColor.opacity(ringOpacity * 0.55), lineWidth: 3)
                        .frame(width: 96, height: 96)
                        .scaleEffect(ringScale1)

                    Circle()
                        .strokeBorder(accentColor.opacity(ringOpacity * 0.35), lineWidth: 2)
                        .frame(width: 96, height: 96)
                        .scaleEffect(ringScale2)

                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [accentColor.opacity(0.28), accentColor.opacity(0.08)],
                                center: .center,
                                startRadius: 6,
                                endRadius: 42
                            )
                        )
                        .frame(width: 82, height: 82)
                        .scaleEffect(iconScale)

                    Image(systemName: milestone.icon)
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(accentColor)
                        .scaleEffect(iconScale)
                }

                VStack(spacing: 6) {
                    Text("等级提升！")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accentColor)
                        .textCase(.uppercase)

                    Text(milestone.name)
                        .font(.title.weight(.bold))
                        .foregroundStyle(.primary)

                    Text("已输入 \(formatNumber(milestone.threshold)) 字符")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 12)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 34)
            .background {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .fill(Color(.systemBackground).opacity(0.68))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .strokeBorder(accentColor.opacity(0.32), lineWidth: 1.5)
                    )
                    .shadow(color: accentColor.opacity(0.22), radius: 24, y: 10)
                    .shadow(color: Color.black.opacity(0.12), radius: 12, y: 6)
            }
            .scaleEffect(appeared ? 1 : 0.82)
            .opacity(opacity)
        }
        .onAppear {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.68)) {
                appeared = true
                iconScale = 1
                opacity = 1
            }
            withAnimation(.easeOut(duration: 1.15).delay(0.05)) {
                burst = true
                ringScale1 = 1.65
                ringOpacity = 0
            }
            withAnimation(.easeOut(duration: 1.35).delay(0.18)) {
                ringScale2 = 2.0
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
                dismiss()
            }
        }
    }

    private func dismiss() {
        guard !dismissed else { return }
        dismissed = true
        withAnimation(.easeInOut(duration: 0.25)) {
            appeared = false
            opacity = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            onDismiss()
        }
    }

    private func formatNumber(_ n: Int) -> String {
        if n >= 10_000 {
            return String(format: "%.1f万", Double(n) / 10_000.0)
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}
