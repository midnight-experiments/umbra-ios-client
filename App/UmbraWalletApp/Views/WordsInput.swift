// Restore's field for the words, drawn by UIKit so that its own edit actions can be changed (spec 00105, E1): a paste,
// from the edit menu or the keyboard, pastes and then empties the pasteboard, as Restore's Paste button does; Copy and
// Cut in the shown field put the selected words on the pasteboard as the app copies a secret (`AppModel.copy`: on this
// device only, for two minutes). SwiftUI's `SecureField` and `TextEditor` give no hold on those actions.
//
// Hidden, the words are a secure text field (one line of dots, nothing to copy); shown, a text view. Each takes what
// SwiftUI's did: the words' font, the one-time code's content type for the secure field, no capitals, corrections or
// suggestions, the ASCII keyboard, a clear background, white text, and the identifier `mnemonic-field`. The text view
// keeps UIKit's insets, which the screen's height for the words is reckoned from.

import SwiftUI
import UIKit

struct WordsInput: UIViewRepresentable {
    @Binding var text: String
    /// Whether the field has the keyboard: set from here, and told back when a tap gives it or it is lost.
    @Binding var focused: Bool
    /// A secure text field (true) or a text view.
    let hidden: Bool
    let font: UIFont
    /// Copies the selected words as a secret.
    let copySecret: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        if hidden {
            let field = WordsSecureField()
            field.isSecureTextEntry = true
            field.textContentType = .oneTimeCode
            field.borderStyle = .none
            field.accessibilityLabel = "Mnemonic"
            field.delegate = context.coordinator
            field.addTarget(context.coordinator, action: #selector(Coordinator.fieldChanged(_:)), for: .editingChanged)
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.spellCheckingType = .no
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.keyboardType = .asciiCapable
            field.tintColor = .white
            field.accessibilityIdentifier = "mnemonic-field"
            return field
        }
        let editor = WordsTextView()
        editor.backgroundColor = .clear
        editor.delegate = context.coordinator
        editor.autocapitalizationType = .none
        editor.autocorrectionType = .no
        editor.spellCheckingType = .no
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.keyboardType = .asciiCapable
        editor.tintColor = .white
        editor.accessibilityIdentifier = "mnemonic-field"
        return editor
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
        if let field = view as? WordsSecureField {
            if field.text != text { field.text = text }
            field.font = font
            field.textColor = .white
        } else if let editor = view as? WordsTextView {
            if editor.text != text { editor.text = text }
            editor.font = font
            editor.textColor = .white
            editor.copySecret = copySecret
            editor.textChanged = { [weak coordinator = context.coordinator] in coordinator?.parent.text = $0 }
        }
        // The keyboard follows `focused`, on the next turn: the view may not be in a window yet.
        if focused != view.isFirstResponder {
            let wanted = focused
            DispatchQueue.main.async {
                if wanted, !view.isFirstResponder, view.window != nil { view.becomeFirstResponder() }
                if !wanted, view.isFirstResponder { view.resignFirstResponder() }
            }
        }
    }

    /// As wide and as high as the screen makes it: the words neither widen nor heighten it.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? font.lineHeight)
    }

    final class Coordinator: NSObject, UITextFieldDelegate, UITextViewDelegate {
        var parent: WordsInput

        init(_ parent: WordsInput) { self.parent = parent }

        @objc func fieldChanged(_ field: UITextField) { parent.text = field.text ?? "" }

        func textViewDidChange(_ view: UITextView) { parent.text = view.text }

        func textFieldDidBeginEditing(_ field: UITextField) { told(true) }
        func textFieldDidEndEditing(_ field: UITextField) { told(false) }
        func textViewDidBeginEditing(_ view: UITextView) { told(true) }
        func textViewDidEndEditing(_ view: UITextView) { told(false) }

        /// A tap gave the keyboard, or it was lost: told after the update under way.
        private func told(_ focused: Bool) {
            DispatchQueue.main.async { [self] in
                if parent.focused != focused { parent.focused = focused }
            }
        }
    }
}

/// A paste of the words into `view`: the pasteboard's text read in the paste's own action and put in place of what is
/// selected, then the pasteboard emptied, as Restore's Paste button does. (UIKit's own paste, with the pasteboard
/// emptied after it returned, left the field empty on iOS 26.3's simulator.) False when the pasteboard holds no text.
private func pasteWords(into view: UITextInput) -> Bool {
    guard let words = UIPasteboard.general.string, let range = view.selectedTextRange else { return false }
    view.replace(range, withText: words)
    UIPasteboard.general.items = []
    return true
}

/// The hidden field: its paste empties the pasteboard. iOS offers no copy or cut of a secure field.
final class WordsSecureField: UITextField {
    override func paste(_ sender: Any?) {
        if pasteWords(into: self) { sendActions(for: .editingChanged) }
    }

    /// No other way to paste: "Paste and Match Style" is not offered.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(UIResponderStandardEditActions.pasteAndMatchStyle(_:)) ? false : super.canPerformAction(action, withSender: sender)
    }
}

/// The shown field: its paste empties the pasteboard; Copy and Cut copy the selected words as a secret.
final class WordsTextView: UITextView {
    var copySecret: (String) -> Void = { _ in }
    /// The text after a paste or a cut, which UIKit does not tell the delegate when the app makes the change.
    var textChanged: (String) -> Void = { _ in }

    override func paste(_ sender: Any?) {
        if pasteWords(into: self) { textChanged(text) }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(UIResponderStandardEditActions.pasteAndMatchStyle(_:)) ? false : super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) {
        if let words = selectedWords { copySecret(words) }
    }

    override func cut(_ sender: Any?) {
        guard let range = selectedTextRange, let words = selectedWords else { return }
        copySecret(words)
        replace(range, withText: "")
        textChanged(text)
    }

    private var selectedWords: String? {
        guard let range = selectedTextRange, let words = text(in: range), !words.isEmpty else { return nil }
        return words
    }
}
