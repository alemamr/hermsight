import AppKit

// Puts a line of text above each App Store screenshot: swift tools/captions.swift store/screenshots store/appstore
// The order here is the order in the store. The first three are what most people see.
// 9-lock is taken by hand: allow notifications in the simulator, lock it, then `xcrun simctl push` an approval.
// 0-take-control is too: in the sample data, open Today's browser card, Take control, tap the code field, type six digits.
let shots: [(file: String, text: String)] = [
    ("0-take-control", "Take over its browser\nfrom your phone"),
    ("1-live", "See every step your\nHermes agent takes"),
    ("9-lock", "Approve from\nthe Lock Screen"),
    ("8-privacy", "Nothing is collected.\nSee for yourself"),
    ("2-board", "A page that keeps\nitself up to date"),
    ("3-today", "See what needs you"),
    ("6-chat", "Start a task\nfrom anywhere"),
    ("4-manage", "Manage Hermes\nwithout a terminal"),
    ("5-brief", "A brief of what changed"),
]
let from = URL(fileURLWithPath: CommandLine.arguments[1]), to = URL(fileURLWithPath: CommandLine.arguments[2])
try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(
        srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}

var n = 0
for shot in shots {
    // A photo-like picture, such as the Lock Screen, is kept as a JPEG so it stays small.
    let kind = ["jpg", "png"].first {
        FileManager.default.fileExists(atPath: from.appendingPathComponent("\(shot.file).\($0)").path)
    }
    guard let kind, let picture = NSImage(contentsOf: from.appendingPathComponent("\(shot.file).\(kind)"))?
        .cgImage(forProposedRect: nil, context: nil, hints: nil)
    else { continue }  // the iPad set has no Lock Screen picture
    // Measured for the 6.9-inch iPhone and scaled to whatever was handed in, such as the 13-inch iPad.
    let w = Double(picture.width), h = Double(picture.height), k = w / 1320
    let c = CGContext(
        data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let field = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(0x12897F), rgb(0x07433F)] as CFArray,
        locations: [0, 1])!
    c.drawLinearGradient(field, start: CGPoint(x: 0, y: h), end: .zero, options: [])

    let serif = NSFont.systemFont(ofSize: 112 * k, weight: .semibold).fontDescriptor.withDesign(.serif)!
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineHeightMultiple = 0.95
    let line = NSAttributedString(
        string: shot.text,
        attributes: [
            .font: NSFont(descriptor: serif, size: 112 * k)!, .foregroundColor: NSColor.white, .paragraphStyle: style,
            .kern: -1.5 * k,
        ])
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    let size = line.boundingRect(with: CGSize(width: w - 160 * k, height: 600 * k), options: .usesLineFragmentOrigin).size
    let top = 150 * k, room = 400 * k
    line.draw(
        with: CGRect(x: 80 * k, y: h - top - (room + size.height) / 2, width: w - 160 * k, height: size.height),
        options: .usesLineFragmentOrigin)

    let width = 1060 * k, height = width * Double(picture.height) / Double(picture.width)
    let frame = CGRect(x: (w - width) / 2, y: h - top - room - 90 * k - height, width: width, height: height)
    c.setShadow(offset: CGSize(width: 0, height: -24 * k), blur: 80 * k, color: CGColor(gray: 0, alpha: 0.35))
    c.addPath(CGPath(roundedRect: frame, cornerWidth: 88 * k, cornerHeight: 88 * k, transform: nil))
    c.setFillColor(.white)
    c.fillPath()
    c.setShadow(offset: .zero, blur: 0, color: nil)
    c.addPath(CGPath(roundedRect: frame, cornerWidth: 88 * k, cornerHeight: 88 * k, transform: nil))
    c.clip()
    c.interpolationQuality = .high
    c.draw(picture, in: frame)
    let out = NSBitmapImageRep(cgImage: c.makeImage()!)
        .representation(using: kind == "png" ? .png : .jpeg, properties: [.compressionFactor: 0.9])!
    n += 1
    try out.write(to: to.appendingPathComponent("\(n)-\(shot.file.dropFirst(2)).\(kind)"))
}
