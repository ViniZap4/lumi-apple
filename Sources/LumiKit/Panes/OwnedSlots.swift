import Foundation

/// Per-key slots that remember who filled them. A pane's structured view
/// registers its key handler (and the App retains its live session) under
/// the pane's leaf; when a view is swapped (Reading ⇄ Edit, another note)
/// the new view appears before the old one disappears, so the old view's
/// "clear" must not wipe what the new one registered. `set(nil, …)`
/// clears only a value the same owner put there.
public struct OwnedSlots<Key: Hashable, Value> {
    private var slots: [Key: (owner: String, value: Value)] = [:]

    public init() {}

    public subscript(key: Key) -> Value? { slots[key]?.value }

    public func owner(of key: Key) -> String? { slots[key]?.owner }

    /// Fill `key` for `owner` (any previous owner loses it), or, with nil,
    /// clear it when `owner` still holds it.
    public mutating func set(_ value: Value?, for key: Key, owner: String) {
        if let value {
            slots[key] = (owner, value)
        } else if slots[key]?.owner == owner {
            slots[key] = nil
        }
    }

    public mutating func removeAll() { slots.removeAll() }
}
