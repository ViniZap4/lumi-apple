import Foundation
import LumiKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Title / tags shown above the body, rendered into the same text flow.
public struct MarkdownHeader: Hashable, Sendable {
    public var title: String
    public var tags: [String]
    /// A host view that sits **under the title** (the quiet properties
    /// line or grid, SPEC-QUADRO-VIVO §11.1), by identity: right after
    /// the header's title; when the header has no title because the body
    /// opens with it, right after that first `# Title` block; else at the
    /// top of the body. The view itself is `MarkdownAccessory.view`.
    public var accessory: String?

    public init(title: String, tags: [String] = [], accessory: String? = nil) {
        self.title = title
        self.tags = tags
        self.accessory = accessory
    }

    /// Where the accessory goes for a document whose first block is
    /// `first` (nil: an empty document).
    func accessoryPlacement(first: MarkdownBlock?) -> MarkdownAccessoryPlacement {
        guard accessory != nil else { return .none }
        if !title.isEmpty { return .afterTitle }
        if case let .heading(level, _)? = first, level == 1 { return .afterFirstBlock }
        return .top
    }
}

/// Where a header's accessory renders (`MarkdownHeader.accessory`).
enum MarkdownAccessoryPlacement: Equatable {
    case none
    /// Inside the header, between the title and the tags / rule.
    case afterTitle
    /// Appended to the first block's fragment (the body's `# Title`).
    case afterFirstBlock
    /// At the end of the header (no title shown, no leading H1).
    case top
}

/// Process-wide LRU of rendered block fragments keyed by
/// `(block id, style)`. A hit is verified against the stored block value
/// so a hash collision can never surface the wrong text.
@MainActor
final class MarkdownFragmentCache {
    static let shared = MarkdownFragmentCache(capacity: 6_000)

    private struct Key: Hashable {
        let id: MarkdownBlockID
        let style: MarkdownRenderStyle
    }

    private struct Entry {
        let block: MarkdownBlock
        let fragment: NSAttributedString
        var tick: UInt64
    }

    private var entries: [Key: Entry] = [:]
    private var tick: UInt64 = 0
    let capacity: Int
    private(set) var hits = 0
    private(set) var misses = 0

    init(capacity: Int) {
        self.capacity = max(16, capacity)
    }

    func fragment(
        id: MarkdownBlockID,
        block: MarkdownBlock,
        style: MarkdownRenderStyle,
        build: () -> NSAttributedString
    ) -> NSAttributedString {
        tick &+= 1
        let key = Key(id: id, style: style)
        if var entry = entries[key], entry.block == block {
            entry.tick = tick
            entries[key] = entry
            hits += 1
            return entry.fragment
        }
        misses += 1
        let made = build()
        entries[key] = Entry(block: block, fragment: made, tick: tick)
        if entries.count > capacity { evictOldestHalf() }
        return made
    }

    func removeAll() {
        entries.removeAll()
        hits = 0
        misses = 0
    }

    var count: Int { entries.count }

    private func evictOldestHalf() {
        let sorted = entries.sorted { $0.value.tick < $1.value.tick }
        for (key, _) in sorted.prefix(entries.count / 2) {
            entries.removeValue(forKey: key)
        }
    }
}

/// Keeps a text storage in sync with a `MarkdownDocument`, re-rendering
/// only what changed.
///
/// The storage is a concatenation of *segments*: an optional header
/// followed by one fragment per top-level block. Each segment has a
/// stable id (`MarkdownBlockIdentity`), so an update is: diff old vs new
/// ids → keep the common prefix/suffix untouched in the storage → splice
/// in fragments for the middle (served from `MarkdownFragmentCache` when
/// the block was rendered before). A one-word edit in a 5k-line note
/// replaces one paragraph; a theme change rebuilds everything (the style
/// is part of every cache key).
@MainActor
final class MarkdownDocumentRenderer {
    struct Update {
        /// Range in the storage *before* the update to replace.
        let range: NSRange
        let replacement: NSAttributedString
        let rebuiltSegments: Int
        let reusedSegments: Int
        let isFullReload: Bool
    }

    private let cache: MarkdownFragmentCache
    private(set) var segmentIDs: [MarkdownBlockID] = []
    private(set) var segmentLengths: [Int] = []
    private(set) var style: MarkdownRenderStyle?
    private var header: MarkdownHeader?
    private var lastDocument: MarkdownDocument?

    init(cache: MarkdownFragmentCache = .shared) {
        self.cache = cache
    }

    private static func headerID(_ header: MarkdownHeader) -> MarkdownBlockID {
        MarkdownBlockID(contentHash: header.hashValue, occurrence: -1)
    }

    /// Computes the storage edit that turns the current state into
    /// `(header, document, style)`. Returns nil when nothing changed —
    /// the host's `update` path is then free, which is what breaks the
    /// old "every SwiftUI update re-sets the text" loop.
    func update(header newHeader: MarkdownHeader?, document: MarkdownDocument, style newStyle: MarkdownRenderStyle) -> Update? {
        // Fast path for the common SwiftUI re-update with identical
        // inputs: `Array ==` short-circuits on a shared buffer, so this
        // is O(1) when the host passes the same parsed document back.
        if newStyle == style, newHeader == header, let lastDocument, lastDocument == document {
            return nil
        }
        defer { lastDocument = document }
        let bareIDs = document.blockIDs
        var blockIDs = bareIDs
        let placement = newHeader?.accessoryPlacement(first: document.blocks.first) ?? .none
        // The first block carrying the accessory is a different segment
        // from the bare block (so a toggle re-renders it).
        if placement == .afterFirstBlock, let first = blockIDs.first, let acc = newHeader?.accessory {
            var h = Hasher()
            h.combine(first)
            h.combine(acc)
            blockIDs[0] = MarkdownBlockID(contentHash: h.finalize(), occurrence: -2)
        }
        // The header's segment names what it draws: with the accessory
        // placed after the first `# Title`, the header carries none. Its
        // id must say so, or a header rendered with the line (an empty
        // document before the first parse lands: `.top`) is kept when the
        // parse brings the H1, and the line shows twice, above and under
        // the title.
        let drawnHeader = newHeader.map { h -> MarkdownHeader in
            var drawn = h
            if placement != .afterTitle && placement != .top { drawn.accessory = nil }
            return drawn
        }
        let newIDs = (drawnHeader.map { [Self.headerID($0)] } ?? []) + blockIDs
        let headerOffset = newHeader == nil ? 0 : 1

        let styleChanged = newStyle != style
        var splice: MarkdownBlockIdentity.Splice
        if styleChanged || (newHeader == nil) != (header == nil) {
            splice = .init(prefix: 0, removed: 0..<segmentIDs.count, inserted: 0..<newIDs.count)
        } else {
            splice = MarkdownBlockIdentity.splice(from: segmentIDs, to: newIDs)
            if splice.isEmpty { return nil }
            // The first block renders without its top margin (CSS
            // `:first-child { margin-top: 0 }`): when the change reaches
            // the first block, the old first block (now further down)
            // must be rebuilt with its margin back.
            if splice.removed.lowerBound <= headerOffset, splice.removed.upperBound < segmentIDs.count,
               splice.inserted.upperBound < newIDs.count {
                splice = .init(prefix: splice.prefix,
                               removed: splice.removed.lowerBound..<(splice.removed.upperBound + 1),
                               inserted: splice.inserted.lowerBound..<(splice.inserted.upperBound + 1))
            }
        }

        let builder = MarkdownAttributedBuilder(style: newStyle)
        let replacement = NSMutableAttributedString()
        var newLengths: [Int] = []
        newLengths.reserveCapacity(splice.inserted.count)
        var rebuilt = 0
        var reused = 0
        for index in splice.inserted {
            let fragment: NSAttributedString
            if index < headerOffset, let drawnHeader {
                fragment = builder.header(title: drawnHeader.title, tags: drawnHeader.tags, accessory: drawnHeader.accessory)
                rebuilt += 1
            } else {
                let blockIndex = index - headerOffset
                let before = cache.misses
                // the cache keeps the bare block (its own id)
                let bareID = bareIDs[blockIndex]
                let cached = cache.fragment(id: bareID, block: document.blocks[blockIndex], style: newStyle) {
                    builder.fragment(for: document.blocks[blockIndex])
                }
                var made = blockIndex == 0 ? Self.withoutLeadingSpace(cached) : cached
                if blockIndex == 0, placement == .afterFirstBlock, let acc = newHeader?.accessory {
                    let joined = NSMutableAttributedString(attributedString: made)
                    joined.append(builder.accessoryParagraph(id: acc))
                    made = joined
                }
                fragment = made
                if cache.misses > before { rebuilt += 1 } else { reused += 1 }
            }
            replacement.append(fragment)
            newLengths.append(fragment.length)
        }

        let oldCount = segmentIDs.count
        let start = segmentLengths[..<splice.prefix].reduce(0, +)
        let removedLength = segmentLengths[splice.removed].reduce(0, +)

        segmentLengths.replaceSubrange(splice.removed, with: newLengths)
        segmentIDs = newIDs
        style = newStyle
        header = newHeader

        return Update(
            range: NSRange(location: start, length: removedLength),
            replacement: replacement,
            rebuiltSegments: rebuilt,
            reusedSegments: reused,
            isFullReload: splice.removed == 0..<oldCount && splice.inserted == 0..<newIDs.count
        )
    }

    /// `fragment` with its first paragraph's space-before removed.
    static func withoutLeadingSpace(_ fragment: NSAttributedString) -> NSAttributedString {
        guard fragment.length > 0,
              let ps = fragment.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
              ps.paragraphSpacingBefore > 0,
              let copy = ps.mutableCopy() as? NSMutableParagraphStyle else { return fragment }
        // Decorated blocks (callouts, quotes) keep their inner padding.
        if let decos = fragment.attribute(.lumiDecorations, at: 0, effectiveRange: nil) as? [MarkdownDecoration],
           decos.contains(where: { $0.kind != .pills && $0.kind != .headingRule }) { return fragment }
        copy.paragraphSpacingBefore = 0
        let out = NSMutableAttributedString(attributedString: fragment)
        let range = (out.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        out.addAttribute(.paragraphStyle, value: copy, range: range)
        return out
    }

    /// Total storage length the renderer believes it owns.
    var totalLength: Int { segmentLengths.reduce(0, +) }

    private var headerOffset: Int { header == nil ? 0 : 1 }

    /// Top-level block (document index) whose fragment holds `char`.
    func blockIndex(atCharacter char: Int) -> Int? {
        var start = 0
        for (i, len) in segmentLengths.enumerated() {
            if char < start + len { return i >= headerOffset ? i - headerOffset : nil }
            start += len
        }
        return nil
    }

    /// Storage offset where block `index`'s fragment starts.
    func characterOffset(ofBlock index: Int) -> Int? {
        let seg = index + headerOffset
        guard seg < segmentLengths.count else { return nil }
        return segmentLengths[..<seg].reduce(0, +)
    }

    /// Forget everything (next update is a full build).
    func reset() {
        segmentIDs = []
        segmentLengths = []
        style = nil
        header = nil
        lastDocument = nil
    }
}

extension NSAttributedString {
    /// Pasteboard text for `range`: attachment characters become their
    /// markdown source, line separators become newlines.
    func lumiCopyText(in range: NSRange) -> String {
        var out = ""
        enumerateAttribute(.lumiSourceText, in: range, options: []) { value, sub, _ in
            if let source = value as? String {
                out += source
            } else {
                out += (string as NSString).substring(with: sub)
            }
        }
        return out
            .replacingOccurrences(of: markdownLineSeparator, with: "\n")
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{00A0}\n", with: "\n")
    }
}
