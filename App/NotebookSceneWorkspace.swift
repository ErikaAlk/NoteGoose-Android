import SwiftUI
import UIKit

/// Observe a finger pull just inside the top edge. System edge gestures keep priority.
private struct RevealSystemBar: UIViewRepresentable {
    let reveal: () -> Void
    let resumeContent: () -> Void
    let isVisible: Bool
    let sizeChanged:(Bool) -> Void
    final class Observer: UIView, UIGestureRecognizerDelegate {
        var reveal: () -> Void = {}
        var resumeContent: () -> Void = {}
        func setVisible(_ visible:Bool) {
            contact.isEnabled = visible
        }
        var sizeChanged:(Bool) -> Void = { _ in }
        private var lastReduced:Bool?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window,let scene = window.windowScene else { return }
            let screen = scene.screen.coordinateSpace.bounds
            let size = window.bounds.size
            let reduced = size.width < screen.width-1 || size.height < screen.height-1
            guard reduced != lastReduced else { return }
            lastReduced = reduced
            DispatchQueue.main.async { [weak self] in
                guard let self,self.lastReduced == reduced else { return }
                self.sizeChanged(reduced)
            }
        }
        private weak var previousWindow:UIWindow?
        private lazy var contact:UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target:self,action:#selector(didTapContent))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            return tap
        }()
        @objc private func didTapContent() {
            // Finish routing the tap before changing the system bar and the safe area.
            DispatchQueue.main.async { [weak self] in self?.resumeContent() }
        }
        private lazy var pull:UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target:self,action:#selector(didPull))
            recognizer.maximumNumberOfTouches = 1
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            return recognizer
        }()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            previousWindow?.removeGestureRecognizer(pull)
            previousWindow?.removeGestureRecognizer(contact)
            previousWindow = window
            window?.addGestureRecognizer(pull)
            window?.addGestureRecognizer(contact)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
            guard let window else { return false }
            let point = touch.location(in:window)
            if gestureRecognizer === contact { return point.y > 44 }
            return touch.type == .direct && point.y <= 44 && abs(point.x-window.bounds.midX) < window.bounds.width*0.15
        }
        override func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
            if gestureRecognizer === contact { return true }
            let velocity = pull.velocity(in:window)
            return velocity.y > abs(velocity.x)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { true }
        @objc private func didPull() {
            if pull.state == .ended,pull.translation(in:window).y >= 32 { reveal() }
        }
    }
    func makeUIView(context:Context) -> Observer {
        let observer = Observer(); observer.isUserInteractionEnabled = false; observer.reveal = reveal; observer.resumeContent = resumeContent
        observer.sizeChanged = sizeChanged
        observer.setVisible(isVisible)
        return observer
    }
    func updateUIView(_ view:Observer,context:Context) {
        view.reveal = reveal
        view.resumeContent = resumeContent
        view.sizeChanged = sizeChanged
        view.setVisible(isVisible)
    }
}

private struct WorkspaceStatusBarVisibleKey:EnvironmentKey {
    static let defaultValue = false
}

private struct ReducedWindowKey:EnvironmentKey {
    static let defaultValue = false
}
private struct SetSystemBarVisibleKey:EnvironmentKey {
    static let defaultValue: ((Bool) -> Void)? = nil
}

extension EnvironmentValues {
    var reducedWorkspaceWindow:Bool {
        get { self[ReducedWindowKey.self] }
        set { self[ReducedWindowKey.self] = newValue }
    }
    var setSystemBarVisible:((Bool) -> Void)? {
        get { self[SetSystemBarVisibleKey.self] }
        set { self[SetSystemBarVisibleKey.self] = newValue }
    }
    var workspaceStatusBarVisible:Bool {
        get { self[WorkspaceStatusBarVisibleKey.self] }
        set { self[WorkspaceStatusBarVisibleKey.self] = newValue }
    }
}

struct WorkspaceStatusBar:ViewModifier {
    @Environment(\.workspaceStatusBarVisible) private var visible
    @ViewBuilder func body(content:Content) -> some View {
        if #available(iOS 27.0,*) {
            content.toolbarVisibility(visible ? .visible : .hidden,for:.statusBar)
        } else {
            content.statusBarHidden(!visible)
        }
    }
}

struct NotebookSceneWorkspace: View {
    var windowRequest: NotebookWindowRequest?
    @State private var systemBarVisible = false
    @State private var reducedWindow = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NotebookHome(windowRequest:windowRequest)
            .background {
                RevealSystemBar(reveal:{ systemBarVisible = true },resumeContent:{ systemBarVisible = false },
                                isVisible:systemBarVisible,sizeChanged:{ reducedWindow = $0 })
                    .accessibilityHidden(true)
            }
            .modifier(WorkspaceStatusBar())
            .environment(\.workspaceStatusBarVisible,systemBarVisible)
            .environment(\.setSystemBarVisible,{ systemBarVisible = $0 })
            .environment(\.reducedWorkspaceWindow,reducedWindow)
            .onChange(of:phase) { _,phase in if phase == .background { systemBarVisible = false } }
    }
}
