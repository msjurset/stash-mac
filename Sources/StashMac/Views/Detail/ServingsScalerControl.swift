import SwiftUI

/// Interactive servings / multiplier scaler used in `RecipeCardView` and `CookingWizardView`.
/// When the recipe has a numeric yield (e.g. `"4 servings"`), lets the user step directly
/// by serving count (`-` / `+`). Otherwise steps through standard culinary multipliers
/// (`½×`, `1×`, `1½×`, `2×`, `3×`, `4×`).
struct ServingsScalerControl: View {
    let baseYield: String?
    @Binding var scaleFactor: Double
    var compact: Bool = false

    private static let multiplierSteps: [Double] = [0.5, 1.0, 1.5, 2.0, 3.0, 4.0]

    private var baseServings: Double? {
        RecipeScaler.parseBaseServings(from: baseYield)
    }

    private var isScaled: Bool {
        abs(scaleFactor - 1.0) >= 0.001
    }

    private var currentServings: Double? {
        guard let base = baseServings else { return nil }
        return max(0.5, base * scaleFactor)
    }

    private var displayLabel: String {
        if let scaledYield = RecipeScaler.scaleYield(baseYield, factor: scaleFactor), !scaledYield.isEmpty {
            return scaledYield
        }
        return "\(RecipeScaler.formatQuantity(scaleFactor))×"
    }

    private var multiplierBadgeText: String? {
        guard isScaled, baseServings != nil else { return nil }
        return "\(RecipeScaler.formatQuantity(scaleFactor))×"
    }

    private func decrement() {
        if let base = baseServings {
            let current = base * scaleFactor
            let step: Double = current <= 2.0 ? 0.5 : 1.0
            let next = max(0.5, (current - step).rounded(toStep: 0.5))
            scaleFactor = next / base
        } else {
            let prev = Self.multiplierSteps.last(where: { $0 < scaleFactor - 0.01 }) ?? Self.multiplierSteps.first!
            scaleFactor = prev
        }
    }

    private func increment() {
        if let base = baseServings {
            let current = base * scaleFactor
            let step: Double = current < 1.0 ? 0.5 : 1.0
            let next = min(base * 10.0, (current + step).rounded(toStep: 0.5))
            scaleFactor = next / base
        } else {
            let next = Self.multiplierSteps.first(where: { $0 > scaleFactor + 0.01 }) ?? Self.multiplierSteps.last!
            scaleFactor = next
        }
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            if !compact {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(baseServings != nil ? "SERVINGS" : "SCALE")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                    if let badge = multiplierBadgeText {
                        Text(badge)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                }
            }

            HStack(spacing: 0) {
                Button(action: decrement) {
                    Image(systemName: "minus")
                        .font(.system(size: compact ? 11 : 10, weight: .bold))
                        .frame(width: compact ? 26 : 24, height: compact ? 26 : 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(.primary)
                .help(baseServings != nil ? "Decrease servings" : "Decrease recipe scale")

                Divider()
                    .frame(height: 14)

                HStack(spacing: 4) {
                    Image(systemName: "person.2")
                        .font(.system(size: compact ? 11 : 10))
                        .foregroundStyle(isScaled ? .orange : .secondary)
                    Text(displayLabel)
                        .font(.system(size: compact ? 12 : 12, weight: .semibold))
                        .foregroundStyle(isScaled ? .orange : .primary)
                        .lineLimit(1)
                    if compact, let badge = multiplierBadgeText {
                        Text("(\(badge))")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 8)

                Divider()
                    .frame(height: 14)

                Button(action: increment) {
                    Image(systemName: "plus")
                        .font(.system(size: compact ? 11 : 10, weight: .bold))
                        .frame(width: compact ? 26 : 24, height: compact ? 26 : 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(.primary)
                .help(baseServings != nil ? "Increase servings" : "Increase recipe scale")
            }
            .background(
                Capsule()
                    .fill(isScaled ? Color.orange.opacity(0.12) : Color.primary.opacity(0.05))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isScaled ? Color.orange.opacity(0.45) : Color.primary.opacity(0.12), lineWidth: 1)
            )

            if isScaled {
                Button {
                    scaleFactor = 1.0
                } label: {
                    Text("Reset")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Reset to original servings")
            }
        }
    }
}

private extension Double {
    func rounded(toStep step: Double) -> Double {
        (self / step).rounded() * step
    }
}
