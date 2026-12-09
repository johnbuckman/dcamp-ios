import SwiftUI
import UIKit

/// An invisible first responder that gives a window an undo manager the system can
/// reach: shake-to-undo on iPhone/iPad and Edit ▸ Undo / ⌘Z on the Mac.
///
/// SwiftUI's environment `undoManager` alone isn't enough. iOS starts shake-to-undo
/// from the first responder, and a sheet without a text field has none. On Mac Catalyst
/// nothing answers the Edit menu's `undo:` (checked 2026-12-08). This view is that
/// first responder: it returns `undoManager`, handles `undo:`/`redo:`, and names the
/// menu item ("Undo Mark Read").
struct UndoResponder: UIViewRepresentable {
    let undoManager: UndoManager
    /// Change it to take first responder back (a click on a Mac list row can take it).
    var reclaim = 0

    func makeUIView(context: Context) -> UndoResponderView {
        let v = UndoResponderView()
        v.manager = undoManager
        return v
    }

    func updateUIView(_ v: UndoResponderView, context: Context) {
        v.manager = undoManager
        if v.reclaimed != reclaim {
            v.reclaimed = reclaim
            v.claim()
        }
    }
}

final class UndoResponderView: UIView {
    var manager: UndoManager?
    var reclaimed = 0

    override var canBecomeFirstResponder: Bool { true }
    override var undoManager: UndoManager? { manager }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { claim() }
    }

    func claim() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, !self.isFirstResponder else { return }
            self.becomeFirstResponder()
        }
    }

    @objc func undo(_ sender: Any?) { manager?.undo() }
    @objc func redo(_ sender: Any?) { manager?.redo() }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(undo(_:)) { return manager?.canUndo ?? false }
        if action == #selector(redo(_:)) { return manager?.canRedo ?? false }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        if command.action == #selector(undo(_:)), let title = manager?.undoMenuItemTitle { command.title = title }
        if command.action == #selector(redo(_:)), let title = manager?.redoMenuItemTitle { command.title = title }
    }
}
