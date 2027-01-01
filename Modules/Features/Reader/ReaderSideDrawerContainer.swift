import Combine
import SwiftUI
import UIKit

/// UIKit 驱动的阅读器左侧抽屉控制器：
/// 参考 Night-Reader `ReaderSidePanel` 的状态机与物理曲线，将逐帧平移与暗幕渐变
/// 限制在 UIKit 图层变换（`CGAffineTransform` + `alpha`），拖动与动画期间零 SwiftUI 重建。
@MainActor
final class ReaderSideDrawerController: @MainActor ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    fileprivate weak var hostViewController: ReaderSideDrawerContainerViewControllerProtocol?
    // A gesture can start before SwiftUI installs the deferred UIKit host.
    // Keep only its latest translation and terminal event, never a stream of moves.
    struct PendingInput {
        typealias Pan = ReaderNavigationTransitionDriver.LeftEdgeDrawerGesturePhase
        var open = false
        var dragging = false
        var translation: CGFloat?
        var end: Pan?

        mutating func receive(_ phase: Pan) {
            switch phase {
            case .began: self = PendingInput(dragging: true)
            case .changed(let x): if dragging { translation = x }
            case .ended(let x, _):
                if dragging { translation = x; end = phase }
            case .cancelled: self = PendingInput()
            }
        }
    }
    private var pending = PendingInput()
    private var awaitingReplay = false

    func discardPendingInput() { pending = PendingInput() }

    fileprivate func attach(_ host: ReaderSideDrawerContainerViewControllerProtocol) {
        hostViewController = host
        guard pending.open || pending.dragging else { awaitingReplay = false; return }
        awaitingReplay = true
        // Avoid publishing drawer state inside makeUIViewController.
        DispatchQueue.main.async { [weak self, weak host] in
            guard let self, let host, self.hostViewController === host else { return }
            self.awaitingReplay = false
            let input = self.pending
            self.discardPendingInput()
            if input.open { host.requestOpen() }
            if input.dragging {
                host.handleEdgePan(.began)
                if let x = input.translation { host.handleEdgePan(.changed(translationX: x)) }
                if let end = input.end { host.handleEdgePan(end) }
            }
        }
    }
    func open() {
        guard let hostViewController, !awaitingReplay else {
            pending = PendingInput(open: true)
            return
        }
        hostViewController.requestOpen()
    }

    func close() {
        discardPendingInput()
        hostViewController?.requestClose()
    }

    func warmIfNeeded() {
        hostViewController?.warmIfNeeded()
    }

    func handleEdgePan(_ phase: ReaderNavigationTransitionDriver.LeftEdgeDrawerGesturePhase) {
        guard let hostViewController, !awaitingReplay else {
            pending.receive(phase)
            return
        }
        hostViewController.handleEdgePan(phase)
    }
}

@MainActor
private protocol ReaderSideDrawerContainerViewControllerProtocol: AnyObject {
    func requestOpen()
    func requestClose()
    func warmIfNeeded()
    func handleEdgePan(_ phase: ReaderNavigationTransitionDriver.LeftEdgeDrawerGesturePhase)
}

/// 将 SwiftUI 目录面板包装进 UIKit 抽屉容器中。
struct ReaderSideDrawerRepresentable<Panel: View>: UIViewControllerRepresentable {
    @ObservedObject var controller: ReaderSideDrawerController
    let drawerWidth: CGFloat
    let backgroundColor: Color
    let isNight: Bool
    let reduceMotion: Bool
    let onOpenChanged: (Bool) -> Void
    let panel: Panel

    func makeUIViewController(context: Context) -> ReaderSideDrawerContainerViewController<Panel> {
        let vc = ReaderSideDrawerContainerViewController(
            controller: controller,
            drawerWidth: drawerWidth,
            backgroundColor: UIColor(backgroundColor),
            isNight: isNight,
            reduceMotion: reduceMotion,
            onOpenChanged: onOpenChanged,
            rootView: panel
        )
        return vc
    }

    func updateUIViewController(_ uiViewController: ReaderSideDrawerContainerViewController<Panel>, context: Context) {
        uiViewController.updateConfiguration(
            drawerWidth: drawerWidth,
            backgroundColor: UIColor(backgroundColor),
            isNight: isNight,
            reduceMotion: reduceMotion,
            onOpenChanged: onOpenChanged,
            rootView: panel
        )
    }
}

final class ReaderSideDrawerContainerViewController<Panel: View>: UIViewController,
    UIGestureRecognizerDelegate,
    ReaderSideDrawerContainerViewControllerProtocol {

    private enum Phase {
        case hidden
        case preparing
        case dragging(wasOpen: Bool)
        case open
        case closing
    }

    private static var minFlingVelocity: CGFloat { 365 }
    private static var cornerRadius: CGFloat { 18 }

    private weak var controller: ReaderSideDrawerController?
    private var drawerWidth: CGFloat
    private var panelBackgroundColor: UIColor
    private var isNight: Bool
    private var reduceMotion: Bool
    private var onOpenChanged: (Bool) -> Void

    private var phase: Phase = .hidden
    private var progress: CGFloat = 0
    private var dragStartProgress: CGFloat = 0
    private var isPanelMounted = false

    private var activeAnimator: UIViewPropertyAnimator?
    private var pendingRootView: Panel
    private var panelHostingController: UIHostingController<Panel>?

    private let scrimView = UIView()
    private let shadowContainerView = UIView()
    private let clipContainerView = UIView()
    private lazy var closePanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleClosePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        return pan
    }()

    init(
        controller: ReaderSideDrawerController,
        drawerWidth: CGFloat,
        backgroundColor: UIColor,
        isNight: Bool,
        reduceMotion: Bool,
        onOpenChanged: @escaping (Bool) -> Void,
        rootView: Panel
    ) {
        self.controller = controller
        self.drawerWidth = max(1, drawerWidth)
        self.panelBackgroundColor = backgroundColor
        self.isNight = isNight
        self.reduceMotion = reduceMotion
        self.onOpenChanged = onOpenChanged
        self.pendingRootView = rootView
        super.init(nibName: nil, bundle: nil)
        controller.attach(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let container = PassThroughDrawerContainerView()
        container.backgroundColor = .clear
        container.shouldHitTest = { [weak self] point in
            guard let self else { return false }
            return self.isCoveringScreen
        }
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        scrimView.backgroundColor = .black
        scrimView.alpha = 0
        scrimView.isHidden = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleScrimTap))
        scrimView.addGestureRecognizer(tap)
        view.addSubview(scrimView)

        shadowContainerView.backgroundColor = .clear
        shadowContainerView.isHidden = true
        shadowContainerView.layer.shadowColor = UIColor.black.cgColor
        shadowContainerView.layer.shadowOpacity = isNight ? 0.38 : 0.18
        shadowContainerView.layer.shadowRadius = 12
        shadowContainerView.layer.shadowOffset = CGSize(width: 4, height: 0)
        view.addSubview(shadowContainerView)

        clipContainerView.backgroundColor = panelBackgroundColor
        clipContainerView.layer.cornerRadius = Self.cornerRadius
        clipContainerView.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        clipContainerView.layer.masksToBounds = true
        shadowContainerView.addSubview(clipContainerView)

        view.addGestureRecognizer(closePanGesture)
        applyProgress(0)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        scrimView.frame = bounds

        let panelRect = CGRect(x: 0, y: 0, width: drawerWidth, height: bounds.height)
        if shadowContainerView.bounds.size != panelRect.size {
            shadowContainerView.bounds = CGRect(origin: .zero, size: panelRect.size)
            shadowContainerView.center = CGPoint(x: panelRect.midX, y: panelRect.midY)
            clipContainerView.frame = shadowContainerView.bounds
            panelHostingController?.view.frame = clipContainerView.bounds

            // 静态阴影路径，避免拖动/动画期间每帧重算阴影
            let maskPath = UIBezierPath(
                roundedRect: shadowContainerView.bounds,
                byRoundingCorners: [.topRight, .bottomRight],
                cornerRadii: CGSize(width: Self.cornerRadius, height: Self.cornerRadius)
            )
            shadowContainerView.layer.shadowPath = maskPath.cgPath
        }
        applyProgress(progress)
    }

    func updateConfiguration(
        drawerWidth: CGFloat,
        backgroundColor: UIColor,
        isNight: Bool,
        reduceMotion: Bool,
        onOpenChanged: @escaping (Bool) -> Void,
        rootView: Panel
    ) {
        let clampedWidth = max(1, drawerWidth)
        let widthChanged = abs(self.drawerWidth - clampedWidth) > 0.5
        self.drawerWidth = clampedWidth
        self.panelBackgroundColor = backgroundColor
        self.isNight = isNight
        self.reduceMotion = reduceMotion
        self.onOpenChanged = onOpenChanged
        self.pendingRootView = rootView

        clipContainerView.backgroundColor = backgroundColor
        shadowContainerView.layer.shadowOpacity = isNight ? 0.38 : 0.18

        // 仅在抽屉可见且非拖动/非动画稳定态时更新内部 SwiftUI 视图，避免隐藏期间触发长目录 diff
        if isPanelMounted, isCoveringScreen, !isAnimatingOrDragging {
            panelHostingController?.rootView = rootView
        }
        if widthChanged {
            view.setNeedsLayout()
        }
    }

    private var isCoveringScreen: Bool {
        switch phase {
        case .hidden:
            return false
        case .preparing, .dragging, .open, .closing:
            return true
        }
    }

    private var isAnimatingOrDragging: Bool {
        if activeAnimator?.isRunning == true { return true }
        if case .dragging = phase { return true }
        return false
    }

    private func mountPanelIfNeeded() {
        guard !isPanelMounted else { return }
        isPanelMounted = true
        let host = UIHostingController(rootView: pendingRootView)
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        addChild(host)
        host.view.frame = clipContainerView.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        clipContainerView.addSubview(host.view)
        host.didMove(toParent: self)
        panelHostingController = host
        clipContainerView.layoutIfNeeded()
    }

    func warmIfNeeded() {
        guard !isPanelMounted else { return }
        mountPanelIfNeeded()
        shadowContainerView.isHidden = true
        scrimView.isHidden = true
        applyProgress(0)
    }

    func requestOpen() {
        switch phase {
        case .open, .preparing:
            return
        case .closing, .dragging:
            stopAnimatorCapturingProgress()
            setPhase(.open, notifyOpen: true)
            fling(toOpen: true, velocityX: 0)
        case .hidden:
            if !isPanelMounted {
                setPhase(.preparing, notifyOpen: false)
                mountPanelIfNeeded()
                panelHostingController?.rootView = pendingRootView
                // 先在屏幕外完成首帧布局与滚到当前章，下一帧再启动滑出动画
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard case .preparing = self.phase else { return }
                    self.setPhase(.open, notifyOpen: true)
                    self.fling(toOpen: true, velocityX: 0)
                }
            } else {
                panelHostingController?.rootView = pendingRootView
                setPhase(.open, notifyOpen: true)
                fling(toOpen: true, velocityX: 0)
            }
        }
    }

    func requestClose() {
        switch phase {
        case .hidden:
            return
        case .preparing:
            setPhase(.hidden, notifyOpen: false)
            applyProgress(0)
        case .open, .closing, .dragging:
            stopAnimatorCapturingProgress()
            if progress <= 0.001 {
                setPhase(.hidden, notifyOpen: false)
                applyProgress(0)
                return
            }
            setPhase(.closing, notifyOpen: false)
            fling(toOpen: false, velocityX: 0)
        }
    }

    func handleEdgePan(_ panPhase: ReaderNavigationTransitionDriver.LeftEdgeDrawerGesturePhase) {
        switch panPhase {
        case .began:
            stopAnimatorCapturingProgress()
            if !isPanelMounted {
                mountPanelIfNeeded()
            } else {
                panelHostingController?.rootView = pendingRootView
            }
            let wasOpen = (progress > 0.5)
            dragStartProgress = progress
            setPhase(.dragging(wasOpen: wasOpen), notifyOpen: false)
            shadowContainerView.isHidden = false
            scrimView.isHidden = false

        case .changed(let translationX):
            guard case .dragging = phase else { return }
            let next = max(0, min(1, dragStartProgress + translationX / drawerWidth))
            applyProgress(next)

        case .ended(_, let velocityX):
            guard case .dragging = phase else { return }
            finishDrag(velocityX: velocityX)

        case .cancelled:
            guard case .dragging = phase else { return }
            if progress < 0.5 {
                setPhase(.closing, notifyOpen: false)
                fling(toOpen: false, velocityX: 0)
            } else {
                setPhase(.open, notifyOpen: true)
                fling(toOpen: true, velocityX: 0)
            }
        }
    }

    @objc private func handleScrimTap() {
        requestClose()
    }

    @objc private func handleClosePan(_ gesture: UIPanGestureRecognizer) {
        let translationX = gesture.translation(in: view).x
        switch gesture.state {
        case .began:
            stopAnimatorCapturingProgress()
            if !isPanelMounted { mountPanelIfNeeded() }
            let wasOpen = (progress > 0.5)
            dragStartProgress = progress
            setPhase(.dragging(wasOpen: wasOpen), notifyOpen: false)
            shadowContainerView.isHidden = false
            scrimView.isHidden = false

        case .changed:
            guard case .dragging = phase else { return }
            let next = max(0, min(1, dragStartProgress + translationX / drawerWidth))
            applyProgress(next)

        case .ended:
            guard case .dragging = phase else { return }
            let velocityX = gesture.velocity(in: view).x
            finishDrag(velocityX: velocityX)

        case .cancelled, .failed:
            guard case .dragging = phase else { return }
            if progress < 0.5 {
                setPhase(.closing, notifyOpen: false)
                fling(toOpen: false, velocityX: 0)
            } else {
                setPhase(.open, notifyOpen: true)
                fling(toOpen: true, velocityX: 0)
            }

        default:
            break
        }
    }

    private func finishDrag(velocityX: CGFloat) {
        if progress <= 0.001 {
            setPhase(.hidden, notifyOpen: false)
            applyProgress(0)
            return
        }
        let shouldOpen: Bool
        if abs(velocityX) >= Self.minFlingVelocity {
            shouldOpen = velocityX > 0
        } else {
            shouldOpen = progress >= 0.5
        }
        if shouldOpen {
            setPhase(.open, notifyOpen: true)
            fling(toOpen: true, velocityX: velocityX)
        } else {
            setPhase(.closing, notifyOpen: false)
            fling(toOpen: false, velocityX: velocityX)
        }
    }

    private func fling(toOpen: Bool, velocityX: CGFloat) {
        activeAnimator?.stopAnimation(true)
        activeAnimator = nil

        let targetProgress: CGFloat = toOpen ? 1 : 0
        if reduceMotion || abs(targetProgress - progress) < 0.001 {
            applyProgress(targetProgress)
            if !toOpen {
                setPhase(.hidden, notifyOpen: false)
            }
            return
        }

        shadowContainerView.isHidden = false
        scrimView.isHidden = false

        // 展开与收回统一为 ~280ms（350/37）临界阻尼弹簧，注入松手初速度
        let remainingPoints = max(1, abs(targetProgress - progress) * drawerWidth)
        let normalizedInitialVelocity = min(14, max(-14, abs(velocityX) / remainingPoints))
        let timing = UISpringTimingParameters(
            mass: 1.0,
            stiffness: 350,
            damping: 37,
            initialVelocity: CGVector(dx: normalizedInitialVelocity, dy: 0)
        )
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        animator.addAnimations { [weak self] in
            self?.applyProgress(targetProgress)
        }
        animator.addCompletion { [weak self] position in
            guard let self else { return }
            self.activeAnimator = nil
            guard position == .end else { return }
            if !toOpen {
                self.setPhase(.hidden, notifyOpen: false)
                self.applyProgress(0)
            } else {
                self.applyProgress(1)
            }
        }
        activeAnimator = animator
        animator.startAnimation()
    }

    private func stopAnimatorCapturingProgress() {
        guard let animator = activeAnimator else { return }
        let captured: CGFloat
        if let presentation = shadowContainerView.layer.presentation() {
            let tx = presentation.affineTransform().tx
            captured = max(0, min(1, 1 + tx / drawerWidth))
        } else {
            captured = progress
        }
        animator.stopAnimation(true)
        activeAnimator = nil
        applyProgress(captured)
    }

    private func applyProgress(_ value: CGFloat) {
        let clamped = max(0, min(1, value))
        progress = clamped
        let tx = -drawerWidth * (1 - clamped)
        shadowContainerView.transform = CGAffineTransform(translationX: tx, y: 0)
        scrimView.alpha = 0.32 * clamped

        let visible = clamped > 0.001 || isCoveringScreen
        shadowContainerView.isHidden = !visible
        scrimView.isHidden = !visible
    }

    private func setPhase(_ next: Phase, notifyOpen: Bool) {
        let wasOpen: Bool
        switch phase {
        case .open: wasOpen = true
        default: wasOpen = false
        }
        let nextIsOpen: Bool
        switch next {
        case .open: nextIsOpen = true
        default: nextIsOpen = false
        }

        phase = next
        if wasOpen != nextIsOpen {
            onOpenChanged(nextIsOpen)
        } else if notifyOpen && nextIsOpen {
            onOpenChanged(true)
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === closePanGesture else { return true }
        guard isCoveringScreen, progress > 0.01 else { return false }
        let velocity = closePanGesture.velocity(in: view)
        // 仅在横向滑动明显大于纵向（不抢目录列表上下滚动）时接管关闭拖动
        return abs(velocity.x) > abs(velocity.y) * 1.35 && velocity.x < 0
    }
}

private final class PassThroughDrawerContainerView: UIView {
    var shouldHitTest: ((CGPoint) -> Bool)?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        shouldHitTest?(point) ?? false
    }
}
