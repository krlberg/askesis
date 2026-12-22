// Askesis: small shared pieces: hex colours and the Settings-style account icons.

import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// An account's icon in the System Settings style: a white Apple symbol on a system-coloured rounded square.
struct PlatformTile: View {
    let platform: Platform
    var size: CGFloat = 24
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(platform.tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                if let symbol = platform.glyph {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.55, weight: .medium))
                        .foregroundStyle(.white)
                } else {
                    Text(platform.letter)
                        .font(.system(size: size * 0.55, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .accessibilityHidden(true)
    }
}

extension Platform {
    var tint: Color {
        switch key {
        case "proton": return .purple
        case "tuta", "gmail": return .red
        case "outlook", "linkedin": return .blue
        case "icloud": return .cyan
        case "discord": return .indigo
        case "instagram": return .pink
        case "tiktok", "x": return Color(nsColor: .systemGray)
        case "reddit": return .orange
        default: return .gray
        }
    }
    var glyph: String? {
        switch key {
        case "proton", "tuta", "gmail", "outlook": return "envelope.fill"
        case "icloud": return "icloud.fill"
        case "mail": return "at"
        case "discord": return "bubble.left.and.bubble.right.fill"
        case "instagram": return "camera.fill"
        case "linkedin": return "briefcase.fill"
        case "tiktok": return "music.note"
        case "reddit": return "arrowshape.up.fill"
        case "x": return "xmark"
        default: return nil
        }
    }
    var letter: String {
        switch key {
        case "tuta": return "T"
        case "gmail": return "G"
        case "outlook": return "O"
        default: return String(label.prefix(1)).uppercased()
        }
    }
}
