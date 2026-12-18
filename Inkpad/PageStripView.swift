import Combine
import PencilKit
import UIKit

/// The notebook on screen: pages side by side, swiped sideways one at a time, each zoomable
/// from "fit page" to 4×.
///
/// Zoom lives only here (see docs/notebooks.md, "Keep zoom behind one boundary"). Each page
/// sits in its own zooming scroll view (`PageSlotView`) inside a sideways paging scroll view
/// (`PagerScrollView`). Pages and canvases keep their unzoomed size; the scroll views scale
/// them. Page-level code works in page coordinates and never reads the zoom.
///
/// Input: the Pencil edits, fingers navigate. Every scroll view takes finger touches only,
/// and navigation is ignored while the Pencil is down (plus a short grace period) or while
/// a palm-sized contact is on the glass.
@MainActor
final class PageStripView: UIView, UIScrollViewDelegate {
    enum Layout {
        /// Space between pages while swiping.
        static let gap: CGFloat = 24
        static let margin: CGFloat = 16
        /// Room for the floating toolbar above the page at fit, below the safe area.
        static let toolbarReserve: CGFloat = 74
        static let maxZoomOverFit: CGFloat = 4
        /// How far past the first or last page a swipe must pull to create a page.
        static let addPageOverscroll: CGFloat = 110
        /// How long a page added by pulling takes to slide into place.
        static let addPageSlideDuration: TimeInterval = 0.45
    }

    /// The end of the notebook a pull adds a page at.
    enum Edge { case start, end }

    var onCurrentPageChange: ((Int) -> Void)?
    /// A pull past the last page asks for a page at the end.
    var onAddPage: (() -> Void)?
    /// A pull before the first page asks for a page at the start.
    var onInsertPageAtStart: (() -> Void)?
    var onNavigationBegan: (() -> Void)?

    let overlay = EditorInteractionView()
    private let pager = PagerScrollView()
    private let touches = StripTouchObserver()
    private let startIndicator = AddPageIndicator()
    private let endIndicator = AddPageIndicator()
    private let pencilInteraction = UIPencilInteraction()
    private var slots: [PageSlotView] = []
    private(set) var currentIndex = 0
    private var laidOutSize = CGSize.zero
    private var laidOutTopReserve: CGFloat = -1
    /// Set while scrolling to a page in code, so the pages passed on the way aren't reported.
    private var scrollingToPage = false
    private var dragStartIndex: Int?
    private var suppressScrollCommit = false
    private var addHold: Task<Void, Never>?
    private var holdPosition: CGFloat?
    private var addedDuringDrag = false
    /// Set from a successful hold until the new page has slid into place. While set, the
    /// "+" stays as it is so it can fade out under the arriving page.
    private var addSlide: Edge?
    private var awaitingAddedPage = false
    private var addSlideFallback: Task<Void, Never>?
    /// The edge whose "+" is pulled far enough to add a page by holding, if any.
    private var armedEdge: Edge? {
        didSet {
            guard armedEdge != oldValue else { return }
            startIndicator.isArmed = armedEdge == .start
            endIndicator.isArmed = armedEdge == .end
            if armedEdge != nil { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        }
    }

    var currentPage: PageModel? { slots.indices.contains(currentIndex) ? slots[currentIndex].page : nil }
    private var slotStride: CGFloat { bounds.width + Layout.gap }
    private var topReserve: CGFloat { (window?.safeAreaInsets.top ?? safeAreaInsets.top) + Layout.toolbarReserve }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.90, green: 0.90, blue: 0.88, alpha: 1)
        pager.delegate = self
        pager.navigationGate = touches
        addSubview(pager)
        pager.addSubview(startIndicator)
        pager.addSubview(endIndicator)
        addSubview(overlay)
        addInteraction(pencilInteraction)

        touches.onPencilBegan = { [weak self] touch in self?.overlay.pencilBegan(touch) }
        touches.onPencilMoved = { [weak self] touch in self?.overlay.pencilMoved(touch) }
        touches.onPencilEnded = { [weak self] touch in self?.overlay.pencilEnded(touch) }
        touches.onPencilCancelled = { [weak self] in self?.overlay.pencilCancelled() }
        touches.onNavigationBlocked = { [weak self] pencil in self?.cancelNavigation(pencil: pencil) }
        addGestureRecognizer(touches)

        isAccessibilityElement = true
        accessibilityIdentifier = "pageStrip"
        accessibilityLabel = "Notebook page"
        accessibilityTraits = .adjustable
    }

    convenience init(pencilDelegate: UIPencilInteractionDelegate) {
        self.init(frame: .zero)
        pencilInteraction.delegate = pencilDelegate
    }

    // VoiceOver: swipe up or down to turn pages.
    override func accessibilityIncrement() { turnPage(by: 1) }
    override func accessibilityDecrement() { turnPage(by: -1) }

    private func turnPage(by delta: Int) {
        let index = currentIndex + delta
        guard slots.indices.contains(index) else { return }
        show(page: index, animated: false)
        onCurrentPageChange?(index)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Pages

    /// Shows these pages, keeping the page views (and their zoom) of pages already shown.
    /// Scrolls to `current` if it isn't the page on screen (a new page, or undo elsewhere).
    func update(pages: [PageModel], current: Int) {
        if pages.map(\.id) != slots.map(\.page.id) {
            let slideEdge = awaitingAddedPage ? addSlide : nil
            awaitingAddedPage = false
            addSlideFallback?.cancel()
            let oldIndex = currentIndex
            let oldOffset = pager.contentOffset.x
            let oldIndicatorX = slideEdge.map { indicator(for: $0).center.x }
            // Keep the page on screen where it is (a reorder or a page added elsewhere just
            // moves the pages around it); if it was removed, go straight to the new current page.
            let shownID = slots.indices.contains(currentIndex) ? slots[currentIndex].page.id : nil
            let existing = Dictionary(uniqueKeysWithValues: slots.map { ($0.page.id, $0) })
            for slot in slots where !pages.contains(where: { $0.id == slot.page.id }) {
                slot.pageView.setLive(false)
                slot.removeFromSuperview()
            }
            slots = pages.map { page in
                if let slot = existing[page.id] { return slot }
                let slot = PageSlotView(pageView: PageView(page: page))
                slot.navigationGate = touches
                slot.delegate = self
                pager.addSubview(slot)
                return slot
            }
            if let shownID, let index = pages.firstIndex(where: { $0.id == shownID }) {
                currentIndex = index
            } else {
                currentIndex = min(max(current, 0), slots.count - 1)
            }
            layoutPages()
            if let slideEdge, let oldIndicatorX, slots.indices.contains(current), current != currentIndex {
                // Pages before the one on screen shift everything by whole pages.
                let shift = CGFloat(currentIndex - oldIndex) * slotStride
                slideToAddedPage(current, edge: slideEdge, fromOffset: oldOffset + shift,
                                 indicatorX: oldIndicatorX + shift)
                return
            }
            if slideEdge != nil { finishAddSlide() }
        }
        guard slots.indices.contains(current), current != currentIndex else { return }
        show(page: current, animated: window != nil)
    }

    /// Slides from where a pull left the strip onto the page it added. The view starts
    /// exactly where it was, the new page fades in over the "+", then settles without
    /// overshooting.
    private func slideToAddedPage(_ index: Int, edge: Edge, fromOffset: CGFloat, indicatorX: CGFloat) {
        let indicator = indicator(for: edge)
        let slot = slots[index]
        pager.contentOffset = CGPoint(x: fromOffset, y: 0)
        indicator.center.x = indicatorX
        slot.alpha = 0
        scrollingToPage = true
        currentIndex = index
        resetZoom(except: nil)
        refreshLivePages()
        pageDidChange()
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else {
            pager.contentOffset = CGPoint(x: CGFloat(index) * slotStride, y: 0)
            slot.alpha = 1
            finishAddSlide()
            return
        }
        UIView.animate(withDuration: Layout.addPageSlideDuration, delay: 0, usingSpringWithDamping: 1,
                       initialSpringVelocity: 0, options: [.beginFromCurrentState]) {
            self.pager.contentOffset = CGPoint(x: CGFloat(index) * self.slotStride, y: 0)
            slot.alpha = 1
            indicator.alpha = 0
        } completion: { _ in
            slot.alpha = 1
            self.finishAddSlide()
        }
    }

    private func finishAddSlide() {
        addSlide = nil
        awaitingAddedPage = false
        addSlideFallback?.cancel()
        scrollingToPage = false
        armedEdge = nil
        positionAddIndicators()
        updateAddIndicator()
        resetZoom(except: currentIndex)
    }

    /// The notebook didn't add the page (it could not be saved): go back to the page on screen.
    private func abandonAddSlide() {
        guard awaitingAddedPage else { return }
        finishAddSlide()
        show(page: currentIndex, animated: window != nil)
    }

    private func indicator(for edge: Edge) -> AddPageIndicator {
        edge == .start ? startIndicator : endIndicator
    }

    private func show(page index: Int, animated: Bool) {
        currentIndex = index
        resetZoom(except: nil)
        refreshLivePages()
        let target = CGPoint(x: CGFloat(index) * slotStride, y: 0)
        if animated && pager.contentOffset != target {
            scrollingToPage = true
            pager.setContentOffset(target, animated: true)
        } else {
            pager.contentOffset = target
        }
        pageDidChange()
    }

    /// The visible page and one on each side get a live canvas; others show paper only.
    private func refreshLivePages() {
        for (index, slot) in slots.enumerated() {
            slot.pageView.setLive(abs(index - currentIndex) <= 1)
        }
    }

    private func resetZoom(except keep: Int?) {
        for (index, slot) in slots.enumerated() where index != keep { slot.fitPage() }
    }

    private func pageDidChange() {
        accessibilityValue = "Page \(currentIndex + 1) of \(slots.count)"
        overlay.pageView = slots.indices.contains(currentIndex) ? slots[currentIndex].pageView : nil
        updateVisibleRect()
        overlay.setNeedsDisplay()
    }

    private func updateVisibleRect() {
        guard slots.indices.contains(currentIndex) else { return }
        let slot = slots[currentIndex]
        let screen = CGRect(x: 0, y: topReserve, width: bounds.width, height: max(1, bounds.height - topReserve))
        let visible = convert(screen, to: slot.pageView).intersection(slot.pageView.bounds)
        slot.page.visibleRect = visible.isNull ? slot.pageView.bounds : visible
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        overlay.frame = bounds
        guard bounds.size != laidOutSize || topReserve != laidOutTopReserve else { return }
        layoutPages()
    }

    /// Lays pages out for the window size, fitting every page and keeping the current one.
    private func layoutPages() {
        guard bounds.width > 0 else { return }
        laidOutSize = bounds.size
        laidOutTopReserve = topReserve
        pager.frame = CGRect(x: 0, y: 0, width: slotStride, height: bounds.height)
        pager.contentSize = CGSize(width: CGFloat(slots.count) * slotStride, height: bounds.height)
        for (index, slot) in slots.enumerated() {
            slot.frame = CGRect(x: CGFloat(index) * slotStride, y: 0, width: bounds.width, height: bounds.height)
            slot.topReserve = topReserve
            slot.fitPage()
        }
        positionAddIndicators()
        pager.contentOffset = CGPoint(x: CGFloat(currentIndex) * slotStride, y: 0)
        refreshLivePages()
        pageDidChange()
    }

    private func positionAddIndicators() {
        let y = topReserve + (bounds.height - topReserve) / 2
        startIndicator.center = CGPoint(x: -Layout.addPageOverscroll / 2, y: y)
        endIndicator.center = CGPoint(x: CGFloat(slots.count) * slotStride + Layout.addPageOverscroll / 2 - Layout.gap, y: y)
    }

    // MARK: UIScrollViewDelegate (pager and page slots)

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        (scrollView as? PageSlotView)?.pageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        (scrollView as? PageSlotView)?.centerPage()
        afterPageMoved()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        onNavigationBegan?()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if scrollView === pager {
            // UIKit may interrupt an animated page turn with a finger drag.
            scrollingToPage = false
            dragStartIndex = currentIndex
            addedDuringDrag = false
        }
        onNavigationBegan?()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager else { afterPageMoved(); return }
        afterPageMoved()
        updateAddIndicator()
        guard !scrollingToPage, !suppressScrollCommit, slotStride > 0, !slots.isEmpty else { return }
        let index = min(max(Int((pager.contentOffset.x / slotStride).rounded()), 0), slots.count - 1)
        guard index != currentIndex else { return }
        currentIndex = index
        refreshLivePages()
        pageDidChange()
        onCurrentPageChange?(index)
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === pager else { return }
        cancelAddHold()
        dragStartIndex = nil
        if addedDuringDrag, slots.indices.contains(currentIndex) {
            targetContentOffset.pointee.x = CGFloat(currentIndex) * slotStride
        }
        if addSlide == nil { armedEdge = nil }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pager else { return }
        dragStartIndex = nil
        // Every page change resets zoom to fit. Done once the swipe settles, so the page
        // being left doesn't jump while it is still on screen.
        resetZoom(except: currentIndex)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === pager else { return }
        scrollingToPage = false
        resetZoom(except: currentIndex)
    }

    private func afterPageMoved() {
        updateVisibleRect()
        if overlay.needsRedrawWhenPageMoves { overlay.setNeedsDisplay() }
    }

    /// Before the first page or past the last, a "+" appears; holding the pull creates a
    /// page at that end.
    private func updateAddIndicator() {
        guard addSlide == nil else { return }
        let startOverscroll = -pager.contentOffset.x
        let endOverscroll = pager.contentOffset.x - max(0, pager.contentSize.width - pager.bounds.width)
        startIndicator.alpha = min(1, max(0, startOverscroll / Layout.addPageOverscroll))
        endIndicator.alpha = min(1, max(0, endOverscroll / Layout.addPageOverscroll))
        let edge: Edge? = startOverscroll >= Layout.addPageOverscroll ? .start
            : endOverscroll >= Layout.addPageOverscroll ? .end : nil
        let eligible = !suppressScrollCommit && pager.isDragging && !addedDuringDrag
        armedEdge = eligible ? edge : nil
        guard armedEdge != nil else { cancelAddHold(); return }
        // A continuing pull is not a hold. Small offset noise does not restart the clock.
        if let holdPosition, abs(pager.contentOffset.x - holdPosition) < 3 { return }
        cancelAddHold()
        holdPosition = pager.contentOffset.x
        addHold = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.finishAddHold()
        }
    }

    private func cancelAddHold() {
        addHold?.cancel()
        addHold = nil
        holdPosition = nil
    }

    private func finishAddHold() {
        guard let edge = armedEdge, pager.isDragging, !addedDuringDrag,
              touches.blockReason(ignoringPalms: false) == nil else { return }
        cancelAddHold()
        addedDuringDrag = true
        dragStartIndex = nil
        // The page is earned: stop following the finger and hold the pull where it is, so
        // the new page can slide in from there (see `slideToAddedPage`).
        addSlide = edge
        awaitingAddedPage = true
        let offset = pager.contentOffset
        cancelActive(pager.panGestureRecognizer)
        pager.setContentOffset(offset, animated: false)
        addSlideFallback = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.abandonAddSlide()
        }
        switch edge {
        case .start: onInsertPageAtStart?()
        case .end: onAddPage?()
        }
    }

    private func cancelNavigation(pencil: Bool) {
        cancelAddHold()
        armedEdge = nil
        let restore = addedDuringDrag ? currentIndex : (dragStartIndex ?? currentIndex)
        suppressScrollCommit = true
        scrollingToPage = false
        cancelActive(pager.panGestureRecognizer)
        for slot in slots {
            cancelActive(slot.panGestureRecognizer)
            if slot.isDecelerating {
                slot.setContentOffset(slot.contentOffset, animated: false)
            }
            if pencil, let pinch = slot.pinchGestureRecognizer {
                cancelActive(pinch)
            }
        }
        if currentIndex != restore {
            currentIndex = restore
            refreshLivePages()
            pageDidChange()
            onCurrentPageChange?(restore)
        }
        pager.setContentOffset(CGPoint(x: CGFloat(restore) * slotStride, y: 0), animated: false)
        dragStartIndex = nil
        suppressScrollCommit = false
    }

    private func cancelActive(_ gesture: UIGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        gesture.isEnabled = false
        gesture.isEnabled = true
    }
}

// MARK: - Scroll views

/// Asked by the scroll views before fingers may pan or pinch.
@MainActor
protocol NavigationGate: AnyObject {
    /// Why fingers may not navigate right now, or nil. Pinches ignore palms: a palm doesn't
    /// pinch, and firmly placed fingers can be as large as a palm's edge.
    func blockReason(ignoringPalms: Bool) -> String?
}

extension NavigationGate {
    /// True (and logged in debug builds) when the gesture must not start.
    func refuses(_ gesture: String, ignoringPalms: Bool = false) -> Bool {
        guard let reason = blockReason(ignoringPalms: ignoringPalms) else { return false }
        #if DEBUG
        print("Inkpad navigation: \(gesture) refused, \(reason)")
        #endif
        return true
    }
}

/// The sideways pager. One page per screen width plus the gap.
final class PagerScrollView: UIScrollView {
    weak var navigationGate: NavigationGate?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isPagingEnabled = true
        alwaysBounceHorizontal = true
        alwaysBounceVertical = false
        isDirectionalLockEnabled = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        clipsToBounds = false
        // Pencil strokes must reach the canvas without the scroll view's touch delay.
        delaysContentTouches = false
        panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer, navigationGate?.refuses("page swipe") == true { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

/// One page's zooming scroll view. Zoom ranges from fit page to `maxZoomOverFit` × fit.
final class PageSlotView: UIScrollView {
    let pageView: PageView
    var page: PageModel { pageView.page }
    weak var navigationGate: NavigationGate?
    var topReserve: CGFloat = 0
    private(set) var fitZoom: CGFloat = 1
    private var margin: CGFloat { PageStripView.Layout.margin }

    init(pageView: PageView) {
        self.pageView = pageView
        super.init(frame: .zero)
        addSubview(pageView)
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        alwaysBounceHorizontal = false
        alwaysBounceVertical = false
        bouncesZoom = true
        isDirectionalLockEnabled = true
        delaysContentTouches = false
        decelerationRate = .normal
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        panGestureRecognizer.allowedTouchTypes = fingers
        pinchGestureRecognizer?.allowedTouchTypes = fingers
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinchGestureRecognizer, navigationGate?.refuses("pinch", ignoringPalms: true) == true { return false }
        if gestureRecognizer === panGestureRecognizer, navigationGate?.refuses("pan in page") == true { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// Zooms to fit the whole page in the window, below the toolbar, and centers it.
    func fitPage() {
        let size = page.size
        guard bounds.width > 0, size.width > 0 else { return }
        let available = CGSize(width: bounds.width - 2 * margin, height: bounds.height - topReserve - margin)
        fitZoom = max(0.01, min(available.width / size.width, available.height / size.height))
        minimumZoomScale = min(minimumZoomScale, fitZoom)
        maximumZoomScale = fitZoom * PageStripView.Layout.maxZoomOverFit
        zoomScale = fitZoom
        minimumZoomScale = fitZoom
        contentSize = pageView.frame.size
        centerPage()
        contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        pageView.updateGrid(pixelsPerPagePoint: fitZoom * traitCollection.displayScale)
    }

    /// Centers the page while it's smaller than the window, keeping it below the toolbar.
    func centerPage() {
        let size = CGSize(width: page.size.width * zoomScale, height: page.size.height * zoomScale)
        let horizontal = max(margin, (bounds.width - size.width) / 2)
        let vertical = max(0, (bounds.height - topReserve - margin - size.height) / 2)
        contentInset = UIEdgeInsets(top: topReserve + vertical, left: horizontal, bottom: margin + vertical, right: horizontal)
    }
}

// MARK: - Page view

/// One page in page coordinates: paper and its ruling, photos and, while live, the page's canvas.
final class PageView: UIView {
    let page: PageModel
    private let grid = CAShapeLayer()
    private var paperSubscription: AnyCancellable?
    private let photoLayer = UIView()
    private var photoViews: [UUID: UIImageView] = [:]
    private var shownPhotos: [PagePhoto] = []
    private var photoSubscription: AnyCancellable?

    static let paper = UIColor(red: 0.992, green: 0.986, blue: 0.968, alpha: 1)
    static let gridSpacing: CGFloat = 28
    static let gridColor = UIColor(red: 0.55, green: 0.64, blue: 0.72, alpha: 0.28)
    /// Lined paper: a wider spacing, like ruled paper, below a blank top margin.
    static let lineSpacing: CGFloat = 56
    static let lineTopMargin: CGFloat = 168
    static let dotSpacing: CGFloat = 42
    static let dotRadius: CGFloat = 2.2
    static let dotColor = UIColor(red: 0.45, green: 0.53, blue: 0.62, alpha: 0.55)

    init(page: PageModel) {
        self.page = page
        super.init(frame: CGRect(origin: .zero, size: page.size))
        backgroundColor = Self.paper
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.shadowPath = UIBezierPath(rect: bounds).cgPath

        grid.frame = bounds
        layer.addSublayer(grid)
        paperSubscription = page.$paper.sink { [weak self] paper in self?.showPaper(paper) }

        photoLayer.frame = bounds
        photoLayer.isUserInteractionEnabled = false
        addSubview(photoLayer)
        photoSubscription = page.$photos.sink { [weak self] photos in self?.show(photos) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Attaches or detaches the page's canvas. Only pages near the visible one are live.
    func setLive(_ live: Bool) {
        if live {
            let canvas = page.canvas
            show(page.photos)
            if canvas.superview !== self {
                canvas.frame = bounds
                addSubview(canvas)
            }
        } else {
            page.attachedCanvas?.removeFromSuperview()
            show([])
        }
    }

    /// Sets grid lines to one pixel wide at fit page. They then scale with zoom like the
    /// paper; a fixed one-pixel line rendered at fractional zoom looks smeared and faint.
    func updateGrid(pixelsPerPagePoint scale: CGFloat) {
        guard scale > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grid.lineWidth = 1 / scale
        CATransaction.commit()
    }

    private func showPaper(_ paper: PaperStyle) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grid.path = Self.paperPath(paper, size: page.size)
        // Dots are filled; lines are stroked.
        grid.fillColor = paper == .dotted ? Self.dotColor.cgColor : nil
        grid.strokeColor = paper == .dotted ? nil : Self.gridColor.cgColor
        CATransaction.commit()
    }

    /// Draws the paper's ruling into a context in page coordinates, for thumbnails and export.
    static func drawPaper(_ paper: PaperStyle, in cg: CGContext, size: CGSize, lineWidth: CGFloat) {
        guard paper != .blank else { return }
        cg.saveGState()
        cg.addPath(paperPath(paper, size: size))
        if paper == .dotted {
            cg.setFillColor(dotColor.cgColor)
            cg.fillPath()
        } else {
            cg.setStrokeColor(gridColor.cgColor)
            cg.setLineWidth(lineWidth)
            cg.strokePath()
        }
        cg.restoreGState()
    }

    /// The ruling in page coordinates. Dots are filled circles of `dotRadius`.
    static func paperPath(_ paper: PaperStyle, size: CGSize, dotRadius: CGFloat = dotRadius) -> CGPath {
        let path = CGMutablePath()
        switch paper {
        case .squared:
            var x = gridSpacing
            while x < size.width { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)); x += gridSpacing }
            var y = gridSpacing
            while y < size.height { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += gridSpacing }
        case .lined:
            var y = lineTopMargin
            while y < size.height - lineSpacing / 2 { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)); y += lineSpacing }
        case .dotted:
            var y = dotSpacing
            while y < size.height {
                var x = dotSpacing
                while x < size.width {
                    path.addEllipse(in: CGRect(x: x - dotRadius, y: y - dotRadius, width: 2 * dotRadius, height: 2 * dotRadius))
                    x += dotSpacing
                }
                y += dotSpacing
            }
        case .blank:
            break
        }
        return path
    }

    private func show(_ photos: [PagePhoto]) {
        let unchanged = shownPhotos.count == photos.count && zip(shownPhotos, photos).allSatisfy { pair in
            pair.0.id == pair.1.id && pair.0.frame == pair.1.frame && pair.0.image === pair.1.image
        }
        guard !unchanged else { return }
        shownPhotos = photos
        let ids = Set(photos.map(\.id))
        for (id, view) in photoViews where !ids.contains(id) { view.removeFromSuperview(); photoViews[id] = nil }
        for photo in photos {
            let view: UIImageView
            if let existing = photoViews[photo.id] { view = existing }
            else {
                view = UIImageView()
                view.contentMode = .scaleToFill
                view.clipsToBounds = true
                photoLayer.addSubview(view)
                photoViews[photo.id] = view
            }
            if view.image !== photo.image { view.image = photo.image }
            if view.frame != photo.frame { view.frame = photo.frame }
        }
        for view in photos.compactMap({ photoViews[$0.id] }) { photoLayer.bringSubviewToFront(view) }
    }
}

// MARK: - Touch observation

/// Watches every touch on the strip without taking part in gestures. It forwards Pencil
/// touches to the editing overlay and acts as the palm filter for navigation.
final class StripTouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate, NavigationGate {
    /// Finger contacts with a larger radius (points) are treated as a palm. iPads report
    /// `majorRadius` in steps of about 10.5 pt; a fingertip reads about 21 to 31, a firmly
    /// placed finger up to about 63. At 60, a 63 pt contact already counts as a palm: 70
    /// let palms through on a real iPad. A firmly pressed finger may then not swipe, but
    /// pinches ignore this filter, and a normal fingertip stays well below it.
    static let palmRadius: CGFloat = 60
    /// Navigation stays off this long after the Pencil lifts. 0.3 s was at the limit.
    static let pencilGrace: TimeInterval = 0.5

    var onPencilBegan: ((UITouch) -> Void)?
    var onPencilMoved: ((UITouch) -> Void)?
    var onPencilEnded: ((UITouch) -> Void)?
    var onPencilCancelled: (() -> Void)?
    /// True for Pencil, false for a palm. Palms leave pinch recognition alone.
    var onNavigationBlocked: ((Bool) -> Void)?

    private var active: [UITouch] = []
    private var pencil: UITouch?
    private var palms: [UITouch] = []
    private var pencilLifted: TimeInterval = -.infinity

    /// Touches that already ended never count, even if UIKit didn't report their end to us.
    func blockReason(ignoringPalms: Bool) -> String? {
        if let pencil, pencil.isOnGlass { return "Pencil is down" }
        if !ignoringPalms, let palm = palms.first(where: \.isOnGlass) { return "palm on glass (radius \(palm.majorRadius))" }
        let sinceLift = CACurrentMediaTime() - pencilLifted
        if sinceLift < Self.pencilGrace { return "Pencil lifted \(Int(sinceLift * 1000)) ms ago" }
        return nil
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    convenience init() { self.init(target: nil, action: nil) }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            active.append(touch)
            if touch.type == .pencil {
                if pencil == nil { pencil = touch; onNavigationBlocked?(true); onPencilBegan?(touch) }
            } else {
                notePossiblePalm(touch)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if touch === pencil { onPencilMoved?(touch) }
            // A contact can grow into a palm as the hand settles.
            else if touch.type != .pencil { notePossiblePalm(touch) }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if touch === pencil { pencil = nil; pencilLifted = CACurrentMediaTime(); onPencilEnded?(touch) }
            finish(touch)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            if touch === pencil { pencil = nil; pencilLifted = CACurrentMediaTime(); onPencilCancelled?() }
            finish(touch)
        }
    }

    private func notePossiblePalm(_ touch: UITouch) {
        guard touch.majorRadius > Self.palmRadius, !palms.contains(where: { $0 === touch }) else { return }
        palms.append(touch)
        onNavigationBlocked?(false)
        #if DEBUG
        print("Inkpad navigation: palm detected, radius \(touch.majorRadius)")
        #endif
    }

    private func finish(_ touch: UITouch) {
        active.removeAll { $0 === touch || !$0.isOnGlass }
        palms.removeAll { $0 === touch || !$0.isOnGlass }
        // Never recognizes; failing once all touches are up lets it start fresh next time.
        if active.isEmpty { state = .failed }
    }

    override func reset() {
        super.reset()
        active.removeAll()
        palms.removeAll()
        if pencil != nil { pencil = nil; pencilLifted = CACurrentMediaTime(); onPencilCancelled?() }
    }
}

private extension UITouch {
    var isOnGlass: Bool { phase != .ended && phase != .cancelled }
}

// MARK: - Add page indicator

/// The "+" that appears when pulling before the first page or past the last.
final class AddPageIndicator: UIView {
    private let icon = UIImageView()
    private let label = UILabel()

    var isArmed = false {
        didSet {
            guard isArmed != oldValue else { return }
            UIView.animate(withDuration: 0.15) { self.apply() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 120, height: 90))
        isUserInteractionEnabled = false
        alpha = 0
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 40, weight: .regular)
        icon.contentMode = .center
        icon.frame = CGRect(x: 0, y: 0, width: 120, height: 56)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textAlignment = .center
        label.frame = CGRect(x: 0, y: 60, width: 120, height: 20)
        addSubview(icon)
        addSubview(label)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func apply() {
        icon.image = UIImage(systemName: isArmed ? "plus.circle.fill" : "plus.circle")
        icon.tintColor = isArmed ? .systemBlue : .secondaryLabel
        label.text = isArmed ? "Hold to add" : "New page"
        label.textColor = isArmed ? .systemBlue : .secondaryLabel
        transform = isArmed ? CGAffineTransform(scaleX: 1.1, y: 1.1) : .identity
    }
}
