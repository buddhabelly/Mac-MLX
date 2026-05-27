// TODO: run swiftformat + swiftlint when available on PATH

import AppKit
import SwiftUI

struct ChatInputTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var isEnabled: Bool
    var font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)
    var minLines: Int = 1
    var maxLines: Int = 5
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PlaceholderTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.string = text
        textView.placeholderString = placeholder
        textView.onSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.handleSubmit()
        }
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = false
        textView.importsGraphics = false
        textView.textContainerInset = NSSize(width: 0, height: 3)
        textView.font = font
        textView.isEditable = isEnabled
        textView.isSelectable = isEnabled
        textView.textColor = isEnabled ? .textColor : .disabledControlTextColor
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]

        if let textContainer = textView.textContainer {
            textContainer.widthTracksTextView = true
            textContainer.containerSize = NSSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)
        }

        textView.setAccessibilityRole(.textArea)
        textView.setAccessibilityLabel(placeholder)

        let scrollView = IntrinsicSizingScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        scrollView.minLines = max(1, minLines)
        scrollView.maxLines = max(scrollView.minLines, maxLines)
        scrollView.baseFont = font

        context.coordinator.attach(textView: textView, scrollView: scrollView)

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self

        guard let scrollView = nsView as? IntrinsicSizingScrollView,
              let textView = scrollView.documentView as? PlaceholderTextView
        else {
            return
        }

        scrollView.minLines = max(1, minLines)
        scrollView.maxLines = max(scrollView.minLines, maxLines)
        scrollView.baseFont = font

        textView.onSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.handleSubmit()
        }
        textView.placeholderString = placeholder
        textView.font = font
        textView.isEditable = isEnabled
        textView.isSelectable = isEnabled
        textView.textColor = isEnabled ? .textColor : .disabledControlTextColor
        textView.setAccessibilityLabel(placeholder)

        if textView.string != text {
            textView.string = text
            scrollView.invalidateIntrinsicContentSize()
            textView.needsDisplay = true
        } else {
            scrollView.invalidateIntrinsicContentSize()
        }
    }
}

@MainActor
final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ChatInputTextView

    private weak var textView: NSTextView?
    private weak var scrollView: NSScrollView?
    // `nonisolated(unsafe)` so the token can be released from a
    // nonisolated `deinit`. Assignment / read after init only happens
    // on the main actor (in `attach`); deinit is the sole nonisolated
    // touchpoint and only removes the observer — safe.
    private nonisolated(unsafe) var textStorageObserver: NSObjectProtocol?

    init(parent: ChatInputTextView) {
        self.parent = parent
    }

    deinit {
        if let textStorageObserver {
            NotificationCenter.default.removeObserver(textStorageObserver)
        }
    }

    func attach(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        self.scrollView = scrollView

        if let textStorageObserver {
            NotificationCenter.default.removeObserver(textStorageObserver)
            self.textStorageObserver = nil
        }

        if let textStorage = textView.textStorage {
            textStorageObserver = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification,
                object: textStorage,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else {
                        return
                    }

                    self.scrollView?.invalidateIntrinsicContentSize()
                    self.textView?.needsDisplay = true
                }
            }
        }
    }

    func textDidChange(_ notification: Notification) {
        guard let textView else {
            return
        }

        let newText = textView.string
        if parent.text != newText {
            parent.text = newText
        }

        scrollView?.invalidateIntrinsicContentSize()
        textView.needsDisplay = true
    }

    func handleSubmit() {
        parent.onSubmit()
    }
}

final class IntrinsicSizingScrollView: NSScrollView {
    var minLines: Int = 1
    var maxLines: Int = 5
    var baseFont: NSFont = .systemFont(ofSize: NSFont.systemFontSize)

    override var intrinsicContentSize: NSSize {
        guard
            let textView = documentView as? NSTextView,
            let layoutManager = textView.layoutManager,
            let textContainer = textView.textContainer
        else {
            return super.intrinsicContentSize
        }

        layoutManager.ensureLayout(for: textContainer)
        let usedHeight = layoutManager.usedRect(for: textContainer).height
        let resolvedFont = textView.font ?? baseFont
        let lineHeight = layoutManager.defaultLineHeight(for: resolvedFont)

        let safeMinLines = max(1, minLines)
        let safeMaxLines = max(safeMinLines, maxLines)

        let minHeight = CGFloat(safeMinLines) * lineHeight
        let maxHeight = CGFloat(safeMaxLines) * lineHeight
        let clampedHeight = min(maxHeight, max(minHeight, usedHeight))

        return NSSize(width: NSView.noIntrinsicMetric, height: clampedHeight + 6)
    }
}

final class PlaceholderTextView: NSTextView {
    var placeholderString: String = ""
    var onSubmit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // IME composition guard: while the user is mid-composition
        // (kanji / hangul / pinyin), Return commits the candidate.
        // Don't intercept it as submit — defer to NSTextView's
        // native IME handling.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ignoredForSubmit: NSEvent.ModifierFlags = [.capsLock, .numericPad, .function]

        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }

        guard isReturnKeyEvent(event) else {
            super.keyDown(with: event)
            return
        }

        if flags.contains(.shift) || flags.contains(.option) {
            insertText("\n", replacementRange: selectedRange())
            needsDisplay = true
            return
        }

        if flags.subtracting(ignoredForSubmit).isEmpty {
            onSubmit?()
            return
        }

        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard string.isEmpty, window?.firstResponder !== self, !placeholderString.isEmpty else {
            return
        }

        let resolvedFont = font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.placeholderTextColor,
            .font: resolvedFont,
        ]

        let linePadding = textContainer?.lineFragmentPadding ?? 0
        let drawPoint = NSPoint(
            x: textContainerInset.width + linePadding,
            y: textContainerInset.height
        )
        placeholderString.draw(at: drawPoint, withAttributes: attributes)
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            needsDisplay = true
        }
        return didBecome
    }

    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            needsDisplay = true
        }
        return didResign
    }

    private func isReturnKeyEvent(_ event: NSEvent) -> Bool {
        if event.keyCode == 36 || event.keyCode == 76 {
            return true
        }

        guard let characters = event.charactersIgnoringModifiers, characters.count == 1 else {
            return false
        }

        return characters == "\r" || characters == "\n"
    }
}
