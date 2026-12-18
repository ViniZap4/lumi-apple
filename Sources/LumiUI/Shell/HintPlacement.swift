import CoreGraphics

/// Where a hint label goes (SPEC-NAVEGACAO §3.6: a rounded chip that
/// never covers the target's text by more than one character).
public enum HintPlacement {
    /// The label's size for `text` (monospaced 10 pt, 4 pt padding).
    public static func size(_ text: String) -> CGSize {
        CGSize(width: 8 + 6.6 * CGFloat(max(1, text.count)), height: 15)
    }

    /// Tall blocks (cards, canvas nodes) take the label on their top-left
    /// corner, over the border and padding; inline targets beside them.
    public static func atCorner(_ frame: CGRect) -> Bool { frame.height >= 36 && frame.width >= 60 }

    /// The label's frame for a target, inside `bounds`:
    /// - a block: on its top-left corner, half above the border;
    /// - inline: in the gutter to its left, vertically centred;
    /// - no gutter (the target starts at the edge): just above its first
    ///   characters; at the top edge too: under them; nowhere else, over
    ///   at most one character.
    public static func frame(for target: CGRect, label: CGSize, in bounds: CGRect) -> CGRect {
        let gap: CGFloat = 3
        var r: CGRect
        if atCorner(target) {
            r = CGRect(x: target.minX - 4, y: target.minY - label.height / 2, width: label.width, height: label.height)
        } else if target.minX - gap - label.width >= bounds.minX + 1 {
            r = CGRect(x: target.minX - gap - label.width, y: target.midY - label.height / 2, width: label.width, height: label.height)
        } else if target.minY - label.height - 1 >= bounds.minY {
            r = CGRect(x: target.minX, y: target.minY - label.height - 1, width: label.width, height: label.height)
        } else if target.maxY + 1 + label.height <= bounds.maxY {
            r = CGRect(x: target.minX, y: target.maxY + 1, width: label.width, height: label.height)
        } else {
            // one character (≈ 7 pt) of overlap at most
            r = CGRect(x: target.minX + 7 - label.width, y: target.midY - label.height / 2, width: label.width, height: label.height)
        }
        r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
        r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
        return r
    }
}
