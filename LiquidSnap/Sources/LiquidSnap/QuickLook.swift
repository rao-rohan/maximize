import AppKit
import Quartz

/// The system's preview panel, over one of LiquidSnap's own panels.
@MainActor
final class QuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = QuickLook()
    private var urls: [URL] = []
    private var keeper: Task<Void, Never>?

    var isShown: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    /// Shows the files, or puts the preview away if it is there.
    func toggle(_ urls: [URL], over owner: NSWindow?) {
        if isShown { close(); return }
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        panel.dataSource = self
        panel.level = .statusBar
        panel.orderFront(nil)
        panel.reloadData()
        keepKeyboard(in: owner)
    }

    /// Follows a selection that moves while the preview is open.
    func follow(_ urls: [URL]) {
        guard isShown, !urls.isEmpty else { return }
        self.urls = urls
        QLPreviewPanel.shared().reloadData()
    }

    func close() {
        keeper?.cancel()
        if isShown { QLPreviewPanel.shared().orderOut(nil) }
    }

    /// The preview can take the keyboard as it opens, some time after it was asked to. LiquidSnap is
    /// never the active app, so the keys would then go to whichever app is: a second Space would
    /// open Finder's preview instead of closing this one. On a slow Mac that takes seconds. A click
    /// gives the preview the keyboard for good.
    private func keepKeyboard(in owner: NSWindow?) {
        keeper?.cancel()
        keeper = Task { @MainActor [weak self, weak owner] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self, self.isShown, let owner, owner.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
                if !owner.isKeyWindow { owner.makeKey() }
            }
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}
