import SwiftUI
import UIKit

/// A zero-sized first responder. The system keyboard participates in SwiftUI's
/// keyboard safe area while the trackpad and its controls remain interactive.
struct RemoteKeyboard: UIViewRepresentable {
    @Binding var isPresented: Bool
    let send: (ControlMessage) -> Bool

    func makeUIView(context: Context) -> Responder {
        let view = Responder()
        view.delegate = view
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        view.textColor = .clear
        view.tintColor = .clear
        view.isScrollEnabled = false
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.inlinePredictionType = .no
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.smartInsertDeleteType = .no
        view.inputAccessoryView = view.makeAccessory()
        return view
    }

    func updateUIView(_ view: Responder, context: Context) {
        view.send = send
        view.dismiss = { isPresented = false }
        view.setPresented(isPresented)
    }

    static func dismantleUIView(_ view: Responder, coordinator: ()) {
        view.setPresented(false)
        view.send = nil
        view.dismiss = nil
    }

    final class Responder: UITextView, UITextViewDelegate {
        var send: ((ControlMessage) -> Bool)?
        var dismiss: (() -> Void)?
        private var presented = false
        // A local undo must never replay text already delivered to the Mac.
        override var undoManager: UndoManager? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if presented, window != nil { becomeFirstResponder() }
        }

        func setPresented(_ show: Bool) {
            guard presented != show else { return }
            presented = show
            if show {
                if window != nil { becomeFirstResponder() }
            } else {
                resignFirstResponder()
                text = ""
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard presented else { return }
            presented = false
            text = ""
            dismiss?()
        }

        override func deleteBackward() {
            if markedTextRange != nil || !text.isEmpty {
                super.deleteBackward()
            } else if presented {
                _ = send?(.key(.delete))
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            forwardCommittedText()
        }

        override func unmarkText() {
            super.unmarkText()
            // Accepting an IME candidate can remove the mark without changing the text.
            forwardCommittedText()
        }

        private func forwardCommittedText() {
            guard presented, markedTextRange == nil, let committed = text, !committed.isEmpty,
                  let send else { return }
            text = ""
            KeyInput.forward(committed, send: send)
        }

        func makeAccessory() -> UIView {
            let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
            bar.autoresizingMask = .flexibleWidth
            let row = UIStackView()
            row.distribution = .fillEqually
            row.semanticContentAttribute = .forceLeftToRight
            row.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: bar.topAnchor),
                row.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
                row.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor)
            ])
            func button(_ symbol: String, _ label: String, _ key: RemoteKey? = nil) {
                let item = UIButton(type: .system)
                item.setImage(UIImage(systemName: symbol), for: .normal)
                item.accessibilityLabel = label
                item.tintColor = .label
                item.addAction(UIAction { [weak self] _ in
                    guard let self, self.presented else { return }
                    if let key {
                        _ = self.send?(.key(key))
                    } else {
                        self.dismiss?()
                    }
                }, for: .primaryActionTriggered)
                row.addArrangedSubview(item)
            }
            button("escape", "Escape", .escape)
            button("arrow.right.to.line", "Tab", .tab)
            button("arrow.left", "Left arrow", .left)
            button("arrow.up", "Up arrow", .up)
            button("arrow.down", "Down arrow", .down)
            button("arrow.right", "Right arrow", .right)
            button("keyboard.chevron.compact.down", "Hide keyboard")
            return bar
        }
    }
}
