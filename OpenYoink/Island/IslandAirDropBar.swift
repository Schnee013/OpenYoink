import SwiftUI

struct IslandAirDropBar: View {
    @Environment(IslandAirDropCoordinator.self) private var coordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let blue = Color(red: 0.04, green: 0.52, blue: 1)
    private let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        let targeted = coordinator.isTargeted
        HStack(spacing: 10) {
            Image(systemName: "airplayaudio")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.cyan)
                .frame(width: 32, height: 32)
                .background(.cyan.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("AirDrop").font(.system(size: 13, weight: .semibold))
                Text("Drop to choose AirDrop recipient")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.64))
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: IslandGeometryResolver.airDropBarHeight)
        .background {
            if targeted {
                shape.fill(LinearGradient(colors: [.cyan.opacity(0.18), blue.opacity(0.24)],
                                          startPoint: .leading, endPoint: .trailing))
                    .shadow(color: .cyan.opacity(0.24), radius: 8)
            } else {
                shape.fill(blue.opacity(0.08))
            }
        }
        .overlay {
            shape.strokeBorder(.cyan.opacity(targeted ? 0.92 : 0.45),
                               style: StrokeStyle(lineWidth: targeted ? 1.5 : 1.2,
                                                  dash: targeted ? [] : [5, 4]))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: targeted)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            coordinator.frame = $0
        }
        .task { coordinator.prewarmIfNeeded() }
        .onDisappear {
            coordinator.frame = .zero
            coordinator.resetTarget()
        }
        .accessibilityElement(children: .combine)
    }
}
