import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What can come off the clipboard as an attachment, and how it is read.
enum Pasted {
    struct File {
        var data: Data, name: String, mime: String
    }

    /// Kinds that are attached, not typed.
    private static let kinds: [UTType] = [
        .image, .pdf, .movie, .audio, .archive, .spreadsheet, .presentation, .fileURL,
    ]

    /// A picture or a file. Words stay words, even when they bring a picture of themselves along.
    static func isAttachment(_ p: NSItemProvider) -> Bool {
        let types = p.registeredTypeIdentifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.conforms(to: .plainText) }) { return false }
        return types.contains { t in kinds.contains { t.conforms(to: $0) } }
    }

    static func load(_ p: NSItemProvider, number: Int) async -> File? {
        let types = p.registeredTypeIdentifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.conforms(to: .image) }) {
            // A picture in a format files use is read as it is. One an app put there as its own kind of object, the
            // way a screenshot or a drawing often arrives, is asked for as a picture and written out.
            let known: [UTType] = [.png, .jpeg, .heic, .heif, .gif, .tiff, .webP, .bmp]
            var d: Data?
            if let kind = known.first(where: types.contains) {
                d = await withCheckedContinuation { c in read(p, kind.identifier, into: c) }
            }
            if d == nil { d = await withCheckedContinuation { c in picture(p, into: c) } }
            guard let d, let small = await Images.prepare(d) else { return nil }
            return File(data: small, name: "Pasted \(number).jpg", mime: "image/jpeg")
        }
        // A copied file says what it is as well as where it is; what it is can be read directly.
        if let content = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) }) {
            guard let d = await withCheckedContinuation({ c in read(p, content.identifier, into: c) }) else {
                return nil
            }
            let ext = content.preferredFilenameExtension.map { "." + $0 } ?? ""
            let base = p.suggestedName ?? "Pasted \(number)"
            return File(
                data: d, name: base.hasSuffix(ext) ? base : base + ext,
                mime: content.preferredMIMEType ?? "application/octet-stream")
        }
        guard let u = await withCheckedContinuation({ c in locate(p, into: c) }) else { return nil }
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: u) else { return nil }
        return File(
            data: d, name: u.lastPathComponent,
            mime: UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
    }

    // The system answers these on its own threads, so they belong to no actor.
    nonisolated private static func read(_ p: NSItemProvider, _ type: String, into c: CheckedContinuation<Data?, Never>)
    {
        _ = p.loadDataRepresentation(forTypeIdentifier: type) { d, _ in c.resume(returning: d) }
    }

    nonisolated private static func picture(_ p: NSItemProvider, into c: CheckedContinuation<Data?, Never>) {
        guard p.canLoadObject(ofClass: UIImage.self) else { return c.resume(returning: nil) }
        _ = p.loadObject(ofClass: UIImage.self) { o, _ in c.resume(returning: (o as? UIImage)?.pngData()) }
    }

    nonisolated private static func locate(_ p: NSItemProvider, into c: CheckedContinuation<URL?, Never>) {
        _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u?.isFileURL == true ? u : nil) }
    }
}

extension Pasted {
    /// Whether the clipboard holds something to attach. Looking at what kinds of thing are there asks nobody's leave;
    /// only reading them does.
    static var onClipboard: Bool { UIPasteboard.general.itemProviders.contains(where: isAttachment) }
}

/// Lets the message box take pictures and files from the clipboard, through the same Paste the keyboard and the
/// touch-and-hold menu offer for words. The box is the system's own text view, which offers Paste only for words. So
/// the one view behind the box is given two answers of its own: yes, Paste applies when a picture or a file is
/// waiting, and what to do with it. Everything else it does stays as the system made it.
struct PasteCatcher: UIViewRepresentable {
    let take: ([NSItemProvider]) -> Void

    func makeCoordinator() -> Taker { Taker(take) }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isUserInteractionEnabled = false
        v.taker = context.coordinator
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {
        context.coordinator.take = take
        v.hook()
    }

    final class Taker: NSObject {
        var take: ([NSItemProvider]) -> Void
        init(_ take: @escaping ([NSItemProvider]) -> Void) { self.take = take }
    }

    final class Probe: UIView {
        weak var taker: Taker?
        private weak var hooked: UITextView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            hook()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            hook()
        }

        /// Finds the text view this sits behind: the nearest one, looking outwards a level at a time.
        func hook() {
            guard let taker, window != nil else { return }
            if let hooked, hooked.window != nil { return }
            var around = superview
            var box: UITextView?
            while let a = around, box == nil {
                box = Self.textView(in: a)
                around = a.superview
            }
            guard let box else { return }
            PasteCatcher.teach(box, taker)
            hooked = box
        }

        private static func textView(in v: UIView) -> UITextView? {
            if let t = v as? UITextView { return t }
            for s in v.subviews {
                if let t = textView(in: s) { return t }
            }
            return nil
        }
    }

    private static let prefix = "HermsightPasting_"
    nonisolated(unsafe) private static var takerKey: UInt8 = 0

    /// Makes this one view an instance of a class made for it, one step below its own, that answers the two questions.
    static func teach(_ box: UITextView, _ taker: Taker) {
        objc_setAssociatedObject(box, &takerKey, taker, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        guard let base = object_getClass(box) else { return }
        let baseName = NSStringFromClass(base)
        if baseName.hasPrefix(prefix) { return }
        let name = prefix + baseName.replacingOccurrences(of: ".", with: "_")
        if let made = NSClassFromString(name) {
            object_setClass(box, made)
            return
        }
        let can = #selector(UIResponder.canPerformAction(_:withSender:))
        let paste = #selector(UIResponderStandardEditActions.paste(_:))
        guard let made = objc_allocateClassPair(base, name, 0), let canMethod = class_getInstanceMethod(base, can),
            let pasteMethod = class_getInstanceMethod(base, paste)
        else { return }
        typealias Can = @convention(c) (AnyObject, Selector, Selector, AnyObject?) -> Bool
        typealias Paste = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let before = (
            can: unsafeBitCast(method_getImplementation(canMethod), to: Can.self),
            paste: unsafeBitCast(method_getImplementation(pasteMethod), to: Paste.self)
        )
        let answer: @convention(block) (AnyObject, Selector, AnyObject?) -> Bool = { me, action, sender in
            if action == paste, Pasted.onClipboard { return true }
            return before.can(me, can, action, sender)
        }
        let act: @convention(block) (AnyObject, AnyObject?) -> Void = { me, sender in
            if Pasted.onClipboard, let t = objc_getAssociatedObject(me, &takerKey) as? Taker {
                return t.take(UIPasteboard.general.itemProviders)
            }
            before.paste(me, paste, sender)
        }
        class_addMethod(made, can, imp_implementationWithBlock(answer), method_getTypeEncoding(canMethod))
        class_addMethod(made, paste, imp_implementationWithBlock(act), method_getTypeEncoding(pasteMethod))
        objc_registerClassPair(made)
        object_setClass(box, made)
    }
}
