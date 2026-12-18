#if DEBUG
import LinkPresentation
import os
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Experiment, debug builds only: times each way of opening the share sheet, from the
/// finger lifting off the button until the sheet has finished appearing. Used to find
/// where the 6-second freeze of the first share sheet export (2026-12-16) comes from.
///
/// Every run reports:
/// - `prep`: making the files and writing them to a temporary folder (before the tap for B).
/// - `asked`: when a lazy `Transferable` was asked for its file (A only).
/// - `start`: when the sheet's view controller was first presented.
/// - `shown`: when its appearance transition finished.
/// - `stall`: the longest gap between two screen frames, so a frozen main thread shows up.
/// Times are milliseconds after the tap. The first share in a launch is marked `cold`.
@MainActor final class ShareLab: ObservableObject {
    static let shared = ShareLab()

    enum Variant: String, CaseIterable, Identifiable {
        case shareLinkLazy = "A"
        case shareLinkURL = "B"
        case activityURL = "C"
        case activityMetadata = "D"
        case activityData = "E"
        case shareLinkLazyOffMain = "F"
        case saveDialog = "S"

        var id: String { rawValue }
        var title: String {
            switch self {
            case .shareLinkLazy: "ShareLink, lazy Transferable (the old version)"
            case .shareLinkURL: "ShareLink, finished file URL"
            case .activityURL: "UIActivityViewController, file URL"
            case .activityMetadata: "UIActivityViewController, file URL + LPLinkMetadata"
            case .activityData: "UIActivityViewController, Data"
            case .shareLinkLazyOffMain: "ShareLink, lazy Transferable not needing the main thread"
            case .saveDialog: "Save dialog (UIDocumentPicker), for comparison"
            }
        }
    }

    @Published private(set) var lines: [String] = []
    /// Finished files for ShareLink B, which needs them before the tap.
    @Published private(set) var preparedURLs: [URL] = []

    private let log = Logger(subsystem: "net.zehan.Inkpad", category: "ShareLab")
    private var sharesInLaunch = 0
    private var touchRecorder: TouchRecorder?

    // The run being measured.
    private var variant: Variant?
    private var tapTime: CFTimeInterval = 0
    private var prepMs: Double?
    private var askedMs: Double?
    private var startMs: Double?
    private var baseController: UIViewController?
    private var lastFrame: CFTimeInterval = 0
    private var longestStall: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    // MARK: Files

    private func writeFiles(_ files: [ExportFile]) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShareLab", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.map { file in
            let url = folder.appendingPathComponent(file.fullName)
            try file.data.write(to: url)
            return url
        }
    }

    /// Makes the files for B ahead of time. Called when the lab's buttons appear or the
    /// choices change.
    func prepare(_ notebook: NotebookModel, format: Export.Format, wholeNotebook: Bool) {
        let start = CACurrentMediaTime()
        do {
            preparedURLs = try writeFiles(notebook.export(format, wholeNotebook: wholeNotebook))
            log.info("SHARELAB prepared B in \(Self.ms(CACurrentMediaTime() - start), format: .fixed(precision: 1)) ms")
        } catch {
            preparedURLs = []
            append("B prepare failed: \(error.localizedDescription)")
        }
    }

    /// The file for ShareLink A, made when the share sheet asks for it.
    /// When F's Transferable was asked for its file, read on the main thread after the run.
    nonisolated(unsafe) static var offMainAsked: CFTimeInterval?

    func makeLazyFile(_ notebook: NotebookModel, format: Export.Format, wholeNotebook: Bool) throws -> URL {
        if variant == .shareLinkLazyOffMain, let asked = Self.offMainAsked { askedMs = Self.ms(asked - tapTime) }
        if variant == .shareLinkLazy, askedMs == nil { askedMs = Self.ms(CACurrentMediaTime() - tapTime) }
        let start = CACurrentMediaTime()
        let url = try writeFiles(notebook.export(format, wholeNotebook: wholeNotebook))[0]
        if variant == .shareLinkLazy { prepMs = Self.ms(CACurrentMediaTime() - start) }
        return url
    }

    // MARK: Measuring

    /// Starts measuring a run. The tap time is when the finger last lifted, if that was
    /// within the last half second.
    func begin(_ variant: Variant) {
        installTouchRecorder()
        if self.variant != nil { finish(shownMs: nil, note: "superseded") }
        let now = CACurrentMediaTime()
        let lift = touchRecorder?.lastLift ?? 0
        tapTime = now - lift < 0.5 ? lift : now
        self.variant = variant
        prepMs = nil
        askedMs = nil
        Self.offMainAsked = nil
        startMs = nil
        baseController = Self.topController()
        lastFrame = now
        longestStall = 0
        let link = CADisplayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    fileprivate func tick() {
        guard let variant else { return }
        let now = CACurrentMediaTime()
        longestStall = max(longestStall, now - lastFrame)
        lastFrame = now
        let top = Self.topController()
        if let top, top !== baseController {
            if startMs == nil { startMs = Self.ms(now - tapTime) }
            if top.view.window != nil, !top.isBeingPresented, top.transitionCoordinator == nil {
                finish(shownMs: Self.ms(now - tapTime), note: String(describing: type(of: top)))
            }
        } else if now - tapTime > 30 {
            finish(shownMs: nil, note: "nothing appeared in 30 s (\(variant.rawValue))")
        }
    }

    private func finish(shownMs: Double?, note: String) {
        guard let variant else { return }
        if variant == .shareLinkLazyOffMain, let asked = Self.offMainAsked { askedMs = Self.ms(asked - tapTime) }
        displayLink?.invalidate()
        displayLink = nil
        self.variant = nil
        sharesInLaunch += 1
        func f(_ value: Double?) -> String { value.map { String(format: "%.0f", $0) } ?? "–" }
        let line = "\(variant.rawValue) #\(sharesInLaunch)\(sharesInLaunch == 1 ? " cold" : "")"
            + " prep \(f(prepMs)) asked \(f(askedMs)) start \(f(startMs)) shown \(f(shownMs))"
            + " stall \(f(Self.ms(longestStall))) · \(note)"
        append(line)
    }

    private func append(_ line: String) {
        lines.append(line)
        log.notice("SHARELAB \(line, privacy: .public)")
    }

    func clear() { lines = [] }

    // MARK: Presenting (C, D, E, S)

    func present(_ variant: Variant, _ notebook: NotebookModel, format: Export.Format, wholeNotebook: Bool) {
        begin(variant)
        let start = CACurrentMediaTime()
        let controller: UIViewController
        do {
            let files = try notebook.export(format, wholeNotebook: wholeNotebook)
            switch variant {
            case .activityURL:
                controller = UIActivityViewController(activityItems: try writeFiles(files), applicationActivities: nil)
            case .activityMetadata:
                let items = try writeFiles(files).map { FileItem(url: $0) }
                controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
            case .activityData:
                controller = UIActivityViewController(activityItems: files.map(\.data), applicationActivities: nil)
            case .saveDialog:
                controller = UIDocumentPickerViewController(forExporting: try writeFiles(files), asCopy: true)
            case .shareLinkLazy, .shareLinkURL, .shareLinkLazyOffMain:
                return
            }
        } catch {
            finish(shownMs: nil, note: "export failed: \(error.localizedDescription)")
            return
        }
        prepMs = Self.ms(CACurrentMediaTime() - start)
        guard let presenter = Self.topController() else { return }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            let point = touchRecorder?.lastLocation.map { presenter.view.convert($0, from: nil) }
                ?? CGPoint(x: presenter.view.bounds.midX, y: 80)
            popover.sourceRect = CGRect(origin: point, size: .zero).insetBy(dx: -10, dy: -10)
        }
        presenter.present(controller, animated: true)
    }

    // MARK: Helpers

    private static func ms(_ seconds: CFTimeInterval) -> Double { seconds * 1000 }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)
    }

    private static func topController() -> UIViewController? {
        var top = keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private func installTouchRecorder() {
        guard touchRecorder == nil, let window = Self.keyWindow else { return }
        let recorder = TouchRecorder()
        window.addGestureRecognizer(recorder)
        touchRecorder = recorder
    }
}

/// Notes when and where the last finger lifted, without taking part in any gesture.
private final class TouchRecorder: UIGestureRecognizer {
    private(set) var lastLift: CFTimeInterval?
    private(set) var lastLocation: CGPoint?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    convenience init() { self.init(target: nil, action: nil) }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lastLift = CACurrentMediaTime()
        lastLocation = touches.first?.location(in: nil)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// Breaks the display link's strong reference to the lab.
@MainActor private final class DisplayLinkTarget: NSObject {
    weak var lab: ShareLab?
    init(_ lab: ShareLab) { self.lab = lab }
    @objc func tick(_ link: CADisplayLink) { lab?.tick() }
}

/// A file URL with its own share sheet header, so the sheet needn't make a preview.
private final class FileItem: NSObject, UIActivityItemSource {
    let url: URL
    let metadata: LPLinkMetadata

    init(url: URL) {
        self.url = url
        metadata = LPLinkMetadata()
        metadata.title = url.lastPathComponent
        let symbol = url.pathExtension == "pdf" ? "doc.richtext" : "photo"
        if let image = UIImage(systemName: symbol) { metadata.iconProvider = NSItemProvider(object: image) }
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }
    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { url }
    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? { metadata }
}

/// A file made only when the share sheet asks for it: the version dropped on 2026-12-16.
/// Declared as PDF like that version, so A is only meaningful with PDF chosen.
struct ShareLabLazyFile: Transferable {
    let name: String
    let make: @MainActor @Sendable () throws -> URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { file in
            SentTransferredFile(try await file.make())
        }
        .suggestedFileName { $0.name }
    }
}

/// A finished file handed over lazily, without the main actor: separates the lazy
/// handover from the main-thread hop that A's closure needs.
struct ShareLabOffMainFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { file in
            ShareLab.offMainAsked = CACurrentMediaTime()
            return SentTransferredFile(file.url)
        }
        .suggestedFileName { $0.url.deletingPathExtension().lastPathComponent }
    }
}

/// The lab's buttons, shown in the export strip of debug builds.
struct ShareLabButtons: View {
    @ObservedObject var notebook: NotebookModel
    let format: Export.Format
    let wholeNotebook: Bool
    @ObservedObject private var lab = ShareLab.shared

    var body: some View {
        HStack(spacing: 4) {
            ShareLink(item: lazyFile, preview: SharePreview(notebook.name)) { label(.shareLinkLazy) }
                .simultaneousGesture(TapGesture().onEnded { lab.begin(.shareLinkLazy) })
                .accessibilityIdentifier("shareLab.A")
            ShareLink(items: lab.preparedURLs) { label(.shareLinkURL) }
                .simultaneousGesture(TapGesture().onEnded { lab.begin(.shareLinkURL) })
                .disabled(lab.preparedURLs.isEmpty)
                .accessibilityIdentifier("shareLab.B")
            if let url = lab.preparedURLs.first {
                ShareLink(item: ShareLabOffMainFile(url: url), preview: SharePreview(notebook.name)) { label(.shareLinkLazyOffMain) }
                    .simultaneousGesture(TapGesture().onEnded { lab.begin(.shareLinkLazyOffMain) })
                    .accessibilityIdentifier("shareLab.F")
            }
            ForEach([ShareLab.Variant.activityURL, .activityMetadata, .activityData, .saveDialog]) { variant in
                Button { lab.present(variant, notebook, format: format, wholeNotebook: wholeNotebook) } label: { label(variant) }
                    .accessibilityIdentifier("shareLab.\(variant.rawValue)")
            }
        }
        .buttonStyle(.bordered)
        .onAppear { lab.prepare(notebook, format: format, wholeNotebook: wholeNotebook) }
        .onChange(of: format) { _, _ in lab.prepare(notebook, format: format, wholeNotebook: wholeNotebook) }
        .onChange(of: wholeNotebook) { _, _ in lab.prepare(notebook, format: format, wholeNotebook: wholeNotebook) }
    }

    private var lazyFile: ShareLabLazyFile {
        let name = notebook.name
        return ShareLabLazyFile(name: name) { [notebook, format, wholeNotebook] in
            try ShareLab.shared.makeLazyFile(notebook, format: format, wholeNotebook: wholeNotebook)
        }
    }

    private func label(_ variant: ShareLab.Variant) -> some View {
        Text(variant.rawValue)
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .accessibilityLabel("Share Lab \(variant.rawValue): \(variant.title)")
    }
}

/// The lab's results, at the bottom of the editor in debug builds.
struct ShareLabResults: View {
    @ObservedObject private var lab = ShareLab.shared

    var body: some View {
        if !lab.lines.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(lab.lines.suffix(12).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 11, design: .monospaced))
                }
                Button("Clear") { lab.clear() }.font(.system(size: 12))
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(12)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("shareLabResults")
            .accessibilityValue(lab.lines.joined(separator: "\n"))
        }
    }
}
#endif
