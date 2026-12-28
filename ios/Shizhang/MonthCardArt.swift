import SwiftUI
import CryptoKit

// Use the same converted category totals as the monthly report and amount button.
struct MonthCardShare: Equatable {
    let name: String
    let fraction: Decimal

    static func shares(in period: ReportPeriod) -> [Self] {
        // Net refunds still affect the card amount but have no area to draw.
        let positive = period.categories.compactMap { category -> (String, Decimal)? in
            let value = decimal(category.amount)
            return value > 0 ? (category.name, value) : nil
        }
        let total = positive.reduce(Decimal.zero) { $0 + $1.1 }
        guard total > 0 else { return [] }
        return positive.sorted { $0.0 < $1.0 }.map { Self(name: $0.0, fraction: $0.1 / total) }
    }
}

enum MonthCardPalette {
    static let colors: [String: Int] = [
        "Dining": 0xFFAE82, "Transport": 0x89C8FA, "Shopping": 0xB9A0F6, "Entertainment": 0xF69FC6,
        "Housing": 0x84E1C2, "Utilities": 0xFFE18A, "Travel": 0x80DAE7, "Medical": 0xF9A9A7,
        "Education": 0xA8B8FA, "Social": 0xEDACE8, "Financial Services": 0xA6D7CC, "Other": 0xC5D5EB,
        "Uncategorized": 0xDDCFBF, "Fee": 0xDAC3EC, "Groceries": 0xB5E39F, "Transportation": 0x99D8F2,
        "Rent": 0x9EDBC3, "Coffee": 0xE2B493, "Supermarket": 0xCCE599, "Takeout": 0xFFB6A2,
        "Coffee & Tea": 0xEAC595, "Daily Goods": 0x9AE0D6, "Clothing": 0xECACD6, "Beauty": 0xF9B6CB,
        "Electronics": 0x9EBAED, "Telecom": 0xB7CCFA, "Subscriptions": 0xCFA8EB, "Fitness": 0xA1E5AA,
        "Pets": 0xFFCB8D, "Childcare": 0xFCC1BA, "Insurance": 0xBBD6A6, "Car": 0x94CDCF,
        "Repairs": 0xDDCBA1, "Red Packet": 0xF69C96
    ]

    @MainActor static func color(for name: String, defaults: UserDefaults = .standard) -> Color {
        if let rgb = colors[name] {
            return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        }
        // Persist only the color slot and a digest, outside the ledger. A new
        // category or a change in rank must never recolor earlier categories.
        let key = "monthCard.pastels.v1"
        let digest = Data(SHA256.hash(data: Data(name.precomposedStringWithCanonicalMapping.utf8))).base64EncodedString()
        var slots = defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
        let slot = slots[digest] ?? slots.count
        if slots[digest] == nil {
            slots[digest] = slot
            defaults.set(slots, forKey: key)
        }
        // Golden-angle spacing keeps successive custom pastels distinct.
        let hue = (0.47 + Double(slot) * 0.61803398875).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: 0.32, brightness: 0.96)
    }
}

struct MonthCardWash: Hashable {
    let color: Color
    let weight: CGFloat
    let position: CGFloat

    @MainActor static func layout(_ shares: [MonthCardShare]) -> [Self] {
        // Reserve arc length in proportion to each radius. This separates
        // neighboring small categories without exaggerating their areas.
        let weights = shares.map { sqrt(CGFloat(truncating: NSDecimalNumber(decimal: $0.fraction))) }
        let length = weights.reduce(0, +)
        var offset: CGFloat = 0
        return zip(shares, weights).map { share, weight in
            let position = (offset + weight / 2) / length
            offset += weight
            return Self(color: MonthCardPalette.color(for: share.name), weight: weight, position: position)
        }.sorted { $0.weight > $1.weight }
    }
}

struct MonthCardSurface: View {
    let washes: [MonthCardWash]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        Color.white
            .overlay {
                Canvas { context, size in
                    guard !washes.isEmpty else { return }
                    context.scaleBy(x: size.width / 360, y: size.height / 180)
                    let bounds = Path(CGRect(x: 0, y: 0, width: 360, height: 180))
                    // Lay down broad washes first so they cannot hide small ones.
                    for wash in washes {
                        let t = wash.position
                        let weight = wash.weight
                        let center = CGPoint(x: 182 + 130 * sin(.pi * t) + 14 * t, y: 6 + 168 * t)
                        let ink = wash.color.opacity(0.30 + 0.70 * weight)
                        let bloom = Gradient(stops: [
                            .init(color: ink, location: 0),
                            .init(color: ink.opacity(0.9), location: 0.29),
                            .init(color: ink.opacity(0.42), location: 0.65),
                            .init(color: ink.opacity(0), location: 1)
                        ])
                        context.fill(bounds, with: .radialGradient(bloom, center: center,
                                                                   startRadius: 0, endRadius: 224 * weight))
                    }
                    // A feathered, curved margin leaves the text side white.
                    context.fill(bounds, with: .radialGradient(Gradient(colors: [.white, .white.opacity(0)]),
                        center: CGPoint(x: -40, y: 130), startRadius: 171, endRadius: 254))
                }
                .id(washes)
                .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: washes)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.black.opacity(0.045), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.09), radius: 8, y: 3)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
