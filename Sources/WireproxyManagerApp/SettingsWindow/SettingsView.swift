import AppKit

/// Содержимое окна настроек (contracts/ui.md, «Окно настроек»). В истории 1 —
/// расположение исполняемого файла wireproxy и файла конфигурации (FR-004).
@MainActor
final class SettingsView: NSView {
    /// Строка настройки: подпись, путь и кнопка выбора файла.
    @MainActor
    final class PathRow {
        let label: NSTextField
        let path: NSTextField
        let button: NSButton

        init(title: String, target: AnyObject, action: Selector) {
            label = NSTextField(labelWithString: title)
            path = NSTextField(labelWithString: "")
            path.lineBreakMode = .byTruncatingMiddle
            path.isSelectable = true
            path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button = NSButton(title: "Choose…", target: target, action: action)
        }

        /// Показывает путь либо отметку, что он не задан.
        func show(_ value: String?) {
            path.stringValue = value ?? "Not set"
            path.textColor = value == nil ? .secondaryLabelColor : .labelColor
            path.toolTip = value
        }
    }

    let binary: PathRow
    let configuration: PathRow

    init(target: AnyObject, chooseBinary: Selector, chooseConfiguration: Selector) {
        binary = PathRow(title: "Wireproxy binary", target: target, action: chooseBinary)
        configuration = PathRow(title: "Configuration file", target: target, action: chooseConfiguration)
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: 110))

        let grid = NSGridView(views: [
            [binary.label, binary.path, binary.button], [configuration.label, configuration.path, configuration.button],
        ])
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 12
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 320
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
