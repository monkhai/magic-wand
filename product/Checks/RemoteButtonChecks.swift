import AppKit
import IOKit.hidsystem

/// Capture events in memory. Never control playback or send input to an app.
@main enum RemoteButtonChecks {
    static func main() {
        let point = CGPoint(x: 123, y: 234)
        var events = [CGEvent]()
        var now = ContinuousClock.now
        let receiver = MacInput(readCursor: { point }, clickTiming: { (now, .milliseconds(250)) },
                                post: { events.append($0) })

        func send(_ action: ControlMessage) {
            guard let data = ControlLink.encode(action), let decoded = ControlLink.decode(data),
                  decoded.isInput else { fatalError("Remote action failed to round-trip") }
            receiver.handle(decoded)
        }

        send(.click(secondary: false))
        now += .milliseconds(100)
        send(.click(secondary: false))
        precondition(events.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        precondition(events.allSatisfy { $0.location == point })
        precondition(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2])
        events.removeAll()
        now += .milliseconds(300)
        send(.click(secondary: false))
        precondition(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1])
        events.removeAll()
        send(.drag(true))
        send(.click(secondary: false))
        precondition(receiver.dragging && events.map(\.type) == [.leftMouseDown])
        receiver.release()
        precondition(!receiver.dragging && events.map(\.type) == [.leftMouseDown, .leftMouseUp])
        events.removeAll()
        send(.click(secondary: false))
        precondition(events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1])

        // A scroll stroke can cross the pad and reverse without any cursor or click event.
        events.removeAll()
        send(.scroll(0, -140))
        send(.scroll(0, 40))
        send(.scroll(-72, 0))
        precondition(events.count == 3 && events.allSatisfy { $0.type == .scrollWheel })
        precondition(events.map { $0.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) } == [-140, 40, 0])
        precondition(events.map { $0.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) } == [0, 0, -72])

        events.removeAll()
        send(.key(.back))
        precondition(events.map(\.type) == [.keyDown, .keyUp])
        precondition(events.allSatisfy {
            $0.flags == .maskCommand && $0.getIntegerValueField(.keyboardEventKeycode) == 33
        })

        for (key, code) in [(RemoteKey.delete, 51), (.enter, 36), (.tab, 48), (.escape, 53),
                            (.left, 123), (.right, 124), (.up, 126), (.down, 125)] {
            events.removeAll()
            send(.key(key))
            precondition(events.map(\.type) == [.keyDown, .keyUp])
            precondition(events.allSatisfy {
                $0.flags.isEmpty && $0.getIntegerValueField(.keyboardEventKeycode) == Int64(code)
            })
        }
        events.removeAll()
        for text in ["m", "m", "w", "אב", "👍"] { send(.text(text)) }
        let typed = events.filter { $0.type == .keyDown }.map { event in
            var length = 0
            var buffer = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length,
                                           unicodeString: &buffer)
            return String(decoding: buffer.prefix(length), as: UTF16.self)
        }.joined()
        precondition(typed == "mmwאב👍")

        events.removeAll()
        send(.key(.playPause))
        precondition(events.count == 2)
        for (event, phase) in zip(events, [NX_KEYDOWN, NX_KEYUP]) {
            guard let media = NSEvent(cgEvent: event), media.type == .systemDefined,
                  media.subtype.rawValue == NX_SUBTYPE_AUX_CONTROL_BUTTONS else {
                fatalError("Missing system media key event")
            }
            precondition(media.data1 >> 16 == NX_KEYTYPE_PLAY)
            precondition((media.data1 & 0xffff) == Int(phase) << 8)
        }
        print("Passed clicks, scroll direction, drag exclusion, release, navigation, live text, keyboard and media key checks.")
    }
}
