//
//  IOSComposerTextView.swift
//  AssistantUI
//
//  Native UIKit multiline composer editor for iOS & iPadOS:
//  - Synchronizes SwiftUI focus state strictly with real UIKit first-responder
//    callbacks (`textViewDidBeginEditing` / `textViewDidEndEditing`) so the
//    software keyboard and focus UI never fall out of sync during iOS 26/27
//    `.tabViewBottomAccessory` and `.safeAreaInset` transitions.
//  - Triggers `becomeFirstResponder()` reliably inside `didMoveToWindow()` when
//    `autoFocusOnAppear` is requested, with generation-guarded retries while
//    UIKit finishes tab-bar / safe-area transitions.
//  - Owns its own inner edge insets so the entire upper composer area is a
//    direct UIKit touch target with native cursor, selection, and paste menus.
//  - Auto-sizes smoothly from 1 line up to `maxLines` via `sizeThatFits`,
//    supports hardware `⌘ + Return` submit, and routes pasted images / oversized
//    text into composer attachments.
//

#if os(iOS)
    import AssistantKit
    import SwiftUI
    import UIKit
    import UniformTypeIdentifiers

    @MainActor
    final class IOSComposerEditorController {
        private weak var textView: IOSComposerUITextView?

        func attach(textView: IOSComposerUITextView) {
            self.textView = textView
        }

        var hasLiveNonWhitespaceText: Bool {
            guard let text = textView?.text else { return false }
            return !text.allSatisfy(\.isWhitespace)
        }

        func focus() {
            textView?.requestFocusWhenReady()
        }

        func dismissKeyboard() {
            textView?.cancelPendingFocusAndResign()
        }

        func commitAndReadText() -> String? {
            guard let textView else { return nil }
            textView.unmarkText()
            return textView.text
        }

        func clearText() {
            guard let textView else { return }
            textView.unmarkText()
            textView.text = ""
            textView.lastMeasuredHeight = 0
            textView.updatePlaceholderVisibility()
            textView.invalidateIntrinsicContentSize()
        }
    }

    final class IOSComposerUITextView: UITextView {
        let placeholderLabel = UILabel()
        var pendingAutoFocus = false
        var pasteLargeTextAsAttachment = true
        var largeTextPasteThreshold = 2000
        var onPasteImageData: ((Data) -> Void)?
        var onPasteLargeText: ((String) -> Void)?
        var onCommandReturn: (() -> Void)?

        private var focusAttemptGeneration = 0
        var lastMeasuredHeight: CGFloat = 0
        private var placeholderLeadingConstraint: NSLayoutConstraint?
        private var placeholderTrailingConstraint: NSLayoutConstraint?
        private var placeholderTopConstraint: NSLayoutConstraint?

        private static let cachedKeyCommands: [UIKeyCommand] = {
            let submit = UIKeyCommand(
                input: "\r",
                modifierFlags: .command,
                action: #selector(handleCommandReturn)
            )
            submit.wantsPriorityOverSystemBehavior = true
            return [submit]
        }()

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
            configure()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func configure() {
            backgroundColor = .clear
            isOpaque = false
            isEditable = true
            isSelectable = true
            isUserInteractionEnabled = true
            textContainerInset = UIEdgeInsets(top: 12, left: 14, bottom: 4, right: 14)
            textContainer.lineFragmentPadding = 0
            isScrollEnabled = true
            alwaysBounceVertical = false
            showsHorizontalScrollIndicator = false
            adjustsFontForContentSizeCategory = true
            keyboardDismissMode = .interactive

            placeholderLabel.textColor = .placeholderText
            placeholderLabel.numberOfLines = 1
            placeholderLabel.lineBreakMode = .byTruncatingTail
            placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
            placeholderLabel.isUserInteractionEnabled = false
            addSubview(placeholderLabel)

            let leading = placeholderLabel.leadingAnchor.constraint(
                equalTo: frameLayoutGuide.leadingAnchor,
                constant: textContainerInset.left
            )
            let trailing = placeholderLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: frameLayoutGuide.trailingAnchor,
                constant: -textContainerInset.right
            )
            let top = placeholderLabel.topAnchor.constraint(
                equalTo: frameLayoutGuide.topAnchor,
                constant: textContainerInset.top
            )
            placeholderLeadingConstraint = leading
            placeholderTrailingConstraint = trailing
            placeholderTopConstraint = top
            NSLayoutConstraint.activate([leading, trailing, top])
        }

        func applyContentInsets(_ insets: UIEdgeInsets) {
            guard textContainerInset != insets else { return }
            textContainerInset = insets
            placeholderLeadingConstraint?.constant = insets.left
            placeholderTrailingConstraint?.constant = -insets.right
            placeholderTopConstraint?.constant = insets.top
            lastMeasuredHeight = 0
            invalidateIntrinsicContentSize()
        }

        func updatePlaceholderVisibility() {
            let shouldHide = !(text ?? "").isEmpty || markedTextRange != nil
            if placeholderLabel.isHidden != shouldHide {
                placeholderLabel.isHidden = shouldHide
            }
        }

        func measuredHeight(forWidth width: CGFloat, maxLines: Int) -> CGFloat {
            let lineHeight = font?.lineHeight ?? 20
            let insets = textContainerInset
            let minHeight = ceil(lineHeight + insets.top + insets.bottom)
            let maxHeight = ceil(lineHeight * CGFloat(max(1, maxLines)) + insets.top + insets.bottom)
            let fitting = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            return min(maxHeight, max(minHeight, ceil(fitting)))
        }

        func invalidateHeightIfNeeded(maxLines: Int) {
            guard bounds.width > 1 else {
                invalidateIntrinsicContentSize()
                return
            }
            let next = measuredHeight(forWidth: bounds.width, maxLines: maxLines)
            if abs(next - lastMeasuredHeight) > 0.5 {
                lastMeasuredHeight = next
                invalidateIntrinsicContentSize()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let needsIndicator = contentSize.height > bounds.height + 1
            if showsVerticalScrollIndicator != needsIndicator {
                showsVerticalScrollIndicator = needsIndicator
            }
        }

        func requestFocusWhenReady() {
            focusAttemptGeneration &+= 1
            let generation = focusAttemptGeneration
            if window == nil {
                pendingAutoFocus = true
                return
            }
            pendingAutoFocus = false
            DispatchQueue.main.async { [weak self] in
                self?.attemptBecomeFirstResponder(generation: generation, retryCount: 4)
            }
        }

        func cancelPendingFocusAndResign() {
            focusAttemptGeneration &+= 1
            pendingAutoFocus = false
            if isFirstResponder {
                resignFirstResponder()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, pendingAutoFocus else { return }
            pendingAutoFocus = false
            focusAttemptGeneration &+= 1
            let generation = focusAttemptGeneration
            DispatchQueue.main.async { [weak self] in
                self?.attemptBecomeFirstResponder(generation: generation, retryCount: 4)
            }
        }

        private func attemptBecomeFirstResponder(generation: Int, retryCount: Int) {
            guard generation == focusAttemptGeneration, window != nil, !isFirstResponder else { return }
            if becomeFirstResponder() {
                return
            }
            guard retryCount > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in
                self?.attemptBecomeFirstResponder(generation: generation, retryCount: retryCount - 1)
            }
        }

        override var keyCommands: [UIKeyCommand]? {
            Self.cachedKeyCommands
        }

        @objc private func handleCommandReturn() {
            onCommandReturn?()
        }

        override func paste(_ sender: Any?) {
            let pb = UIPasteboard.general
            if !pb.hasStrings, pb.hasImages {
                let preferredTypes = [
                    UTType.png.identifier,
                    UTType.jpeg.identifier,
                    UTType.heic.identifier,
                    UTType.webP.identifier,
                    UTType.gif.identifier,
                    UTType.image.identifier,
                ]
                for typeID in preferredTypes {
                    if let raw = pb.data(forPasteboardType: typeID), !raw.isEmpty {
                        onPasteImageData?(raw)
                        return
                    }
                }
                if let image = pb.image, let cgImage = image.cgImage {
                    Task { @MainActor [weak self] in
                        let data = await Task.detached(priority: .userInitiated) {
                            AssistantImageProcessor.process(cgImage: cgImage)?.data
                        }.value
                        guard let data else { return }
                        self?.onPasteImageData?(data)
                    }
                    return
                }
            }
            if pasteLargeTextAsAttachment,
               let pasted = pb.string,
               pasted.count >= largeTextPasteThreshold
            {
                onPasteLargeText?(pasted)
                return
            }
            super.paste(sender)
        }
    }

    struct IOSComposerTextView: UIViewRepresentable {
        @Binding var text: String
        let placeholder: String
        let compact: Bool
        let hasAttachments: Bool
        let maxLines: Int
        let accentColor: Color
        let focusRequestToken: Int
        let autoFocusOnAppear: Bool
        let pasteLargeTextAsAttachment: Bool
        let largeTextPasteThreshold: Int
        let controller: IOSComposerEditorController
        let onFocusChanged: (Bool) -> Void
        let onPasteImageData: (Data) -> Void
        let onPasteLargeText: (String) -> Void
        let onSubmit: () -> Void

        private var desiredInsets: UIEdgeInsets {
            let horizontal: CGFloat = compact ? 11 : 14
            let top: CGFloat = hasAttachments ? (compact ? 4 : 6) : (compact ? 10 : 12)
            return UIEdgeInsets(top: top, left: horizontal, bottom: 4, right: horizontal)
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(parent: self)
        }

        func makeUIView(context: Context) -> IOSComposerUITextView {
            let tv = IOSComposerUITextView()
            let font = UIFont.preferredFont(forTextStyle: compact ? .subheadline : .body)
            tv.font = font
            tv.textColor = .label
            tv.tintColor = UIColor(accentColor)
            tv.placeholderLabel.font = font
            tv.placeholderLabel.text = placeholder
            tv.applyContentInsets(desiredInsets)
            tv.text = text
            tv.updatePlaceholderVisibility()
            tv.delegate = context.coordinator
            tv.pasteLargeTextAsAttachment = pasteLargeTextAsAttachment
            tv.largeTextPasteThreshold = largeTextPasteThreshold
            tv.onPasteImageData = onPasteImageData
            tv.onPasteLargeText = onPasteLargeText
            tv.onCommandReturn = onSubmit
            tv.pendingAutoFocus = autoFocusOnAppear

            controller.attach(textView: tv)
            context.coordinator.lastFocusRequestToken = focusRequestToken
            context.coordinator.lastSyncedText = text
            context.coordinator.lastCompact = compact
            context.coordinator.lastAccentColor = accentColor
            return tv
        }

        func updateUIView(_ uiView: IOSComposerUITextView, context: Context) {
            let coordinator = context.coordinator
            coordinator.parent = self
            if coordinator.lastCompact != compact {
                coordinator.lastCompact = compact
                let font = UIFont.preferredFont(forTextStyle: compact ? .subheadline : .body)
                if uiView.font != font {
                    uiView.font = font
                    uiView.placeholderLabel.font = font
                    uiView.lastMeasuredHeight = 0
                    uiView.invalidateIntrinsicContentSize()
                }
            }
            if uiView.placeholderLabel.text != placeholder {
                uiView.placeholderLabel.text = placeholder
            }
            uiView.applyContentInsets(desiredInsets)
            if coordinator.lastAccentColor != accentColor {
                coordinator.lastAccentColor = accentColor
                uiView.tintColor = UIColor(accentColor)
            }
            uiView.pasteLargeTextAsAttachment = pasteLargeTextAsAttachment
            uiView.largeTextPasteThreshold = largeTextPasteThreshold
            uiView.onPasteImageData = onPasteImageData
            uiView.onPasteLargeText = onPasteLargeText
            uiView.onCommandReturn = onSubmit

            // Never overwrite active IME marked text from SwiftUI binding updates.
            if text != coordinator.lastSyncedText {
                if uiView.markedTextRange == nil, uiView.text != text {
                    uiView.text = text
                    uiView.updatePlaceholderVisibility()
                    uiView.lastMeasuredHeight = 0
                    uiView.invalidateIntrinsicContentSize()
                }
                coordinator.lastSyncedText = text
            }

            if coordinator.lastFocusRequestToken != focusRequestToken {
                coordinator.lastFocusRequestToken = focusRequestToken
                uiView.requestFocusWhenReady()
            }
        }

        func sizeThatFits(
            _ proposal: ProposedViewSize,
            uiView: IOSComposerUITextView,
            context _: Context
        ) -> CGSize? {
            let width = max(120, proposal.width ?? uiView.bounds.width)
            let clamped = uiView.measuredHeight(forWidth: width, maxLines: maxLines)
            uiView.lastMeasuredHeight = clamped
            return CGSize(width: width, height: clamped)
        }

        @MainActor
        final class Coordinator: NSObject, UITextViewDelegate {
            var parent: IOSComposerTextView
            var lastFocusRequestToken = 0
            var lastSyncedText = ""
            var lastCompact: Bool?
            var lastAccentColor: Color?

            init(parent: IOSComposerTextView) {
                self.parent = parent
            }

            func textViewDidBeginEditing(_ textView: UITextView) {
                (textView as? IOSComposerUITextView)?.updatePlaceholderVisibility()
                let callback = parent.onFocusChanged
                DispatchQueue.main.async {
                    callback(true)
                }
            }

            func textViewDidEndEditing(_ textView: UITextView) {
                (textView as? IOSComposerUITextView)?.updatePlaceholderVisibility()
                let callback = parent.onFocusChanged
                DispatchQueue.main.async {
                    callback(false)
                }
            }

            func textViewDidChange(_ textView: UITextView) {
                let composer = textView as? IOSComposerUITextView
                composer?.updatePlaceholderVisibility()
                let current = textView.text ?? ""
                lastSyncedText = current
                if parent.text != current {
                    parent.text = current
                }
                composer?.invalidateHeightIfNeeded(maxLines: parent.maxLines)
            }
        }
    }
#endif
