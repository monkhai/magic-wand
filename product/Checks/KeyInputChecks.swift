@main enum KeyInputChecks {
    static func main() {
        var messages = [ControlMessage]()
        func capture(_ message: ControlMessage) -> Bool {
            guard let payload = ControlLink.encode(message), let decoded = ControlLink.decode(payload)
            else { fatalError("Unencodable keyboard input") }
            messages.append(decoded)
            return true
        }

        KeyInput.forward("", send: capture)
        KeyInput.forward("\u{0}\u{7}\u{1b}", send: capture)
        precondition(messages.isEmpty)
        KeyInput.forward("אב\r\n\t🧑🏽‍💻\n\r", send: capture)
        guard messages.count == 6, case .text("אב") = messages[0], case .key(.enter) = messages[1],
              case .key(.tab) = messages[2], case .text("🧑🏽‍💻") = messages[3],
              case .key(.enter) = messages[4], case .key(.enter) = messages[5]
        else { fatalError("Unexpected text, tab or return") }

        messages.removeAll()
        let paste = String(repeating: "👨🏾‍🦯文\"\\/", count: 500) + "a" + String(repeating: "\u{301}", count: 3000)
        precondition(KeyInput.forward(paste, send: capture))
        let chunks = messages.map { message in
            guard case .text(let text) = message, !text.isEmpty else { fatalError("Unexpected empty or key input") }
            return text
        }
        precondition(chunks.count > 1 && chunks.joined().utf8.elementsEqual(paste.utf8))

        var calls = 0
        let delivered = KeyInput.forward("start\nfinish") { _ in
            calls += 1
            return calls != 2
        }
        precondition(!delivered && calls == 2)
        print("Passed live keyboard input, mixed line endings, Unicode paste and failed send checks.")
    }
}
