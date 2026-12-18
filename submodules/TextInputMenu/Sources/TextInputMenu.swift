import UIKit

public enum TextInputMenu {
    /// Suggested actions depend on the selection, clipboard and hardware keyboard.
    public static func inserting(_ element: UIMenuElement, into suggestedActions: [UIMenuElement], at position: Int) -> [UIMenuElement] {
        var actions = suggestedActions
        actions.insert(element, at: min(max(0, position), actions.count))
        return actions
    }

    /// UIKit installs the edit menu interaction on the text view. Leave other fields and windows alone.
    @MainActor
    public static func dismiss(in view: UIView?) {
        guard let view else { return }
        for case let interaction as UIEditMenuInteraction in view.interactions {
            interaction.dismissMenu()
        }
    }
}
