import Foundation
import AppKit
import SwiftUI

/// 稳定的配色方案：同一路径始终得到同一颜色，保证数据微变时视觉不跳。
enum ColorPalette {
    // 一套柔和但区分度高的调色板（参照常见 treemap 配色）
    private static let hex: [UInt32] = [
        0x2A9D8F, 0xE76F51, 0xE9C46A, 0x457B9D, 0xF4A261,
        0x8AB17D, 0x9B5DE5, 0x00BBF9, 0xF15BB5, 0x6C757D,
        0x5E60CE, 0x52B69A, 0xD9ED92, 0xB5651D, 0x7209B7,
        0x3A0CA3, 0x4CC9F0, 0xF72585, 0x90BE6D, 0xF94144
    ]

    static func colorIndex(for path: String) -> Int {
        var hash: UInt64 = 14695981039346656037
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return Int(hash % UInt64(hex.count))
    }

    static func nsColor(for index: Int) -> NSColor {
        let v = hex[index % hex.count]
        let r = CGFloat((v >> 16) & 0xFF) / 255
        let g = CGFloat((v >> 8) & 0xFF) / 255
        let b = CGFloat(v & 0xFF) / 255
        return NSColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    /// 根据深度做轻微明暗调整，让同一目录树有层次感
    static func nsColor(for index: Int, depth: Int) -> NSColor {
        let base = nsColor(for: index)
        let factor = 1.0 - min(CGFloat(depth) * 0.06, 0.36)
        guard let rgb = base.usingColorSpace(.deviceRGB) else { return base }
        return NSColor(red: rgb.redComponent * factor,
                      green: rgb.greenComponent * factor,
                      blue: rgb.blueComponent * factor,
                      alpha: 1.0)
    }

    static func swiftUIColor(for index: Int) -> Color {
        Color(nsColor: nsColor(for: index))
    }
}
