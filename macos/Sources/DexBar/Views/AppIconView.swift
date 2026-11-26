import AppKit
import DexBarCore
import SwiftUI

struct AppIconView: View {
    let app: PhoneApp
    let image: NSImage?
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                placeholderIcon
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
    }

    private var placeholderIcon: some View {
        let palette = Self.gradientColors(for: app.packageName)
        let letter = app.displayName.first.map(String.init)?.uppercased() ?? "A"

        return ZStack {
            LinearGradient(
                colors: palette,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(letter)
                .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    private static func gradientColors(for key: String) -> [Color] {
        let palettes: [[Color]] = [
            [Color(red: 0.24, green: 0.72, blue: 0.45), Color(red: 0.11, green: 0.56, blue: 0.34)],
            [Color(red: 0.27, green: 0.56, blue: 0.96), Color(red: 0.16, green: 0.40, blue: 0.85)],
            [Color(red: 0.96, green: 0.44, blue: 0.56), Color(red: 0.85, green: 0.28, blue: 0.44)],
            [Color(red: 0.96, green: 0.62, blue: 0.24), Color(red: 0.86, green: 0.44, blue: 0.14)],
            [Color(red: 0.58, green: 0.42, blue: 0.94), Color(red: 0.42, green: 0.26, blue: 0.82)],
            [Color(red: 0.20, green: 0.72, blue: 0.82), Color(red: 0.12, green: 0.54, blue: 0.68)]
        ]
        let hash = key.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palettes[abs(hash) % palettes.count]
    }
}
