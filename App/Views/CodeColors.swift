import HermsightKit
import SwiftUI
import UIKit

/// Code in a reply, coloured by what each part is. Every colour keeps its contrast in light and dark.
enum CodeColors {
    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 120
        return c
    }()
    private final class Box {
        let v: AttributedString
        init(_ v: AttributedString) { self.v = v }
    }

    static func render(_ code: String, language: String) -> AttributedString {
        let key = "\(language)\u{0}\(code)" as NSString
        if let b = cache.object(forKey: key) { return b.v }
        var out = AttributedString()
        var at = code.startIndex
        for s in Highlight.spans(code, language: language) {
            if at < s.range.lowerBound { out += AttributedString(code[at..<s.range.lowerBound]) }
            var piece = AttributedString(code[s.range])
            piece.foregroundColor = color(s.tint)
            out += piece
            at = s.range.upperBound
        }
        if at < code.endIndex { out += AttributedString(code[at...]) }
        cache.setObject(Box(out), forKey: key)
        return out
    }

    private static func color(_ t: CodeTint) -> Color {
        switch t {
        case .keyword: pair(0xAD3DA4, 0xFF7AB2)
        case .string: pair(0xC41A16, 0xFF8170)
        case .comment: pair(0x5D6C79, 0x8E9BA7)
        case .number: pair(0x1C00CF, 0xD9C97C)
        case .type: pair(0x0B4F79, 0x6BDFFF)
        case .added: pair(0x1E7B34, 0x7EE08C)
        case .removed: pair(0xC41A16, 0xFF8170)
        case .section: pair(0x0B4F79, 0x6BDFFF)
        }
    }

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }

    private static func rgb(_ v: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255,
            alpha: 1)
    }
}
