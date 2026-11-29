//
//  BarcodeTextField.swift
//  Scanner
//

import SwiftUI
import UIKit

// The home page's barcode box. A UITextField is used instead of a SwiftUI TextField because it can
// show a blinking cursor without bringing up the keyboard (an empty input view), which is how the
// box looks while the camera or the microphone is filling it in.
struct BarcodeTextField: UIViewRepresentable {
    enum Focus {
        // Not focused: no cursor, no keyboard
        case none
        // Focused with the on-screen keyboard, for typing
        case keyboard
        // Focused with a blinking cursor but no keyboard, while scanning or listening
        case cursor
    }

    let placeholder: String
    @Binding var text: String
    @Binding var focus: Focus
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.borderStyle = .roundedRect
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.returnKeyType = .done
        // Barcodes aren't words
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.autocapitalizationType = .none
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        // Fill the row next to the Submit button
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Tapping the box while only the cursor shows means the user wants to type
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        field.addGestureRecognizer(tap)

        context.coordinator.accessoryBar = makeDoneBar(coordinator: context.coordinator)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if field.text != text { field.text = text }

        // No keyboard while only the cursor should show; the Done bar only with the keyboard
        let wantedInput: UIView? = focus == .cursor ? coordinator.emptyInputView : nil
        let wantedAccessory: UIView? = focus == .keyboard ? coordinator.accessoryBar : nil
        if field.inputView !== wantedInput || field.inputAccessoryView !== wantedAccessory {
            field.inputView = wantedInput
            field.inputAccessoryView = wantedAccessory
            if field.isFirstResponder { field.reloadInputViews() }
        }

        switch focus {
        case .none:
            if field.isFirstResponder { field.resignFirstResponder() }
        case .keyboard, .cursor:
            if !field.isFirstResponder {
                // Not in a window yet on first appearance; try again once it is
                DispatchQueue.main.async {
                    if self.focus != .none, !field.isFirstResponder { field.becomeFirstResponder() }
                }
            }
        }
    }

    private func makeDoneBar(coordinator: Coordinator) -> UIToolbar {
        let bar = UIToolbar()
        bar.items = [
            UIBarButtonItem(systemItem: .flexibleSpace),
            UIBarButtonItem(title: String(localized: "Done"), style: .done,
                            target: coordinator, action: #selector(Coordinator.doneTapped))
        ]
        bar.sizeToFit()
        return bar
    }

    final class Coordinator: NSObject, UITextFieldDelegate, UIGestureRecognizerDelegate {
        var parent: BarcodeTextField
        let emptyInputView = UIView()
        var accessoryBar: UIView?

        init(_ parent: BarcodeTextField) { self.parent = parent }

        @objc func textChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        @objc func tapped() {
            if parent.focus != .keyboard { setFocus(.keyboard) }
        }

        @objc func doneTapped() {
            setFocus(.none)
        }

        func textFieldDidBeginEditing(_ field: UITextField) {
            // The user tapped the box while nothing was focused
            if parent.focus == .none { setFocus(.keyboard) }
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            // Focus was taken away by the system (another field, a sheet, ...)
            if parent.focus != .none { setFocus(.none) }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        // Changing SwiftUI state from inside a UIKit callback can land mid-update; defer it
        private func setFocus(_ focus: Focus) {
            DispatchQueue.main.async { self.parent.focus = focus }
        }
    }
}
