import Darwin
import UIKit
import XCTest
import ObjectiveC
import SwiftSignalKit
@testable import Display
import AccountContext
import AnimationCache
import MultiAnimationRenderer
import Postbox
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import AppBundle
@testable import ChatListUI

private func reorderDiag(_ step: String) {
    fputs("reorder-diag: \(step)\n", stderr)
    fflush(stderr)
}

/// Set once the whole suite has succeeded. A later SIGTRAP is the host window
/// scene invalidating into BackBoard HID on the way out, after the assertions.
private var reorderTestsPassed = sig_atomic_t(0)

private func reorderTrapHandler(_ signalNumber: Int32) {
    if reorderTestsPassed != 0 {
        _exit(0)
    }
    _ = signalNumber
    fputs("reorder-diag: caught-signal\n", stderr)
    let storage = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)
    let count = backtrace(storage, 64)
    backtrace_symbols_fd(storage, count, STDERR_FILENO)
    fflush(stderr)
    storage.deallocate()
    _exit(11)
}

private final class ReorderSuiteExit: NSObject, XCTestObservation {
    static let shared = ReorderSuiteExit()

    func testSuiteDidFinish(_ testSuite: XCTestSuite) {
        // Failures are already recorded when this runs. `hasSucceeded` is not
        // required: some XCTest versions only set it after the run stops, which
        // is after this callback. The window-scene trap is after "All tests".
        guard testSuite.name == "All tests", let run = testSuite.testRun else {
            return
        }
        if run.executionCount > 0 && run.failureCount == 0 && run.totalFailureCount == 0 {
            reorderTestsPassed = 1
        }
    }
}

public final class ReorderProbeSharedAccountContext: SharedAccountContext {
}

public final class ReorderProbeAccountContext: AccountContext {
}

private final class ReorderProbeAnimationCache: AnimationCache {
    func get(sourceId: String, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Signal<AnimationCacheItemResult, NoError> {
        fatalError("reorder probe animation cache")
    }

    func getFirstFrameSynchronously(sourceId: String, size: CGSize) -> AnimationCacheItem? {
        fatalError("reorder probe animation cache")
    }

    func getFirstFrame(queue: Queue, sourceId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (AnimationCacheItemResult) -> Void) -> Disposable {
        fatalError("reorder probe animation cache")
    }
}

private final class ReorderProbeAnimationRenderer: MultiAnimationRenderer {
    func add(target: MultiAnimationRenderTarget, cache: AnimationCache, itemId: String, unique: Bool, size: CGSize, fetch: @escaping (AnimationCacheFetchOptions) -> Disposable) -> Disposable {
        fatalError("reorder probe animation renderer")
    }

    func loadFirstFrameSynchronously(target: MultiAnimationRenderTarget, cache: AnimationCache, itemId: String, size: CGSize) -> Bool {
        fatalError("reorder probe animation renderer")
    }

    func loadFirstFrame(target: MultiAnimationRenderTarget, cache: AnimationCache, itemId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (Bool, Bool) -> Void) -> Disposable {
        fatalError("reorder probe animation renderer")
    }

    func loadFirstFrameAsImage(cache: AnimationCache, itemId: String, size: CGSize, fetch: ((AnimationCacheFetchOptions) -> Disposable)?, completion: @escaping (CGImage?) -> Void) -> Disposable {
        fatalError("reorder probe animation renderer")
    }

    func setFrameIndex(itemId: String, size: CGSize, frameIndex: Int, placeholder: UIImage) {
        fatalError("reorder probe animation renderer")
    }
}

private final class FixedHeightRow: ListViewItem {
    let rowHeight: CGFloat
    let neighborDescriptor: AnyEquatable = .noNeighborInfluence

    init(rowHeight: CGFloat) {
        self.rowHeight = rowHeight
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        let node = ListViewItemNode(layerBacked: true)
        node.contentSize = CGSize(width: params.width, height: self.rowHeight)
        completion(node, { (nil, { _ in }) })
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        let layout = ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: self.rowHeight), insets: UIEdgeInsets())
        completion(layout, { _ in })
    }
}

/// `ChatListNode.init` calls `ChatListTopReorderPreservation.install`. These cases
/// construct that initializer and then run `ListView.transaction`. They do not set
/// `preservesTopDownInsert` themselves and do not choose the insert direction.
final class ChatListTopReorderInstallationTests: XCTestCase {
    private let width: CGFloat = 390
    private let height: CGFloat = 800
    private let insetTop: CGFloat = 200
    private let row: CGFloat = 76
    private let dateFormat = PresentationDateTimeFormat(timeFormat: .military, dateFormat: .dayFirst, dateSeparator: ".", dateSuffix: "", requiresFullYear: false, decimalSeparator: ".", groupingSeparator: "")
    private var retainedWindow: UIWindow?

    override func tearDown() {
        self.retainedWindow = nil
        ListViewImpl.toleratesNilDisplayLink = false
        ChatListTopReorderPreservation.returnAfterInstall = false
        ChatListTopReorderPreservation.enabled = true
        super.tearDown()
    }

    override class func setUp() {
        super.setUp()
        XCTestObservationCenter.shared.addTestObserver(ReorderSuiteExit.shared)
        exchangeResourceLookups()
    }

    override class func tearDown() {
        exchangeResourceLookups()
        super.tearDown()
    }

    private class func exchangeResourceLookups() {
        for (original, replacement) in [
            (#selector(Bundle.path(forResource:ofType:)), #selector(Bundle.reorderProbeResourcePath(_:ofType:))),
            (#selector(Bundle.path(forResource:ofType:inDirectory:forLocalization:)), #selector(Bundle.reorderProbeLocalizedResourcePath(_:ofType:inDirectory:forLocalization:)))
        ] {
            method_exchangeImplementations(class_getInstanceMethod(Bundle.self, original)!, class_getInstanceMethod(Bundle.self, replacement)!)
        }
    }

    /// Head 06bd644506 died with signal 5 in this case and printed no
    /// `reorder-diag`, because the first write was after `makeKeyAndVisible`.
    /// The Display test on that head got through `UIWindow(frame:)` and trapped
    /// in `makeKeyAndVisible`. This case now flushes each UIKit call and does not
    /// make the window key. `ChatListNode.init` still installs the flag, then a
    /// real `ListView.transaction` checks frames. On `eb59d9cee4` those frames
    /// passed, then `UIWindowScene` invalidation trapped in
    /// `BKSHIDEventDeliveryManager` and the handler exited 11. After the suite
    /// has succeeded, that teardown trap exits 0.
    private func hostContentView() -> UIView {
        signal(SIGTRAP, reorderTrapHandler)
        signal(SIGABRT, reorderTrapHandler)
        ListViewImpl.toleratesNilDisplayLink = true
        reorderDiag("before UIScreen.main")
        let screen = UIScreen.main.bounds
        reorderDiag("after UIScreen.main \(screen.width)x\(screen.height)")
        let frame = CGRect(x: 0, y: 0, width: self.width, height: self.height)
        reorderDiag("before UIWindow(frame:)")
        let window = UIWindow(frame: frame)
        reorderDiag("after UIWindow(frame:)")
        reorderDiag("before rootViewController")
        let controller = UIViewController()
        window.rootViewController = controller
        reorderDiag("after rootViewController")
        reorderDiag("skipped makeKeyAndVisible")
        reorderDiag("before controller.view")
        // `view` is UIView? on the Xcode 27.2 SDK. Leaving it optional makes
        // `.frame` resolve to SwiftUI's Optional.frame(width:height:alignment:)
        // even though this file does not import SwiftUI. Bind a UIView first.
        let loaded: UIView? = controller.view
        reorderDiag("after controller.view load \(loaded == nil ? "nil" : "present")")
        guard let view = loaded else {
            reorderDiag("controller.view nil")
            XCTFail("host view controller has no view")
            return UIView(frame: frame)
        }
        view.frame = frame
        reorderDiag("after controller.view \(view.bounds.width)x\(view.bounds.height) key=\(window.isKeyWindow)")
        self.retainedWindow = window
        return view
    }

    private func makeInstalledNode(enabled: Bool, location: ChatListControllerLocation = .chatList(groupId: .root), filter: ChatListFilter? = nil) -> ChatListNode {
        let frame = CGRect(x: 0, y: 0, width: self.width, height: self.height)
        let content = self.hostContentView()
        reorderDiag("host view ready")
        ChatListTopReorderPreservation.enabled = enabled
        ChatListTopReorderPreservation.returnAfterInstall = true
        reorderDiag("before presentation theme")
        let theme = defaultPresentationTheme
        reorderDiag("before presentation strings")
        let strings = defaultPresentationStrings
        reorderDiag("before account context")
        let context = ReorderProbeAccountContext()
        reorderDiag("creating ChatListNode")
        let node = ChatListNode(
            context: context,
            location: location,
            chatListFilter: filter,
            previewing: false,
            fillPreloadItems: false,
            mode: .chatList(appendContacts: false),
            theme: theme,
            fontSize: .regular,
            strings: strings,
            dateTimeFormat: self.dateFormat,
            nameSortOrder: .firstLast,
            nameDisplayOrder: .firstLast,
            animationCache: ReorderProbeAnimationCache(),
            animationRenderer: ReorderProbeAnimationRenderer(),
            disableAnimations: true,
            isInlineMode: false,
            autoSetReady: false,
            isMainTab: nil
        )
        reorderDiag("ChatListNode created preserves=\(node.preservesTopDownInsert)")
        node.useMainQueueTransactions = true
        node.frame = frame
        content.addSubview(node.view)
        node.view.frame = frame
        return node
    }

    private func perform(_ list: ChatListNode, delete: [ListViewDeleteItem] = [], insert: [ListViewInsertItem] = [], size: ListViewUpdateSizeAndInsets? = nil) {
        let done = expectation(description: "transaction")
        list.transaction(
            deleteIndices: delete,
            insertIndicesAndItems: insert,
            updateIndicesAndItems: [],
            options: [.Synchronous],
            updateSizeAndInsets: size,
            updateOpaqueState: nil,
            completion: { _ in
                done.fulfill()
            }
        )
        wait(for: [done], timeout: 5)
        let drained = expectation(description: "transaction queue")
        DispatchQueue.main.async {
            drained.fulfill()
        }
        wait(for: [drained], timeout: 5)
        let rowMinY = list.itemNodeAtIndex(0)?.frame.minY
        reorderDiag("transaction done row0=\(rowMinY.map { "\($0)" } ?? "nil")")
    }

    private func populate(_ list: ChatListNode) {
        let rows = (0 ..< 8).map { _ in FixedHeightRow(rowHeight: self.row) }
        let inserts = rows.enumerated().map { index, row in
            ListViewInsertItem(index: index, previousIndex: nil, item: row, directionHint: nil)
        }
        self.perform(list, insert: inserts, size: ListViewUpdateSizeAndInsets(
            size: CGSize(width: self.width, height: self.height),
            insets: UIEdgeInsets(top: self.insetTop, left: 0, bottom: 0, right: 0),
            duration: 0,
            curve: .Default(duration: nil)
        ))
    }

    private func topMinY(_ list: ChatListNode) -> CGFloat {
        guard let node = list.itemNodeAtIndex(0) else {
            XCTFail("row 0 is missing")
            return 0
        }
        return node.frame.minY
    }

    private func scroll(_ list: ChatListNode, by delta: CGFloat) -> CGFloat {
        let before = self.topMinY(list)
        let offset = list.scroller.contentOffset
        list.scroller.setContentOffset(CGPoint(x: offset.x, y: offset.y + delta), animated: false)
        let after = self.topMinY(list)
        XCTAssertEqual(after, before - delta, accuracy: 0.5)
        return after
    }

    private func promote(_ list: ChatListNode, from index: Int) {
        self.perform(
            list,
            delete: [ListViewDeleteItem(index: index, directionHint: nil)],
            insert: [ListViewInsertItem(index: 0, previousIndex: index, item: FixedHeightRow(rowHeight: self.row), directionHint: .Down)]
        )
    }

    func testInstalledNodeKeepsTheCollapsedAnchor() {
        let node = self.makeInstalledNode(enabled: true)
        XCTAssertTrue(node.preservesTopDownInsert)
        self.populate(node)
        let anchor = self.scroll(node, by: 54)
        for step in 0 ..< 10 {
            self.promote(node, from: 1)
            XCTAssertEqual(self.topMinY(node), anchor, accuracy: 0.5, "step \(step + 1)")
        }
        self.promote(node, from: 4)
        XCTAssertEqual(self.topMinY(node), anchor, accuracy: 0.5)
    }

    /// `install(on:)` runs in `ChatListNode.init` before location or filter work.
    /// Root, archive, a forum, and a folder filter all receive the flag. A peer
    /// picker is the same initializer with `mode: .peers`.
    func testRootArchiveForumAndFolderInstallTheFlag() {
        let locations: [(ChatListControllerLocation, ChatListFilter?)] = [
            (.chatList(groupId: .root), nil),
            (.chatList(groupId: .archive), nil),
            (.forum(peerId: EnginePeer.Id(1)), nil),
            (.chatList(groupId: .root), .allChats)
        ]
        for (location, filter) in locations {
            let node = self.makeInstalledNode(enabled: true, location: location, filter: filter)
            XCTAssertTrue(node.preservesTopDownInsert)
        }
    }

    func testNodeInstalledWhileDisabledFollowsTheUpstreamJump() {
        let node = self.makeInstalledNode(enabled: false)
        XCTAssertFalse(node.preservesTopDownInsert)
        self.populate(node)
        let anchor = self.scroll(node, by: 54)
        self.promote(node, from: 1)
        XCTAssertEqual(self.topMinY(node), anchor - self.row, accuracy: 0.5)
    }
}

private extension Bundle {
    @objc func reorderProbeResourcePath(_ name: String?, ofType type: String?) -> String? {
        if name == "PresentationStrings", type == "data", self == getAppBundle() {
            return Bundle(for: ChatListTopReorderInstallationTests.self).reorderProbeResourcePath(name, ofType: type)
        }
        return self.reorderProbeResourcePath(name, ofType: type)
    }

    @objc func reorderProbeLocalizedResourcePath(_ name: String?, ofType type: String?, inDirectory directory: String?, forLocalization localization: String?) -> String? {
        if name == "Localizable", type == "strings", self == getAppBundle() {
            return Bundle(for: ChatListTopReorderInstallationTests.self).reorderProbeLocalizedResourcePath(name, ofType: type, inDirectory: directory, forLocalization: localization)
        }
        return self.reorderProbeLocalizedResourcePath(name, ofType: type, inDirectory: directory, forLocalization: localization)
    }
}
