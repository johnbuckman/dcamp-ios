import SwiftUI

// Mac Catalyst: a sheet (or full-screen cover) presented from a screen pushed onto
// MainView's NavigationStack, and then closed by the app (Done/Cancel → dismiss(),
// or its binding set to false), stays on screen until the app is deactivated —
// still attached to the window as a sheet, so the app can't even be quit. The same
// sheet presented from MainView closes normally (gotcha 15).
//
// `rootSheet` / `rootFullScreenCover` are drop-in replacements for `.sheet` /
// `.fullScreenCover` on pushed screens. On the Mac they hand the presentation to
// MainView's `RootPresenter`; on iPhone and iPad they are `dcSheet` / `dcFullScreenCover`.
// Either way the content gets the text-size preference (DCTextSizePreference).

/// The one presentation MainView shows on behalf of a pushed screen.
@MainActor @Observable
final class RootPresenter {
    struct Entry: Identifiable {
        let id = UUID()
        let owner: UUID
        let fullScreen: Bool
        let content: AnyView
        /// Clears the owner's binding and runs its onDismiss; called once the sheet is gone.
        let finished: () -> Void
    }

    private(set) var entry: Entry?
    private var closing: Entry?

    func present(owner: UUID, fullScreen: Bool, content: AnyView, finished: @escaping () -> Void) {
        entry = Entry(owner: owner, fullScreen: fullScreen, content: content, finished: finished)
    }

    /// The owner closed it (its binding went false, or it left the screen).
    func dismiss(owner: UUID) {
        guard let e = entry, e.owner == owner else { return }
        closing = e
        entry = nil
    }

    /// Bindings for MainView's `.sheet(item:)` / `.fullScreenCover(item:)`.
    func binding(fullScreen: Bool) -> Binding<Entry?> {
        Binding(
            get: { [weak self] in
                guard let e = self?.entry, e.fullScreen == fullScreen else { return nil }
                return e
            },
            set: { [weak self] new in
                guard let self, new == nil, let e = self.entry, e.fullScreen == fullScreen else { return }
                self.closing = e
                self.entry = nil
            })
    }

    /// MainView's onDismiss: the sheet is fully gone, so tell its owner.
    func didDismiss() {
        let e = closing
        closing = nil
        e?.finished()
    }
}

extension View {
    func rootSheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                  @ViewBuilder content: @escaping () -> Content) -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(RootPresentation(isPresented: isPresented, fullScreen: false, onDismiss: onDismiss,
                                  content: { AnyView(content().modifier(DCTextSizePreference())) }))
        #else
        dcSheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #endif
    }

    func rootSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
                                                      @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(RootItemPresentation(item: item, onDismiss: onDismiss, content: { AnyView(content($0).modifier(DCTextSizePreference())) }))
        #else
        dcSheet(item: item, onDismiss: onDismiss, content: content)
        #endif
    }

    func rootFullScreenCover<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                            @ViewBuilder content: @escaping () -> Content) -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(RootPresentation(isPresented: isPresented, fullScreen: true, onDismiss: onDismiss,
                                  content: { AnyView(content().modifier(DCTextSizePreference())) }))
        #else
        dcFullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #endif
    }
}

/// MainView puts its RootPresenter in the environment of its NavigationStack only. Views
/// outside it (inside a sheet, the login screen…) have none and present locally, as before.
private struct RootPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let fullScreen: Bool
    let onDismiss: (() -> Void)?
    let content: () -> AnyView
    @Environment(RootPresenter.self) private var presenter: RootPresenter?
    @State private var owner = UUID()

    func body(content view: Content) -> some View {
        if let presenter {
            view.onChange(of: isPresented, initial: true) { _, show in
                if show {
                    presenter.present(owner: owner, fullScreen: fullScreen, content: content()) {
                        isPresented = false
                        onDismiss?()
                    }
                } else {
                    presenter.dismiss(owner: owner)
                }
            }
        } else if fullScreen {
            view.fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss) { content() }
        } else {
            view.sheet(isPresented: $isPresented, onDismiss: onDismiss) { content() }
        }
    }
}

private struct RootItemPresentation<Item: Identifiable>: ViewModifier {
    @Binding var item: Item?
    let onDismiss: (() -> Void)?
    let content: (Item) -> AnyView
    @Environment(RootPresenter.self) private var presenter: RootPresenter?
    @State private var owner = UUID()

    func body(content view: Content) -> some View {
        if let presenter {
            view.onChange(of: item?.id, initial: true) { _, id in
                if id != nil, let current = item {
                    presenter.present(owner: owner, fullScreen: false, content: content(current)) {
                        item = nil
                        onDismiss?()
                    }
                } else {
                    presenter.dismiss(owner: owner)
                }
            }
        } else {
            view.sheet(item: $item, onDismiss: onDismiss) { content($0) }
        }
    }
}
