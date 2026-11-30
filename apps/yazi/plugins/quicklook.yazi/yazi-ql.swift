import AppKit
import Darwin
import Foundation
import Quartz

class PreviewWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let key = event.charactersIgnoringModifiers ?? ""
            let code = event.keyCode
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // ESC (53), q (12), Ctrl+Space (49 + control), Option+Space (49 + option) 누르면 즉시 닫기
            if code == 53
                || (key == "q" && flags.isEmpty)
                || (code == 49 && (flags.contains(.control) || flags.contains(.option)))
            {
                NSApp.terminate(nil)
                return
            }
        }
        super.sendEvent(event)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let urls: [URL]
    var currentIndex: Int = 0
    var window: PreviewWindow!
    var previewView: QLPreviewView!

    init(urls: [URL]) {
        self.urls = urls
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let screenRect = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let winWidth = min(1180.0, screenRect.width * 0.80)
        let winHeight = min(840.0, screenRect.height * 0.84)
        let originX = screenRect.origin.x + (screenRect.width - winWidth) / 2.0
        let originY = screenRect.origin.y + (screenRect.height - winHeight) / 2.0

        let rect = NSRect(x: originX, y: originY, width: winWidth, height: winHeight)
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable]

        window = PreviewWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.level = .floating

        if let view = QLPreviewView(frame: NSRect(x: 0, y: 0, width: winWidth, height: winHeight), style: .normal) {
            view.autoresizingMask = [.width, .height]
            view.shouldCloseWithWindow = true
            previewView = view
            window.contentView = view
        }

        showItem(at: 0)

        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        if let pv = previewView {
            window.makeFirstResponder(pv)
        }
    }

    func showItem(at index: Int) {
        guard index >= 0 && index < urls.count else { return }
        currentIndex = index
        let u = urls[index]

        // iCloud 미다운로드 파일이면 즉시 다운로드 트리거
        try? FileManager.default.startDownloadingUbiquitousItem(at: u)

        if urls.count > 1 {
            window.title = "Quick Look — [\(index + 1)/\(urls.count)] \(u.lastPathComponent)"
        } else {
            window.title = "Quick Look — \(u.lastPathComponent)"
        }
        previewView?.previewItem = u as NSURL
        previewView?.refreshPreviewItem()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}

let rawArgs = Array(CommandLine.arguments.dropFirst())
if rawArgs.isEmpty {
    exit(0)
}

var validUrls: [URL] = []
for p in rawArgs {
    let u = URL(fileURLWithPath: p)
    validUrls.append(u)
}

if validUrls.isEmpty {
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let mainMenu = NSMenu()
let editMenuItem = NSMenuItem()
mainMenu.addItem(editMenuItem)
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
editMenuItem.submenu = editMenu
app.mainMenu = mainMenu

let delegate = AppDelegate(urls: validUrls)
app.delegate = delegate
app.run()
