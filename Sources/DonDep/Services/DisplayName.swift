import Foundation

/// Makes file names safe to show. A name can hide what it is with invisible characters: a right-to-left override turns
/// "invoice\u{202E}fdp.exe" into "invoiceexe.pdf" on screen. Such characters are shown as a visible placeholder instead.
/// Only for display: removal always uses the real URL.
enum DisplayName {
    /// Stands in for each hidden character.
    static let placeholder: Character = "\u{FFFD}"

    static func sanitized(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        guard scalars.indices.contains(where: { isHidden(at: $0, in: scalars) }) else { return name }
        var result = String.UnicodeScalarView()
        for index in scalars.indices {
            if isHidden(at: index, in: scalars) {
                result.append(contentsOf: placeholder.unicodeScalars)
            } else {
                result.append(scalars[index])
            }
        }
        return String(result)
    }

    /// The last path component of `url`, made safe to show.
    static func of(_ url: URL) -> String { sanitized(url.lastPathComponent) }

    private static func isHidden(at index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        let scalar = scalars[index]
        switch scalar.value {
        case 0x200D:
            // A zero-width joiner between emoji draws one emoji (👨‍👩‍👧); anywhere else it only hides something.
            return !(index > 0 && index + 1 < scalars.count && joinsEmoji(before: scalars[index - 1]) && isEmoji(scalars[index + 1]))
        case 0x202A...0x202E, 0x2066...0x2069, // bidi embeddings, overrides and isolates
             0x200E, 0x200F, 0x061C, // bidi marks
             0x200B, 0x200C, 0xFEFF, 0x2060...0x2064: // zero-width and invisible characters
            return true
        default:
            // Control characters (C0, DEL and C1), including line breaks.
            return scalar.properties.generalCategory == .control
        }
    }

    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value > 0x7F && scalar.properties.isEmoji
    }

    /// An emoji, or what may end one: variation selector 16 or a skin tone.
    private static func joinsEmoji(before scalar: Unicode.Scalar) -> Bool {
        isEmoji(scalar) || scalar.value == 0xFE0F || scalar.properties.isEmojiModifier
    }
}
