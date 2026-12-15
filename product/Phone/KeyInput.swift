/// Forward committed typing or a paste in order, without keeping a local draft.
enum KeyInput {
    @discardableResult
    static func forward(_ text: String, send: (ControlMessage) -> Bool) -> Bool {
        // Leave room for JSON escaping and the numbered input envelope.
        let limit = 512
        var chunk = ""
        func flush() -> Bool {
            guard !chunk.isEmpty else { return true }
            defer { chunk = "" }
            return send(.text(chunk))
        }

        for character in text {
            // Swift treats CRLF as one Character.
            if character.isNewline || character == "\t" {
                guard flush(), send(.key(character == "\t" ? .tab : .enter)) else { return false }
                continue
            }
            if chunk.utf8.count + character.utf8.count > limit, !flush() { return false }
            // A single grapheme can itself contain arbitrarily many combining marks.
            for scalar in character.unicodeScalars where scalar.properties.generalCategory != .control {
                if chunk.utf8.count + scalar.utf8.count > limit, !flush() { return false }
                chunk.unicodeScalars.append(scalar)
            }
        }
        return flush()
    }
}
