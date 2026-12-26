import BinnacleUI
import StateKit
import SwiftUI

#if os(macOS)
/// A text view for an edit's draft. It's an `NSTextView`, because SwiftUI's `TextEditor` can't turn
/// off smart quotes and dashes, which change YAML's meaning.
public struct YAMLEditor: NSViewRepresentable {
    let model: WindowModel
    let edit: EditModel
    let isVisible: Bool

    public init(model: WindowModel, edit: EditModel, isVisible: Bool) {
        self.model = model
        self.edit = edit
        self.isVisible = isVisible
    }

    public func makeCoordinator() -> Coordinator { Coordinator(edit: edit) }

    public func makeNSView(context: Context) -> NSScrollView {
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        layout.addTextContainer(container)
        context.coordinator.highlighting.storage.addLayoutManager(layout)

        let text = YAMLTextView(frame: .zero, textContainer: container)
        text.cancel = { [model] in model.cancelEdit() }
        text.delegate = context.coordinator
        text.font = Self.font
        text.typingAttributes = [.font: Self.font, .foregroundColor: NSColor.textColor]
        text.textContainerInset = NSSize(width: Theme.pagePadding - container.lineFragmentPadding, height: Theme.pagePadding)
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticTextCompletionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isGrammarCheckingEnabled = false
        text.smartInsertDeleteEnabled = false
        text.inlinePredictionType = .no
        text.writingToolsBehavior = .none
        // Long lines scroll sideways instead of wrapping.
        text.isHorizontallyResizable = true
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        text.setAccessibilityLabel("YAML")

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = text
        return scroll
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? YAMLTextView else { return }
        context.coordinator.highlighting.use(context.environment.colorScheme, font: Self.font)
        // After a conflict, the model updates the version line in the draft, so the text view has to
        // load the new draft.
        if !text.string.utf8.elementsEqual(edit.draft.utf8) {
            let selection = text.selectedRange()
            text.string = edit.draft
            context.coordinator.undo.removeAllActions()
            text.setSelectedRange(NSRange(location: min(selection.location, (text.string as NSString).length), length: 0))
        }
        // When another tab is open, a key press must not change the hidden draft.
        text.isEditable = edit.isEditing && isVisible

        let wantsFocus = isVisible && (model.focusRequest == .detail || !context.coordinator.wasVisible)
        context.coordinator.wasVisible = isVisible
        if wantsFocus {
            // The view isn't in a window yet during its first update.
            Task {
                text.window?.makeFirstResponder(text)
                if model.focusRequest == .detail { model.focusRequest = nil }
            }
        }
        if context.coordinator.shownFailures != edit.failures {
            context.coordinator.shownFailures = edit.failures
            if let line = edit.problemLine { text.select(line: line) }
        }
    }

    private static var font: NSFont {
        .monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        let edit: EditModel
        let highlighting = YAMLHighlighting()
        var wasVisible = false
        var shownFailures = 0
        /// The editor's own undo manager. If it used the window's, ⌘Z on another tab would change
        /// the hidden draft.
        let undo = UndoManager()

        init(edit: EditModel) {
            self.edit = edit
        }

        public func undoManager(for view: NSTextView) -> UndoManager? { undo }

        public func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            edit.draft = text.string
            highlighting.textChanged()
        }
    }
}

/// Inserts spaces for Tab, cancels the edit on Esc, and handles ⌘⌫ and the find shortcuts before
/// the menus do.
private final class YAMLTextView: NSTextView {
    var cancel: () -> Void = {}

    /// YAML doesn't allow tabs for indentation.
    override func insertTab(_ sender: Any?) {
        insertText("  ", replacementRange: selectedRange())
    }

    override func cancelOperation(_ sender: Any?) { cancel() }

    /// AppKit sends a shortcut to the views before the menus, so the editor can handle ⌘⌫ and ⌘F
    /// here. In the menus, ⌘⌫ deletes the object and ⌘F focuses the filter.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (modifiers, event.charactersIgnoringModifiers) {
        case (.command, "\u{7F}"): deleteToBeginningOfLine(nil)
        case (.command, "f"): find(.showFindInterface)
        case (.command, "g"): find(.nextMatch)
        case ([.command, .shift], "g"), ([.command, .shift], "G"): find(.previousMatch)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    func select(line: Int) {
        let range = (string as NSString).range(ofLine: line)
        setSelectedRange(range)
        scrollRangeToVisible(range)
    }
}
#else
/// A text view for an edit's draft. It's a `UITextView`, because SwiftUI's `TextEditor` can't turn off
/// smart quotes and dashes, which change YAML's meaning.
public struct YAMLEditor: UIViewRepresentable {
    let edit: EditModel
    let isVisible: Bool

    public init(edit: EditModel, isVisible: Bool) {
        self.edit = edit
        self.isVisible = isVisible
    }

    public func makeCoordinator() -> Coordinator { Coordinator(edit: edit) }

    public func makeUIView(context: Context) -> UITextView {
        // Long lines wrap, because scrolling sideways is awkward on a phone.
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        layout.addTextContainer(container)
        context.coordinator.highlighting.storage.addLayoutManager(layout)

        let text = UITextView(frame: .zero, textContainer: container)
        text.delegate = context.coordinator
        text.font = Self.font
        text.typingAttributes = [.font: Self.font, .foregroundColor: UIColor.label]
        text.textContainerInset = UIEdgeInsets(top: Theme.pagePadding, left: Theme.pagePadding, bottom: Theme.pagePadding, right: Theme.pagePadding)
        text.backgroundColor = .clear
        text.smartQuotesType = .no
        text.smartDashesType = .no
        text.smartInsertDeleteType = .no
        text.autocorrectionType = .no
        text.autocapitalizationType = .none
        text.spellCheckingType = .no
        text.inlinePredictionType = .no
        text.writingToolsBehavior = .none
        text.isFindInteractionEnabled = true
        text.keyboardDismissMode = .interactive
        text.accessibilityLabel = "YAML"
        text.inputAccessoryView = Self.indentBar(for: text)
        return text
    }

    public func updateUIView(_ text: UITextView, context: Context) {
        context.coordinator.highlighting.use(context.environment.colorScheme, font: Self.font)
        // After a conflict, the model updates the version line in the draft, so the text view has to
        // load the new draft.
        if !text.text.utf8.elementsEqual(edit.draft.utf8) {
            let selection = text.selectedRange
            text.text = edit.draft
            text.undoManager?.removeAllActions()
            text.selectedRange = NSRange(location: min(selection.location, (text.text as NSString).length), length: 0)
        }
        // When another tab is open, a hardware keyboard must not change the hidden draft.
        text.isEditable = edit.isEditing && isVisible
        if context.coordinator.shownFailures != edit.failures {
            context.coordinator.shownFailures = edit.failures
            if let line = edit.problemLine {
                let range = (text.text as NSString).range(ofLine: line)
                text.becomeFirstResponder()
                text.selectedRange = range
                text.scrollRangeToVisible(range)
            }
        }
    }

    /// Creates a bar above the keyboard with an Indent button, because the on-screen keyboard has no
    /// Tab key. The button is on the right so that it's below the editor on an iPad, where the cards
    /// are on the left.
    private static func indentBar(for text: UITextView) -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        let indent = UIAction(title: "Indent", image: UIImage(systemName: "increase.indent")) { [weak text] _ in
            // While the server checks the draft, the text view isn't editable, but the bar can stay open.
            if let text, text.isEditable { text.insertText("  ") }
        }
        bar.items = [.flexibleSpace(), UIBarButtonItem(primaryAction: indent)]
        bar.sizeToFit()
        return bar
    }

    private static var font: UIFont {
        .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
    }

    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        let edit: EditModel
        let highlighting = YAMLHighlighting()
        var shownFailures = 0

        init(edit: EditModel) {
            self.edit = edit
        }

        public func textViewDidChange(_ text: UITextView) {
            edit.draft = text.text
            highlighting.textChanged()
        }

        public func textView(_ text: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool {
            switch replacementText {
            // YAML doesn't allow tabs for indentation, so a hardware keyboard's Tab key inserts spaces.
            case "\t": text.insertText("  ")
            // When the user types two spaces, iOS changes the first one to a period. `UITextView` can't
            // turn off that shortcut. iOS applies the shortcut only to typed spaces, so the app inserts
            // the second space itself.
            case " " where range.location > 0 && (text.text as NSString).character(at: range.location - 1) == 0x20: text.insertText(" ")
            default: return true
            }
            return false
        }
    }
}
#endif

extension NSString {
    /// Returns the range of a line. The first line is 1. If the text has fewer lines, returns the
    /// range of the last line.
    fileprivate func range(ofLine line: Int) -> NSRange {
        var start = 0
        for _ in 1..<max(line, 1) where start < length { start = NSMaxRange(lineRange(for: NSRange(location: start, length: 0))) }
        return lineRange(for: NSRange(location: min(start, length), length: 0))
    }
}
