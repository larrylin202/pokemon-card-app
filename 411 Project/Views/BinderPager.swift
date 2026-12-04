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

/// How the binder moves between pages, like a real binder viewed one page at a time.
///
/// A leaf carries a right-hand page on its front and the next left-hand page on its back:
/// [1 | 2], [3 | 4], [5 | 6]… (zero-based: [0 | 1], [2 | 3]…). The open binder shows
/// spreads: 1 alone, then 2 and 3, then 4 and 5…
/// - Forward from a right-hand page turns its leaf: a curl that shows the next page on the
///   back of the turning leaf, then lands on that next page.
/// - Within a spread, between the left and right page: a slide.
/// - Back from a left-hand page turns its leaf back: a curl that shows the previous page on
///   the back of the turning leaf, then lands on that previous page.
enum BinderTurn {
    /// The page a swipe leads to, or nil at either end of the binder.
    static func next(from page: Int, forward: Bool, pageCount: Int) -> Int? {
        let target = forward ? page + 1 : page - 1
        return (0..<pageCount).contains(target) ? target : nil
    }

    /// Whether going from `page` in that direction turns a leaf (a curl) rather than a slide.
    static func isCurl(from page: Int, forward: Bool) -> Bool {
        let isRight = BinderPageSide(pageIndex: page) == .right
        return forward == isRight
    }
}

// MARK: - Add page indicator

/// A circle with a plus that fills while held; when full, a page is added.
struct AddPageIndicator: View {
    static let holdDuration = 0.6
    var progress: Double

    var body: some View {
        ZStack {
            Circle().fill(.regularMaterial)
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(progress >= 1 ? Color.accentColor : Color.primary)
        }
        .frame(width: 56, height: 56)
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        .accessibilityLabel("Add page")
    }
}

@Observable
final class AddPageIndicatorModel {
    var progress = 0.0
}

private struct AddPageIndicatorHost: View {
    let model: AddPageIndicatorModel
    var body: some View { AddPageIndicator(progress: model.progress) }
}

// MARK: - SwiftUI wrapper

/// Pages through a binder: page curls where a leaf is turned, slides within an open spread.
struct BinderPager<Page: View>: UIViewControllerRepresentable {
    let pageCount: Int
    @Binding var currentPage: Int
    let container: ModelContainer
    /// Called when the user pulls past the last page and holds.
    var onAddPage: (() -> Void)?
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
        controller.onAddPage = onAddPage
        controller.update(pageCount: pageCount, target: currentPage)
    }
}

// MARK: - UIKit controller

/// Shows the binder one page at a time, turning leaves with UIKit's interactive page curl.
///
/// Right-hand pages live in `curl`, as the fronts of double-sided leaves whose backs are
/// copies of the left-hand pages: [0 | 1] [2 | 3] … A forward swipe from a right-hand page
/// lifts it away to the left, showing the next page on its back and the right-hand page after
/// that underneath; then the next page slides in from the left.
///
/// Left-hand pages live in `backCurl`, a second page curl with its spine on the right, so
/// its leaves lift away to the right: [1 | 0] [3 | 2] … A swipe back from a left-hand page lifts it away to
/// the right, showing the previous page on its back and the left-hand page before that
/// underneath; then the previous page slides in from the right. `backCurl` sits in `leftBox`
/// over `curl`, which keeps the facing right-hand page ready underneath for slides.
///
/// Two UIKit quirks are guarded against:
/// - a curl swipe toward a side with no page throws an exception, so a curl swipe may only
///   start when there is a page to curl to;
/// - a very fast flick can start a curl that UIKit never reports as finished, so the binder
///   settles itself shortly after the finger lifts if UIKit stays silent.
final class BinderPagerController: UIViewController, UIPageViewControllerDataSource,
                                   UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    var pageBuilder: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
    var onPageChange: (Int) -> Void = { _ in }
    var onAddPage: (() -> Void)?

    // Right-hand pages.
    private let curl = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
    private var hosts: [UIHostingController<AnyView>] = []
    /// Copies of left-hand pages, printed on the backs of the leaves.
    private var copies: [Int: UIHostingController<AnyView>] = [:]
    /// Blank backs (a last right-hand page has nothing behind it) and the blank right-hand
    /// page beside a last left-hand page.
    private var blankBacks: [Int: UIViewController] = [:]
    private lazy var blankFront = makeBlank()
    private lazy var blankFrontBack = makeBlank()

    // Left-hand pages, in a curl whose leaves turn on the right edge.
    private let backCurl = UIPageViewController(
        transitionStyle: .pageCurl, navigationOrientation: .horizontal,
        options: [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.max.rawValue)])
    private let leftBox = UIView()
    private var backFronts: [Int: UIHostingController<AnyView>] = [:]
    private var backBacks: [Int: UIHostingController<AnyView>] = [:]
    /// The inside of the front cover, under page 2 when it is turned back.
    private lazy var coverFront = makeBlank()
    private lazy var coverBack = makeBlank()
    private var leftShown = false

    private var current = 0
    private var isAnimating = false
    private var slide: SlideState?
    /// Bumped for every curl, so a late callback can't end a newer turn.
    private var curlToken = 0
    /// The page a swipe-driven curl started from, which curl it is in, and whether UIKit
    /// started one.
    private var curlFrom = 0
    private var curlIsBack = false
    private var curlStartedForSwipe = false
    /// A curl UIKit started from a swipe that hasn't settled yet.
    private var swipeCurlActive = false
    /// Page turns asked for while another was still animating (+ forward, - back).
    private var pendingSteps = 0
    private let maxPendingSteps = 3

    /// What this controller's own pan is doing.
    private enum PanMode {
        case none
        case slide                  // moves between the two pages of a spread, following the finger
        case addPage                // pulling past the last page
        case queue(forward: Bool)   // a page is still turning; this swipe runs after it
    }
    private var panMode = PanMode.none
    private var curlPans: [UIPanGestureRecognizer] = []
    private var backCurlPans: [UIPanGestureRecognizer] = []
    private let turnDistance: CGFloat = 40
    private let flickSpeed: CGFloat = 250
    private let slideDuration = 0.25

    private let addModel = AddPageIndicatorModel()
    private lazy var addHost: UIHostingController<AddPageIndicatorHost> = {
        let host = UIHostingController(rootView: AddPageIndicatorHost(model: addModel))
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        host.view.alpha = 0
        return host
    }()
    private var addHold: DispatchWorkItem?
    private let addThreshold: CGFloat = 80
    private let addMaxReveal: CGFloat = 120

    private struct SlideState {
        let target: Int
        let forward: Bool
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.clipsToBounds = true

        // The add-page circle sits under the pages, revealed as the last page is pulled left.
        addChild(addHost)
        view.addSubview(addHost.view)
        addHost.didMove(toParent: self)

        curl.isDoubleSided = true
        addChild(curl)
        curl.view.frame = view.bounds
        curl.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curl.view.backgroundColor = .clear
        view.addSubview(curl.view)
        curl.didMove(toParent: self)
        curl.dataSource = self
        curl.delegate = self

        leftBox.frame = view.bounds
        leftBox.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        leftBox.isHidden = true
        view.addSubview(leftBox)
        backCurl.isDoubleSided = true
        addChild(backCurl)
        backCurl.view.backgroundColor = .clear
        backCurl.view.frame = leftBox.bounds
        backCurl.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        leftBox.addSubview(backCurl.view)
        backCurl.didMove(toParent: self)
        backCurl.dataSource = self
        backCurl.delegate = self

        for (pager, isBack) in [(curl, false), (backCurl, true)] {
            for recognizer in pager.gestureRecognizers {
                if let pan = recognizer as? UIPanGestureRecognizer {
                    if !isBack {
                        // On the container, so the left-hand pages above don't hide it.
                        view.addGestureRecognizer(pan)
                    }
                    pan.delegate = self
                    pan.addTarget(self, action: #selector(curlPanChanged(_:)))
                    if isBack { backCurlPans.append(pan) } else { curlPans.append(pan) }
                } else {
                    // Let taps near the edges reach the slots; swipes still turn pages.
                    recognizer.isEnabled = false
                }
            }
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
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
            hosts = (0..<pageCount).map { makeHost(page: $0) }
            copies = [:]
            blankBacks = [:]
            backFronts = [:]
            backBacks = [:]
            current = firstBuild ? target : min(current, pageCount - 1)
            showStill(current)
        } else {
            for (index, host) in hosts.enumerated() { host.rootView = pageBuilder(index) }
            for (index, copy) in copies { copy.rootView = pageBuilder(index) }
            for (index, host) in backFronts { host.rootView = pageBuilder(index) }
            for (index, host) in backBacks { host.rootView = pageBuilder(index) }
        }

        guard target != current, !isBusy else { return }
        go(to: target)
    }

    private func makeHost(page: Int) -> UIHostingController<AnyView> {
        let host = UIHostingController(rootView: pageBuilder(page))
        host.view.backgroundColor = .systemBackground
        return host
    }

    private func makeBlank() -> UIViewController {
        let blank = UIViewController()
        blank.view.backgroundColor = .systemBackground
        return blank
    }

    // MARK: Leaves

    private func isRight(_ page: Int) -> Bool { BinderPageSide(pageIndex: page) == .right }

    /// The right-hand page in `curl` while `page` is on screen: the page itself, or for a
    /// left-hand page the page facing it (blank when the binder ends on a left page).
    private func frontIndex(for page: Int) -> Int { isRight(page) ? page : page + 1 }

    private func front(_ index: Int) -> UIViewController {
        index < hosts.count ? hosts[index] : blankFront
    }

    /// The back of the leaf whose front is right-hand page `index`.
    private func back(ofFront index: Int) -> UIViewController {
        if index >= hosts.count { return blankFrontBack }
        let left = index + 1
        guard left < hosts.count else {
            if let blank = blankBacks[index] { return blank }
            let blank = makeBlank()
            blankBacks[index] = blank
            return blank
        }
        if let copy = copies[left] { return copy }
        let copy = makeHost(page: left)
        copies[left] = copy
        return copy
    }

    /// Which right-hand page (or the blank one) a controller is the front of.
    private func frontIndex(of controller: UIViewController) -> Int? {
        if controller === blankFront { return hosts.count }
        return hosts.firstIndex { $0 === controller }
    }

    /// Left-hand page `page` as a front in `backCurl`; below page 2, the inside cover.
    private func backFront(_ page: Int) -> UIViewController {
        guard page >= 1 else { return coverFront }
        if let host = backFronts[page] { return host }
        let host = makeHost(page: page)
        backFronts[page] = host
        return host
    }

    /// The back of left-hand page `page`'s leaf in `backCurl`: the right-hand page before it.
    private func backBack(ofFront page: Int) -> UIViewController {
        guard page >= 1 else { return coverBack }
        let right = page - 1
        if let host = backBacks[right] { return host }
        let host = makeHost(page: right)
        backBacks[right] = host
        return host
    }

    /// Puts `page` on screen without animating.
    private func showStill(_ page: Int) {
        curl.setViewControllers([front(frontIndex(for: page))], direction: .forward, animated: false)
        if isRight(page) { hideLeft() } else { showLeft(page) }
    }

    /// Shows left-hand page `page` over the curl, `x` points from its place.
    private func showLeft(_ page: Int, x: CGFloat = 0) {
        backCurl.setViewControllers([backFront(page)], direction: .forward, animated: false)
        leftBox.transform = CGAffineTransform(translationX: x, y: 0)
        leftBox.isHidden = false
        leftShown = true
    }

    private func hideLeft() {
        leftBox.isHidden = true
        leftBox.transform = .identity
        leftShown = false
    }

    // MARK: Page curls (UIPageViewController)

    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        if pvc === backCurl {
            // [1 | 0] [3 | 2] … then the inside cover.
            if let page = backFronts.first(where: { $0.value === vc })?.key {
                return backBack(ofFront: page)
            }
            if let right = backBacks.first(where: { $0.value === vc })?.key {
                return backFront(right - 1)     // the left-hand page beneath
            }
            if vc === coverFront { return coverBack }
            return nil
        }
        if let index = frontIndex(of: vc) {
            return back(ofFront: index)
        }
        if let left = copies.first(where: { $0.value === vc })?.key {
            return front(left + 1)                  // the right-hand page beneath
        }
        return nil                                  // a blank back: nothing to curl onto
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        // `backCurl` turns its leaves the one way it has, whichever way UIKit names it;
        // `curl` never turns back (the swipe for that belongs to `backCurl`).
        pvc === backCurl ? pageViewController(pvc, viewControllerAfter: vc) : nil
    }

    func pageViewController(_ pvc: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        isAnimating = true
        swipeCurlActive = true
        curlStartedForSwipe = true
        curlToken += 1
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        settleAfterCurl()
    }

    /// A swipe-driven curl is over: read where UIKit landed and carry on.
    private func settleAfterCurl() {
        guard swipeCurlActive, slide == nil else { return }
        swipeCurlActive = false
        curlToken += 1   // settled: the watchdog finds nothing left to do

        if curlIsBack {
            if backCurl.viewControllers?.first === backFront(curlFrom) {
                // Let go before the leaf turned: back where it started.
                isAnimating = false
                runPending()
            } else {
                slideInPrevious(from: curlFrom)
            }
            return
        }

        let shown = curl.viewControllers?.first.flatMap { frontIndex(of: $0) } ?? frontIndex(for: curlFrom)
        if shown == frontIndex(for: curlFrom) {
            isAnimating = false
            runPending()
        } else {
            // Turned forward: land on the page on the back of the leaf just turned.
            current = min(shown - 1, hosts.count - 1)
            onPageChange(current)
            revealLeft(current)
        }
    }

    /// After a leaf turns forward, the left-hand page on its back slides in from the left,
    /// pushing the page beneath off to the right, then the next queued turn runs.
    private func revealLeft(_ page: Int) {
        isAnimating = true
        let width = view.bounds.width
        showLeft(page, x: -width)
        UIView.animate(withDuration: slideDuration, delay: 0, options: [.curveEaseOut]) {
            self.leftBox.transform = .identity
            self.curl.view.transform = CGAffineTransform(translationX: width, y: 0)
        } completion: { _ in
            self.curl.view.transform = .identity
            guard self.slide == nil else { return }
            self.isAnimating = false
            self.runPending()
        }
    }

    /// After left-hand page `left` turns back, the right-hand page on its back slides in from
    /// the right, pushing the page beneath off to the left, then the next queued turn runs.
    private func slideInPrevious(from left: Int) {
        isAnimating = true
        let target = left - 1
        let width = view.bounds.width
        curl.setViewControllers([front(target)], direction: .forward, animated: false)
        curl.view.transform = CGAffineTransform(translationX: width, y: 0)
        current = target
        onPageChange(target)
        UIView.animate(withDuration: slideDuration, delay: 0, options: [.curveEaseOut]) {
            self.leftBox.transform = CGAffineTransform(translationX: -width, y: 0)
            self.curl.view.transform = .identity
        } completion: { _ in
            self.hideLeft()
            guard self.slide == nil else { return }
            self.isAnimating = false
            self.runPending()
        }
    }

    /// Watches UIKit's curl swipes, to settle when one goes quiet and to turn the page for a
    /// flick too quick for UIKit to start a curl.
    @objc private func curlPanChanged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .ended, .cancelled, .failed:
            let vx = pan.velocity(in: view).x
            let dx = pan.translation(in: view).x
            let ended = pan.state == .ended
            let token = curlToken
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.curlStartedForSwipe, !self.isBusy else { return }
                if ended && abs(vx) > self.flickSpeed && abs(dx) > 8 {
                    self.request(step: vx < 0 ? 1 : -1)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, token == self.curlToken else { return }
                self.settleAfterCurl()
            }
        default:
            break
        }
    }

    // MARK: Turning pages from code

    private var isBusy: Bool { isAnimating || slide != nil }

    /// Moves to any page, animating like a swipe would where it can.
    private func go(to target: Int) {
        guard hosts.indices.contains(target), target != current else { return }
        let from = frontIndex(for: current), to = frontIndex(for: target)
        if from == to {
            // The two pages of one spread: a slide.
            beginSlide(to: target)
            finishSlide(commit: true)
            return
        }
        isAnimating = true
        curlToken += 1
        let token = curlToken

        if target == current - 1 && leftShown {
            // Back one page from a left-hand page: its leaf lifts away to the right, then the
            // page on its back slides in.
            let left = current
            backCurl.setViewControllers([backFront(left - 2), backBack(ofFront: left - 2)],
                                        direction: .forward, animated: true) { [weak self] _ in
                self?.backCurlEnded(token, left: left)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.backCurlEnded(token, left: left)
            }
            return
        }

        // Any other jump: turn the right-hand leaves, then show a left-hand target.
        hideLeft()
        current = target
        curl.setViewControllers([front(to), back(ofFront: to)], direction: to > from ? .forward : .reverse,
                                animated: true) { [weak self] _ in
            self?.curlEnded(token)
        }
        // Never stay stuck if UIKit doesn't call back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.curlEnded(token)
        }
    }

    private func curlEnded(_ token: Int) {
        guard token == curlToken, isAnimating, slide == nil else { return }
        curlToken += 1   // the fallback timer finds nothing left to do
        if !isRight(current) {
            revealLeft(current)
            return
        }
        isAnimating = false
        runPending()
    }

    private func backCurlEnded(_ token: Int, left: Int) {
        guard token == curlToken, isAnimating, slide == nil else { return }
        curlToken += 1
        slideInPrevious(from: left)
    }

    /// A page turn from a swipe: tells SwiftUI about the new page as well.
    private func turn(forward: Bool) {
        guard let target = BinderTurn.next(from: current, forward: forward, pageCount: hosts.count) else { return }
        go(to: target)
        if current == target { onPageChange(target) }
    }

    /// Turns now if nothing is moving, otherwise right after the turn in progress.
    private func request(step: Int) {
        if isBusy {
            // A swipe the other way cancels what was queued.
            pendingSteps = (pendingSteps == 0 || (pendingSteps > 0) == (step > 0))
                ? max(-maxPendingSteps, min(maxPendingSteps, pendingSteps + step))
                : 0
        } else {
            turn(forward: step > 0)
        }
    }

    private func runPending() {
        guard pendingSteps != 0 else { return }
        let forward = pendingSteps > 0
        pendingSteps -= forward ? 1 : -1
        // At either end of the binder, drop the rest.
        guard BinderTurn.next(from: current, forward: forward, pageCount: hosts.count) != nil else {
            pendingSteps = 0
            return
        }
        turn(forward: forward)
    }

    // MARK: Swipes

    /// Whether this swipe is a leaf turn UIKit can curl from the page on screen.
    private func canCurl(forward: Bool) -> Bool {
        BinderTurn.isCurl(from: current, forward: forward)
            && BinderTurn.next(from: current, forward: forward, pageCount: hosts.count) != nil
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        guard abs(velocity.x) > abs(velocity.y) else { return false }
        let forward = velocity.x < 0

        let isCurlPan = curlPans.contains { $0 === pan }
        let isBackCurlPan = backCurlPans.contains { $0 === pan }
        if isCurlPan || isBackCurlPan {
            // UIKit's curls: forward from a right-hand page in `curl`, back from a left-hand
            // page in `backCurl`, only with a page to land on and never during another turn.
            guard !isBusy, canCurl(forward: forward), forward == isCurlPan,
                  isBackCurlPan == leftShown else { return false }
            curlStartedForSwipe = false
            curlFrom = current
            curlIsBack = isBackCurlPan
            return true
        }
        // Our own pan takes everything the curls don't: slides, the add-page pull, and
        // swipes made while a page is still turning.
        return isBusy || !canCurl(forward: forward)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let width = view.bounds.width
        let dx = pan.translation(in: view).x
        let vx = pan.velocity(in: view).x

        switch pan.state {
        case .began:
            let forward = vx != 0 ? vx < 0 : dx < 0
            if isBusy {
                panMode = .queue(forward: forward)
            } else if forward && current == hosts.count - 1 {
                panMode = onAddPage == nil ? .none : .addPage
                if onAddPage != nil { beginAddPull() }
            } else if !BinderTurn.isCurl(from: current, forward: forward),
                      let target = BinderTurn.next(from: current, forward: forward, pageCount: hosts.count) {
                panMode = .slide
                beginSlide(to: target)
            } else {
                panMode = .none
            }

        case .changed:
            switch panMode {
            case .slide:
                guard let slide else { return }
                layoutSlide(offset: slide.forward ? min(0, max(-width, dx)) : max(0, min(width, dx)))
            case .addPage:
                layoutAddPull(pull: max(0, -dx))
            case .queue(let forward):
                if (forward ? -dx : dx) > turnDistance {
                    panMode = .none
                    request(step: forward ? 1 : -1)
                }
            case .none:
                break
            }

        case .ended, .cancelled, .failed:
            let ended = pan.state == .ended
            switch panMode {
            case .slide:
                guard let slide else { break }
                let progress = abs(dx) / max(width, 1)
                let flicked = slide.forward ? vx < -flickSpeed : vx > flickSpeed
                finishSlide(commit: ended && (progress > 0.3 || flicked))
            case .addPage:
                // Let go before the circle filled: no new page.
                addHold?.cancel()
                addHold = nil
                endAddPull(then: nil)
            case .queue(let forward):
                // A quick flick that ended before moving far.
                let moved = forward ? -dx : dx
                let speed = forward ? -vx : vx
                if ended && moved > 8 && speed > flickSpeed {
                    request(step: forward ? 1 : -1)
                }
            case .none:
                break
            }
            panMode = .none

        default:
            break
        }
    }

    // MARK: Pull past the last page to add one

    private func beginAddPull() {
        isAnimating = true
        addModel.progress = 0
        layoutAddPull(pull: 0)
    }

    private func layoutAddPull(pull: CGFloat) {
        // Follows the finger up to `addMaxReveal`, then resists.
        let reveal = pull <= addMaxReveal ? pull : addMaxReveal + (pull - addMaxReveal) * 0.15
        let shift = CGAffineTransform(translationX: -reveal, y: 0)
        curl.view.transform = shift
        leftBox.transform = shift
        addHost.view.center = CGPoint(x: view.bounds.width - reveal / 2, y: view.bounds.midY)
        addHost.view.alpha = min(1, reveal / addThreshold)

        if reveal >= addThreshold {
            guard addHold == nil else { return }
            // Pulled far enough: hold while the circle fills.
            withAnimation(.linear(duration: AddPageIndicator.holdDuration)) { addModel.progress = 1 }
            let work = DispatchWorkItem { [weak self] in self?.commitAddPage() }
            addHold = work
            DispatchQueue.main.asyncAfter(deadline: .now() + AddPageIndicator.holdDuration, execute: work)
        } else if addHold != nil {
            addHold?.cancel()
            addHold = nil
            withAnimation(.easeOut(duration: 0.15)) { addModel.progress = 0 }
        }
    }

    private func commitAddPage() {
        addHold = nil
        panMode = .none   // the rest of this pan does nothing
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        endAddPull { [weak self] in self?.onAddPage?() }
    }

    /// Springs the last page back into place, then runs `completion`.
    private func endAddPull(then completion: (() -> Void)?) {
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
            self.curl.view.transform = .identity
            self.leftBox.transform = .identity
            self.addHost.view.alpha = 0
            self.addHost.view.center.x = self.view.bounds.width + 32
        } completion: { _ in
            self.addModel.progress = 0
            self.isAnimating = false
            self.pendingSteps = 0
            completion?()
        }
    }

    // MARK: Slides within a spread

    /// Starts moving between the two pages of a spread. Back from a right-hand page, the
    /// left page slides in over it; forward from a left-hand page, it slides away.
    private func beginSlide(to target: Int) {
        let forward = target > current
        if forward {
            // The left page leaves to the left; the right page follows it in.
            if !leftShown { showLeft(current) }
            curl.view.transform = CGAffineTransform(translationX: view.bounds.width, y: 0)
        } else {
            showLeft(target, x: -view.bounds.width)
        }
        slide = SlideState(target: target, forward: forward)
        isAnimating = true
    }

    /// `offset` is how far the outgoing page has moved: negative going forward, positive going back.
    private func layoutSlide(offset: CGFloat) {
        guard let slide else { return }
        let width = view.bounds.width
        if slide.forward {
            leftBox.transform = CGAffineTransform(translationX: offset, y: 0)
            curl.view.transform = CGAffineTransform(translationX: width + offset, y: 0)
        } else {
            curl.view.transform = CGAffineTransform(translationX: offset, y: 0)
            leftBox.transform = CGAffineTransform(translationX: -width + offset, y: 0)
        }
    }

    private func finishSlide(commit: Bool) {
        guard let slide else { return }
        let width = view.bounds.width
        let end: CGFloat = commit ? (slide.forward ? -width : width) : 0

        UIView.animate(withDuration: slideDuration, delay: 0, options: [.curveEaseOut]) {
            self.layoutSlide(offset: end)
        } completion: { _ in
            self.curl.view.transform = .identity
            if commit {
                self.current = slide.target
                self.onPageChange(slide.target)
            }
            // A left-hand page on screen stays; otherwise it goes.
            if self.isRight(self.current) {
                self.hideLeft()
            } else {
                self.leftBox.transform = .identity
            }
            self.slide = nil
            self.isAnimating = false
            self.runPending()
        }
    }
}
