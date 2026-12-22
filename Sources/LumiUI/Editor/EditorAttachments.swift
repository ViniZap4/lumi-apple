import SwiftUI
import LumiKit
#if canImport(AppKit)
import AppKit
import UniformTypeIdentifiers
#endif

/// The host's upload hook for pasted / dropped files: uploads `data` as
/// `name` into the book's `attachments/` and returns the book path, or nil
/// after reporting the failure itself (a toast with the reason).
public struct EditorAttachmentUploader: Sendable {
    public var upload: @Sendable @MainActor (_ name: String, _ data: Data) async -> String?
    public init(upload: @escaping @Sendable @MainActor (_ name: String, _ data: Data) async -> String?) {
        self.upload = upload
    }
}

public extension EnvironmentValues {
    @Entry var lumiAttachmentUploader: EditorAttachmentUploader? = nil
}

/// Where a pending upload's text goes once it lands: the offset at the
/// paste / drop plus the text just before it, so edits made meanwhile
/// (local typing, remote collaborators) do not misplace the insert.
struct UploadAnchor: Equatable {
    var offset: Int
    var before: String

    static let context = 24

    static func at(_ offset: Int, in text: NSString) -> UploadAnchor {
        let o = max(0, min(offset, text.length))
        let start = max(0, o - context)
        return UploadAnchor(offset: o, before: text.substring(with: NSRange(location: start, length: o - start)))
    }

    /// The offset now: unchanged when the context still sits right before
    /// it, else after the nearest occurrence of the context, else clamped.
    func resolve(in text: NSString) -> Int {
        let o = min(offset, text.length)
        let len = (before as NSString).length
        if len == 0 { return o }
        if o >= len, text.substring(with: NSRange(location: o - len, length: len)) == before { return o }
        var best: Int?
        var search = NSRange(location: 0, length: text.length)
        while true {
            let r = text.range(of: before, options: [], range: search)
            guard r.location != NSNotFound else { break }
            let end = NSMaxRange(r)
            if best == nil || abs(end - offset) < abs(best! - offset) { best = end }
            let next = r.location + 1
            guard next < text.length else { break }
            search = NSRange(location: next, length: text.length - next)
        }
        return best ?? o
    }
}

/// What a paste or a drop carries that we upload.
struct PendingAttachment {
    var name: String
    var data: Data
}

#if canImport(AppKit)
enum AttachmentPasteboard {
    /// Files (Finder copy / drag) and bare image data (a screenshot in
    /// the clipboard: `colado-YYYYMMDD-HHMMSS.png`). Empty → not ours.
    static func items(_ pb: NSPasteboard, now: Date = Date()) -> [PendingAttachment] {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.compactMap { url in
                guard AttachmentKind.isAllowed(url.lastPathComponent),
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return PendingAttachment(name: url.lastPathComponent, data: data)
            }
        }
        // Text wins over a rich-text image representation.
        if pb.string(forType: .string) != nil { return [] }
        if let png = pb.data(forType: .png) {
            return [PendingAttachment(name: AttachmentNaming.pastedName(now: now), data: png)]
        }
        if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return [PendingAttachment(name: AttachmentNaming.pastedName(now: now), data: png)]
        }
        return []
    }

    /// The pasteboard holds files of a type we do not accept.
    static func hasRejectedFiles(_ pb: NSPasteboard) -> [String] {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return [] }
        return urls.filter { !AttachmentKind.isAllowed($0.lastPathComponent) }.map(\.lastPathComponent)
    }
}

/// The inline "enviando…" chip shown at the insertion point while a file
/// uploads (a decoration: nothing enters the text until it lands).
final class UploadPlaceholderView: NSView {
    let label = NSTextField(labelWithString: "")
    var anchor: UploadAnchor

    init(name: String, anchor: UploadAnchor, color: NSColor) {
        self.anchor = anchor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = color.withAlphaComponent(0.10).cgColor
        layer?.borderColor = color.withAlphaComponent(0.25).cgColor
        layer?.borderWidth = 1
        label.stringValue = L("editor.upload.sending", name)
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = color
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
        setAccessibilityLabel(L("editor.upload.sending_a11y", name))
    }

    required init?(coder: NSCoder) { nil }

    func place(at rect: NSRect) {
        let size = label.fittingSize
        let w = min(size.width + 16, 320)
        frame = NSRect(x: rect.minX, y: rect.maxY + 2, width: w, height: size.height + 6)
        label.frame = NSRect(x: 8, y: 3, width: w - 16, height: size.height)
    }
}

extension VimAppKitTextView {
    /// A paste / drop with files or an image: upload, then ONE ranged
    /// insert of `![name](path)` per file at the anchor (one undo step each).
    /// False → not ours (the normal paste / drop runs).
    func handleAttachmentTransfer(_ pb: NSPasteboard, at offset: Int) -> Bool {
        guard let uploader = attachmentUploader, let controller, controller.isEditable else { return false }
        let rejected = AttachmentPasteboard.hasRejectedFiles(pb)
        let items = AttachmentPasteboard.items(pb)
        if items.isEmpty {
            guard !rejected.isEmpty else { return false }
            NSSound.beep()
            return true
        }
        let anchor = UploadAnchor.at(offset, in: string as NSString)
        for item in items {
            let chip = UploadPlaceholderView(name: item.name, anchor: anchor, color: insertionPointColor)
            addSubview(chip)
            uploadPlaceholders.append(chip)
            layoutUploadPlaceholders()
            Task { @MainActor [weak self, weak chip] in
                let path = await uploader.upload(item.name, item.data)
                guard let self else { return }
                if let chip {
                    chip.removeFromSuperview()
                    self.uploadPlaceholders.removeAll { $0 === chip }
                }
                guard let path, let controller = self.controller, controller.isEditable else { return }
                let at = anchor.resolve(in: self.string as NSString)
                let doc = self.string as NSString
                // Several files at one spot, or a word before: keep them apart.
                let last = at > 0 ? doc.substring(with: doc.rangeOfComposedCharacterSequence(at: at - 1)) : ""
                let gap = last.isEmpty || last == "(" || last.allSatisfy(\.isWhitespace) ? "" : " "
                let text = gap + LinkWriter.attachment(path, from: controller.state.fileName)
                controller.applyProgrammaticEdit(TextEdit(location: at, length: 0, replacement: text))
            }
        }
        return true
    }

    func layoutUploadPlaceholders() {
        for chip in uploadPlaceholders {
            let at = chip.anchor.resolve(in: string as NSString)
            guard let r = cellRect(for: NSRange(location: at, length: 0)) else { continue }
            chip.place(at: r)
        }
    }
}
#endif
