import AppKit
import WireproxyCore

/// Содержимое окна логов (contracts/ui.md, «Окно логов»): строка состояния
/// отдельно от списка и записи — время, источник, текст (FR-054, FR-070, FR-036).
@MainActor
final class LogWindowView: NSView {
    /// Строка состояния окна; скрыта, когда её нет.
    let statusLine: NSTextField
    /// Записи: только для чтения, текст можно выделить.
    let text: NSTextView
    private let scroll: NSScrollView

    init() {
        statusLine = NSTextField(wrappingLabelWithString: "")
        statusLine.textColor = .secondaryLabelColor
        scroll = NSTextView.scrollableTextView()
        text = scroll.documentView as? NSTextView ?? NSTextView()
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        text.textContainerInset = NSSize(width: 4, height: 4)
        super.init(frame: NSRect(x: 0, y: 0, width: 760, height: 460))

        let stack = NSStackView(views: [statusLine, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusLine.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Показывает модель целиком; если список был прокручен до конца, остаётся в конце.
    func show(_ model: LogWindowModel) {
        statusLine.stringValue = model.statusLine ?? ""
        statusLine.isHidden = model.statusLine == nil
        let atEnd = scroll.verticalScroller.map { $0.isHidden || $0.floatValue >= 0.999 } ?? true
        text.string = model.records.map { LogWindowModel.line($0) }.joined(separator: "\n")
        if atEnd { text.scrollToEndOfDocument(nil) }
    }

    /// Окно закрыто: показанные записи не хранятся.
    func clear() {
        text.string = ""
        statusLine.stringValue = ""
    }
}
