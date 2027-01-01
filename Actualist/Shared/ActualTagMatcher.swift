/// Actual's `hasTags` and `hasAnyTag` tests on a note (packages/loot-core/src/shared/tags.ts
/// `extractTagsForFilter` and `makeTagAqlRegex`). Tags are case sensitive, a doubled `#` is no tag, and a
/// tag ends at white space, another `#` or the end.
struct ActualTagMatcher {
    /// The tags the filter names, with or without their `#`. None matches nothing.
    private let tags: Set<[UInt16]>
    private let requiresAll: Bool

    init(_ value: String, requiresAll: Bool) {
        tags = Set(value.utf16.split(whereSeparator: Self.endsTag).map { Array($0) })
        self.requiresAll = requiresAll
    }

    func matches(_ note: String) -> Bool {
        guard !tags.isEmpty else { return false }
        let found = Self.tags(in: Array(note.utf16)).intersection(tags)
        return requiresAll ? found.count == tags.count : !found.isEmpty
    }

    private static let hash = UInt16(UInt8(ascii: "#"))

    private static func tags(in note: [UInt16]) -> Set<[UInt16]> {
        var tags: Set<[UInt16]> = []
        for index in note.indices where note[index] == hash && (index == 0 || note[index - 1] != hash) {
            let tag = Array(note[(index + 1)...].prefix { !endsTag($0) })
            if !tag.isEmpty { tags.insert(tag) }
        }
        return tags
    }

    private static func endsTag(_ unit: UInt16) -> Bool { unit == hash || isWhiteSpace(unit) }

    /// JavaScript's `\s`.
    private static func isWhiteSpace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }
}
