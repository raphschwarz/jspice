import AppKit

/// A menu popped up under the pointer from a button: the Mac's own menu, for a button drawn as its neighbours are
@MainActor
enum PopUpMenu {
    indirect enum Item {
        case action(String, () -> Void)
        case submenu(String, [Item])
        case separator
    }

    static func show(_ items: [Item]) {
        let menu = build(items)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private static func build(_ items: [Item]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            switch item {
            case .action(let title, let handler):
                menu.addItem(ActionItem(title: title, handler: handler))
            case .submenu(let title, let children):
                let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                parent.submenu = build(children)
                menu.addItem(parent)
            case .separator:
                menu.addItem(.separator())
            }
        }
        return menu
    }

    /// A menu item that calls a closure
    private final class ActionItem: NSMenuItem {
        private let handler: () -> Void

        init(title: String, handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("not decoded") }

        @objc private func run() { handler() }
    }
}
