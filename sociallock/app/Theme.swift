// Askesis: small shared pieces: hex colours and the drawing for each account.

import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// An account's drawing: a few pencil strokes that hint at what it is.
struct PlatformTile: View {
    let platform: Platform
    var size: CGFloat = 24
    var seed: UInt64 = 1
    var body: some View {
        if let icon = platform.icon, !icon.isEmpty {
            if icon.hasPrefix("mark:"), let mark = Mark(rawValue: String(icon.dropFirst(5))) {
                MarkView(mark: mark, size: size, colour: platform.pencil, seed: seed)
            } else {
                Text(icon)
                    .font(.system(size: size * 0.82))
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
            }
        } else if let mark = platform.mark {
            MarkView(mark: mark, size: size, colour: platform.pencil, seed: seed)
        } else {
            Text(platform.letter).font(.hand(size * 0.85)).frame(width: size, height: size)
                .background { Shade(colour: platform.pencil, seed: platform.key.seed).offset(x: size * 0.07, y: size * 0.07) }.accessibilityHidden(true)
        }
    }
}

extension Platform {
    var mark: Mark? {
        switch look ?? key {
        case "proton", "tuta", "gmail", "outlook": return .envelope
        case "icloud": return .cloud
        case "mail": return .at
        case "discord": return .chat
        case "instagram": return .camera
        case "linkedin": return .briefcase
        case "tiktok": return .note
        case "reddit": return .arrowUp
        case "x": return .cross
        default: return nil
        }
    }
    /// The coloured pencil its drawing is shaded with.
    var pencil: UInt32 {
        switch look ?? key {
        case "proton": return 0x8B6FD6
        case "tuta", "gmail": return 0xD0574B
        case "outlook", "linkedin": return 0x3F78BD
        case "icloud": return 0x5AA9D6
        case "discord": return 0x6A74D8
        case "instagram": return 0xD9598F
        case "tiktok": return 0x35AFAA
        case "reddit": return 0xE8732F
        case "x": return 0x8E8E94
        case "snapchat": return 0xF0C62B
        default: return Self.pencils[Int(key.utf8.reduce(UInt32(7)) { $0 &* 31 &+ UInt32($1) }) % Self.pencils.count]
        }
    }
    private static let pencils: [UInt32] = [0xE0A63A, 0x5AA9D6, 0xD9598F, 0x35AFAA, 0x8B6FD6, 0xE8732F]
    var letter: String { String(label.prefix(1)).uppercased() }
}
