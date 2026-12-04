import SwiftUI
import SwiftData
import UIKit

// MARK: - Page sides

/// Binder pages alternate sides like a real binder: odd pages (1, 3, 5…) are right-hand
/// pages and even pages (2, 4…) are left-hand pages, the back of the leaf before them.
enum BinderPageSide {
    case left, right

    /// `pageIndex` is zero-based, so index 0 is page 1 (a right-hand page).
    init(pageIndex: Int) {
        self = pageIndex.isMultiple(of: 2) ? .right : .left
    }
}

enum BinderTurn {
    /// Moving between two neighbouring pages.
    /// - From a right-hand page to the next left-hand page (1→2, 3→4) the leaf is turned: a page curl.
    /// - From a left-hand page to the facing right-hand page (2→3, 4→5) it's the same open spread: a slide.
    static func isCurl(between a: Int, and b: Int) -> Bool {
        min(a, b).isMultiple(of: 2)
    }
}

// MARK: - SwiftUI wrapper

/// Pages through a binder: page curls where a leaf is turned, slides within an open spread.
struct BinderPager<Page: View>: UIViewControllerRepresentable {
    let pageCount: Int
    @Binding var currentPage: Int
    let container: ModelContainer
    let page: (Int) -> Page

    func makeUIViewController(context: Context) -> BinderPagerController {
        BinderPagerController()
    }

    func updateUIViewController(_ controller: BinderPagerController, context: Context) {
        let page = self.page
        let container = self.container
        controller.pageBuilder = { AnyView(page($0).modelContainer(container)) }
        let binding = $currentPage
        controller.onPageChange = { binding.wrappedValue = $0 }
        controller.update(pageCount: pageCount, target: currentPage)
    }
}

// MARK: - UIKit controller

/// Hosts a page-curl `UIPageViewController` for leaf turns, plus its own pan gesture that
/// slides between the two facing pages of a spread.
///
/// The page view controller's data source only offers neighbours reached by a curl, so its
/// built-in swipe does nothing where a slide is due; the slide pan handles those swipes.
final class BinderPagerController: UIViewController, UIPageViewControllerDataSource,
                                   UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    var pageBuilder: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
    var onPageChange: (Int) -> Void = { _ in }

    private let curl = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
    private var hosts: [UIHostingController<AnyView>] = []
    private var current = 0
    private var isAnimating = false
    private var slide: SlideState?

    private struct SlideState {
        let target: Int
        let host: UIHostingController<AnyView>
        let forward: Bool
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true

        addChild(curl)
        curl.view.frame = view.bounds
        curl.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curl.view.backgroundColor = .clear
        view.addSubview(curl.view)
        curl.didMove(toParent: self)
        curl.dataSource = self
        curl.delegate = self
        // Let taps near the edges reach the slots; swipes still turn pages.
        for recognizer in curl.gestureRecognizers where recognizer is UITapGestureRecognizer {
            recognizer.isEnabled = false
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSlidePan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    // iOS 26 lets a swipe right anywhere on screen go back, which would close the binder
    // instead of turning back a page. Turn that off while the binder is shown; the
    // left-edge back swipe and the Back button still work.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = false
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = true
    }

    // MARK: Updates from SwiftUI

    func update(pageCount: Int, target requested: Int) {
        loadViewIfNeeded()
        guard pageCount > 0 else { return }
        let target = min(max(requested, 0), pageCount - 1)

        if hosts.count != pageCount {
            let firstBuild = hosts.isEmpty
            hosts = (0..<pageCount).map { index in
                let host = UIHostingController(rootView: pageBuilder(index))
                host.view.backgroundColor = .systemBackground
                return host
            }
            current = firstBuild ? target : min(current, pageCount - 1)
            curl.setViewControllers([hosts[current]], direction: .forward, animated: false)
        } else {
            for (index, host) in hosts.enumerated() {
                host.rootView = pageBuilder(index)
            }
        }

        guard target != current, !isAnimating, slide == nil else { return }
        go(to: target)
    }

    /// Moves to a page from code (Add Page, Delete Page): a slide when it's the facing page
    /// of the same spread, otherwise a curl.
    private func go(to target: Int) {
        if abs(target - current) == 1 && !BinderTurn.isCurl(between: current, and: target) {
            beginSlide(to: target)
            finishSlide(commit: true)
            return
        }
        let forward = target > current
        isAnimating = true
        current = target
        curl.setViewControllers([hosts[target]], direction: forward ? .forward : .reverse, animated: true) { [weak self] _ in
            self?.isAnimating = false
        }
    }

    private func index(of controller: UIViewController) -> Int? {
        hosts.firstIndex { $0 === controller }
    }

    // MARK: Page curl (UIPageViewController)

    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        guard let index = index(of: vc), index + 1 < hosts.count,
              BinderTurn.isCurl(between: index, and: index + 1) else { return nil }
        return hosts[index + 1]
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        guard let index = index(of: vc), index > 0,
              BinderTurn.isCurl(between: index - 1, and: index) else { return nil }
        return hosts[index - 1]
    }

    func pageViewController(_ pvc: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        isAnimating = true
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        isAnimating = false
        if completed, let shown = pvc.viewControllers?.first, let index = index(of: shown) {
            current = index
            onPageChange(index)
        }
    }

    // MARK: Slide within a spread

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer, !isAnimating, slide == nil else { return false }
        let velocity = pan.velocity(in: view)
        guard abs(velocity.x) > abs(velocity.y) else { return false }
        let target = velocity.x < 0 ? current + 1 : current - 1
        return hosts.indices.contains(target) && !BinderTurn.isCurl(between: current, and: target)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handleSlidePan(_ pan: UIPanGestureRecognizer) {
        let width = view.bounds.width
        switch pan.state {
        case .began:
            let forward = pan.velocity(in: view).x < 0
            beginSlide(to: forward ? current + 1 : current - 1)
        case .changed:
            guard let slide else { return }
            let dx = pan.translation(in: view).x
            layoutSlide(offset: slide.forward ? min(0, max(-width, dx)) : max(0, min(width, dx)))
        case .ended, .cancelled, .failed:
            guard let slide else { return }
            let progress = abs(pan.translation(in: view).x) / max(width, 1)
            let velocityX = pan.velocity(in: view).x
            let flicked = slide.forward ? velocityX < -400 : velocityX > 400
            finishSlide(commit: pan.state == .ended && (progress > 0.4 || flicked))
        default:
            break
        }
    }

    private func beginSlide(to target: Int) {
        let host = hosts[target]
        if host.parent != nil {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        let forward = target > current
        addChild(host)
        host.view.frame = view.bounds.offsetBy(dx: forward ? view.bounds.width : -view.bounds.width, dy: 0)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        slide = SlideState(target: target, host: host, forward: forward)
        isAnimating = true
    }

    /// `offset` is how far the current page has moved: negative going forward, positive going back.
    private func layoutSlide(offset: CGFloat) {
        guard let slide else { return }
        let width = view.bounds.width
        curl.view.transform = CGAffineTransform(translationX: offset, y: 0)
        slide.host.view.frame.origin.x = (slide.forward ? width : -width) + offset
    }

    private func finishSlide(commit: Bool) {
        guard let slide else { return }
        let width = view.bounds.width
        let end: CGFloat = commit ? (slide.forward ? -width : width) : 0

        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut]) {
            self.layoutSlide(offset: end)
        } completion: { _ in
            // Hand the page back to the page view controller in the same pass, so nothing flickers.
            slide.host.willMove(toParent: nil)
            slide.host.view.removeFromSuperview()
            slide.host.removeFromParent()
            self.curl.view.transform = .identity
            if commit {
                self.curl.setViewControllers([slide.host], direction: .forward, animated: false)
                self.current = slide.target
                self.onPageChange(slide.target)
            }
            self.slide = nil
            self.isAnimating = false
        }
    }
}
