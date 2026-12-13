// AI 컴패니언 (macOS) - Option+Space로 ChatGPT / Claude / Gemini 작은 창을 띄우고 숨긴다.
//
// 동작
// - Option+Space : 컴패니언 창 보이기 / 숨기기 (다른 앱이 앞에 있으면 앞으로)
// - 컴패니언 창이 앞에 있을 때만
//     Option+1 / 2 / 3 : ChatGPT / Claude / Gemini 전환
//     Esc              : 숨기기 (ESC_HIDES = false로 끌 수 있음)
//     Cmd+R 새로고침, Cmd+[ / ] 뒤로·앞으로, Cmd+W 숨기기
// - 메뉴바 아이콘 : 서비스 열기, 현재 페이지를 기본 브라우저로 열기, 로그인 시 실행, 종료
//
// 창은 브라우저가 아니라 이 앱이 직접 띄우는 WebView(WKWebView) 창이다.
// 그래서 일반 Chrome과 완전히 따로 놀고, 이 창만 숨기거나 맨 위에 고정할 수 있다.
// 로그인 정보는 이 앱 전용 저장소에 남아서 처음 한 번만 로그인하면 된다.
// 손쉬운 사용 권한은 필요 없다.

import Cocoa
import Carbon
import WebKit

// ── 설정 ─────────────────────────────────────────────
struct Service { let key: String; let name: String; let short: String; let url: String }

let SERVICES = [
    Service(key: "gpt", name: "ChatGPT", short: "GPT", url: "https://chatgpt.com/"),
    Service(key: "claude", name: "Claude", short: "Claude", url: "https://claude.ai/new"),
    Service(key: "gemini", name: "Gemini", short: "Gemini", url: "https://gemini.google.com/app"),
]
let WIN_W: CGFloat = 460, WIN_H: CGFloat = 760
let MARGIN: CGFloat = 16
let ESC_HIDES = true
let PIN_ON_TOP = true   // 윈도우판처럼 맨 위에 고정

// 전역 단축키: Option+Space (Cmd+Space는 Spotlight, Ctrl+Space는 입력 소스 전환과 겹침)
let TOGGLE_KEY = UInt32(kVK_Space)
let TOGGLE_MODS = UInt32(optionKey)
let SVC_KEYCODES: [UInt16] = [UInt16(kVK_ANSI_1), UInt16(kVK_ANSI_2), UInt16(kVK_ANSI_3)]

// 서비스 주소(계정 전환 등)로 가는 새 창은 팝업 대신 그 서비스의 본창에서 연다
let SERVICE_HOSTS: [String: [String]] = [
    "gpt": ["chatgpt.com"],
    "claude": ["claude.ai"],
    "gemini": ["gemini.google.com"],
]
func serviceKey(for url: URL?) -> String? {
    SERVICE_HOSTS.first { hostMatches(url, $0.value) }?.key
}

// 로그인 팝업은 창 안에서 띄우고, 그 밖의 새 창 링크는 기본 브라우저로 연다
let POPUP_HOSTS = ["accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
                   "auth.openai.com", "auth0.openai.com", "chatgpt.com", "openai.com",
                   "claude.ai", "anthropic.com", "gemini.google.com"]

let APP_DIR = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/AICompanion")
let STATE_FILE = APP_DIR.appendingPathComponent("state.json")
let LOG_FILE = APP_DIR.appendingPathComponent("log.txt")
let LAUNCH_AGENT = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/com.sconlab.aicompanion.plist")

// 창이 앞으로 오면 채팅 입력칸에 커서를 둔다(focus-extension 과 같은 동작).
let FOCUS_JS = """
(() => {
  const SELECTORS = ['#prompt-textarea', 'div.ProseMirror[contenteditable="true"]',
    'rich-textarea [contenteditable="true"]', '[contenteditable="true"]', 'textarea'];
  const visible = el => { const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const editable = el => !!el && (el.isContentEditable || el.tagName === 'TEXTAREA' || el.tagName === 'INPUT');
  window.__aicFocus = () => {
    if (editable(document.activeElement)) return;
    let el = null;
    for (const sel of SELECTORS) {
      const els = [...document.querySelectorAll(sel)].filter(visible);
      if (els.length) { el = els.sort((a, b) => b.getBoundingClientRect().bottom - a.getBoundingClientRect().bottom)[0]; break; }
    }
    if (!el) return;
    el.focus();
    if (el.isContentEditable) {
      const range = document.createRange(); range.selectNodeContents(el); range.collapse(false);
      const sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(range);
    } else if (typeof el.value === 'string') { el.selectionStart = el.selectionEnd = el.value.length; }
  };
  setTimeout(window.__aicFocus, 300);
})();
"""

// ── 공통 ─────────────────────────────────────────────
func log(_ msg: String) {
    try? FileManager.default.createDirectory(at: APP_DIR, withIntermediateDirectories: true)
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss "
    let line = f.string(from: Date()) + msg + "\n"
    if let h = try? FileHandle(forWritingTo: LOG_FILE) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: LOG_FILE, atomically: true, encoding: .utf8)
    }
}

/// Safari와 같은 사용자 에이전트 꼬리. 일부 로그인(Google 등)이 앱 내장 브라우저를 막는 것을 피한다.
func safariUASuffix() -> String {
    let v = (NSDictionary(contentsOfFile: "/Applications/Safari.app/Contents/Info.plist")?["CFBundleShortVersionString"]
             as? String) ?? "18.0"
    return "Version/\(v) Safari/605.1.15"
}

func hostMatches(_ url: URL?, _ hosts: [String]) -> Bool {
    guard let h = url?.host?.lowercased() else { return false }
    return hosts.contains { h == $0 || h.hasSuffix("." + $0) }
}

// ── 전역 단축키(Carbon, 권한 없이 동작) ─────────────────
var hotKeyActions: [UInt32: () -> Void] = [:]

func installHotKeyHandler() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
        var hk = EventHotKeyID()
        GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                          nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
        DispatchQueue.main.async { hotKeyActions[hk.id]?() }
        return noErr
    }, 1, &spec, nil, nil)
}

func registerHotKey(_ id: UInt32, _ key: UInt32, _ mods: UInt32, _ action: @escaping () -> Void) -> EventHotKeyRef? {
    var ref: EventHotKeyRef?
    let st = RegisterEventHotKey(key, mods, EventHotKeyID(signature: OSType(0x41494350), id: id),
                                 GetApplicationEventTarget(), 0, &ref)
    guard st == noErr else { log("단축키 등록 실패 id=\(id) 오류 \(st)"); return nil }
    hotKeyActions[id] = action
    return ref
}

// ── 창 ───────────────────────────────────────────────
final class CompanionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class Popup {
    let window: NSWindow
    let web: WKWebView
    init(window: NSWindow, web: WKWebView) { self.window = window; self.web = web }
}

// ── 컴패니언 ─────────────────────────────────────────
final class Companion: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    var current = SERVICES[0].key
    var webs: [String: WKWebView] = [:]
    var popups: [Popup] = []
    var window: CompanionWindow!
    var segment: NSSegmentedControl!
    var statusItem: NSStatusItem!
    var loginItem: NSMenuItem!
    var keyMonitor: Any?

    // ── 상태 저장 ──
    func loadState() {
        if let d = try? Data(contentsOf: STATE_FILE),
           let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           let c = j["current"] as? String, SERVICES.contains(where: { $0.key == c }) {
            current = c
        }
    }

    func saveState() {
        try? FileManager.default.createDirectory(at: APP_DIR, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: ["current": current]) { try? d.write(to: STATE_FILE) }
    }

    // ── WebView ──
    func makeConfig() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .default()   // 이 앱 전용, 디스크에 저장(로그인 유지)
        c.applicationNameForUserAgent = safariUASuffix()
        c.preferences.javaScriptCanOpenWindowsAutomatically = true
        c.userContentController.addUserScript(
            WKUserScript(source: FOCUS_JS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        return c
    }

    func setupWeb(_ w: WKWebView) {
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        w.allowsMagnification = true
        if #available(macOS 13.3, *) { w.isInspectable = true }
    }

    func web(_ key: String) -> WKWebView {
        if let w = webs[key] { return w }
        let w = WKWebView(frame: .zero, configuration: makeConfig())
        setupWeb(w)
        w.load(URLRequest(url: URL(string: SERVICES.first { $0.key == key }!.url)!))
        webs[key] = w
        log("열기: \(key)")
        return w
    }

    // ── 창 만들기·위치 ──
    func defaultFrame(on screen: NSScreen) -> NSRect {
        let vf = screen.visibleFrame
        let h = min(WIN_H, vf.height - 2 * MARGIN)
        return NSRect(x: vf.maxX - WIN_W - MARGIN, y: vf.minY + MARGIN, width: WIN_W, height: h)
    }

    func mouseScreen() -> NSScreen {
        let m = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main!
    }

    func buildWindow() {
        window = CompanionWindow(contentRect: defaultFrame(on: mouseScreen()),
                                 styleMask: [.titled, .closable, .resizable],
                                 backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 320, height: 400)
        window.level = PIN_ON_TOP ? .floating : .normal
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.setFrameAutosaveName("AICompanionWindow")
        window.contentView = NSView()

        segment = NSSegmentedControl(labels: SERVICES.map { $0.short }, trackingMode: .selectOne,
                                     target: self, action: #selector(segmentChanged(_:)))
        segment.controlSize = .small
        segment.segmentStyle = .rounded
        segment.sizeToFit()
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: segment.frame.width + 12, height: 28))
        segment.frame.origin = NSPoint(x: 4, y: (28 - segment.frame.height) / 2)
        holder.addSubview(segment)
        let acc = NSTitlebarAccessoryViewController()
        acc.view = holder
        acc.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(acc)
    }

    /// 저장된 위치가 마우스가 있는 화면이 아니면 그 화면 오른쪽 아래로 옮긴다(크기는 유지)
    func placeOnMouseScreen() {
        let s = mouseScreen()
        if window.screen == s, s.visibleFrame.intersects(window.frame) { return }
        var f = defaultFrame(on: s)
        f.size.width = min(window.frame.width, s.visibleFrame.width - 2 * MARGIN)
        f.size.height = min(window.frame.height, s.visibleFrame.height - 2 * MARGIN)
        f.origin.x = s.visibleFrame.maxX - f.width - MARGIN
        window.setFrame(f, display: false)
    }

    func attach(_ key: String) {
        let w = web(key)
        guard let cv = window.contentView else { return }
        if w.superview !== cv {
            cv.subviews.forEach { $0.removeFromSuperview() }
            w.frame = cv.bounds
            w.autoresizingMask = [.width, .height]
            cv.addSubview(w)
        }
        let s = SERVICES.first { $0.key == key }!
        window.title = s.name
        segment.selectedSegment = SERVICES.firstIndex { $0.key == key } ?? 0
    }

    // ── 보이기·숨기기 ──
    func show(_ key: String) {
        current = key
        saveState()
        let wasVisible = window.isVisible
        attach(key)
        if !wasVisible { placeOnMouseScreen() }
        forceActivate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        let w = web(key)
        window.makeFirstResponder(w)
        w.evaluateJavaScript("window.__aicFocus && window.__aicFocus()", completionHandler: nil)
    }

    /// macOS 14+의 activate()는 거절될 때가 있어, 예전 방식(ignoringOtherApps)으로 확실히 앞으로 가져온다
    @available(macOS, deprecated: 14.0)
    func forceActivateLegacy() { NSApp.activate(ignoringOtherApps: true) }

    func forceActivate() {
        forceActivateLegacy()
        // 그래도 안 되면 잠시 뒤 한 번 더
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self, self.window.isVisible, !NSApp.isActive else { return }
            log("활성화 재시도")
            self.forceActivateLegacy()
            self.window.makeKeyAndOrderFront(nil)
        }
    }

    func hide() {
        window.orderOut(nil)
        popups.forEach { $0.window.orderOut(nil) }
        // 앞에 있던 앱으로 포커스를 돌려준다
        if NSApp.isActive { NSApp.hide(nil) }
    }

    func toggle() {
        if window.isVisible && NSApp.isActive && window.isKeyWindow {
            hide()
        } else {
            show(current)
        }
    }

    func switchTo(_ key: String) { show(key) }

    @objc func segmentChanged(_ sender: NSSegmentedControl) { switchTo(SERVICES[sender.selectedSegment].key) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window { hide(); return false }   // 닫기 단추는 숨기기
        return true
    }

    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow else { return }
        popups.removeAll { $0.window === w }
    }

    // ── 창 안 단축키(이 창이 앞에 있을 때만) ──
    func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self = self, e.window === self.window else { return e }
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
            if mods == [.option], let i = SVC_KEYCODES.firstIndex(of: e.keyCode), i < SERVICES.count {
                self.switchTo(SERVICES[i].key); return nil
            }
            if ESC_HIDES, mods.isEmpty, e.keyCode == UInt16(kVK_Escape) {
                // 한글 조합 중이면 Esc는 입력기에 넘긴다
                if let tv = self.window.firstResponder as? NSTextInputClient, tv.hasMarkedText() { return e }
                self.hide(); return nil
            }
            return e
        }
    }

    /// 서비스 본창에서 주소를 열고 그 서비스를 앞에 보여 준다
    func openInMain(_ key: String, _ url: URL) {
        log("본창에서 열기[\(key)]: \(url.absoluteString.prefix(160))")
        web(key).load(URLRequest(url: url))
        show(key)
    }

    func ownerKey(of webView: WKWebView) -> String? { webs.first { $0.value === webView }?.key }

    // ── WKNavigationDelegate ──
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { decisionHandler(.download); return }
        if let u = action.request.url, let sc = u.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data", "javascript"].contains(sc) {
            NSWorkspace.shared.open(u)   // mailto: 등은 기본 앱으로
            decisionHandler(.cancel); return
        }
        // Cmd+클릭은 기본 브라우저로
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command), let u = action.request.url {
            NSWorkspace.shared.open(u)
            decisionHandler(.cancel); return
        }
        // 팝업이 서비스 화면(계정 전환·로그인 완료 후 이동 등)으로 가면 본창으로 옮기고 팝업을 닫는다
        if action.targetFrame?.isMainFrame ?? true, let u = action.request.url,
           let p = popups.first(where: { $0.web === webView }), let key = serviceKey(for: u) {
            decisionHandler(.cancel)
            p.window.close()
            openInMain(key, u)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log("웹 프로세스 종료, 새로고침")
        webView.reload()
    }

    // ── WKDownloadDelegate: 다운로드 폴더에 저장 ──
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let base = (suggestedFilename as NSString).deletingPathExtension
        let ext = (suggestedFilename as NSString).pathExtension
        var dest = dir.appendingPathComponent(suggestedFilename)
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        log("다운로드: \(dest.lastPathComponent)")
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) { NSSound(named: "Glass")?.play() }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        log("다운로드 실패: \(error.localizedDescription)")
    }

    // ── WKUIDelegate ──
    /// 새 창 요청: 로그인 팝업은 작은 창으로, 나머지 링크는 기본 브라우저로
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let u = action.request.url
        if let u = u, let key = serviceKey(for: u) {
            openInMain(key, u); return nil
        }
        // Gemini 안에서 연 Google 계정 화면(계정 전환·추가)은 Gemini 본창에서 이어 간다
        if let u = u, ownerKey(of: webView) == "gemini", hostMatches(u, ["google.com"]) {
            openInMain("gemini", u); return nil
        }
        let blank = u == nil || u!.absoluteString.isEmpty || u!.absoluteString == "about:blank"
        if !blank && !hostMatches(u, POPUP_HOSTS) {
            NSWorkspace.shared.open(u!)
            return nil
        }
        let w = WKWebView(frame: .zero, configuration: configuration)
        setupWeb(w)
        let size = NSSize(width: CGFloat(truncating: windowFeatures.width ?? 500),
                          height: CGFloat(truncating: windowFeatures.height ?? 640))
        let parent = webView.window ?? window!
        let origin = NSPoint(x: max(parent.frame.minX - size.width - 12, 0), y: parent.frame.maxY - size.height)
        let pw = NSWindow(contentRect: NSRect(origin: origin, size: size),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        pw.isReleasedWhenClosed = false
        pw.delegate = self
        pw.level = window.level
        pw.collectionBehavior = window.collectionBehavior
        pw.title = "로그인"
        pw.contentView = w
        pw.makeKeyAndOrderFront(nil)
        popups.append(Popup(window: pw, web: w))
        return w
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let p = popups.first(where: { $0.web === webView }) { p.window.close() }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories
        p.canChooseFiles = true
        p.level = .modalPanel
        p.begin { completionHandler($0 == .OK ? p.urls : nil) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = frame.request.url?.host ?? "AI 컴패니언"; a.informativeText = message
        a.runModal(); completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = frame.request.url?.host ?? "AI 컴패니언"; a.informativeText = message
        a.addButton(withTitle: "확인"); a.addButton(withTitle: "취소")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.prompt)   // 음성 입력 등: 매번 묻는다
    }

    // ── 로그인 시 실행(LaunchAgent) ──
    var loginEnabled: Bool { FileManager.default.fileExists(atPath: LAUNCH_AGENT.path) }

    @objc func toggleLogin() {
        if loginEnabled {
            try? FileManager.default.removeItem(at: LAUNCH_AGENT)
        } else {
            let plist: [String: Any] = [
                "Label": "com.sconlab.aicompanion",
                "ProgramArguments": ["/usr/bin/open", "-a", Bundle.main.bundlePath],
                "RunAtLoad": true,
            ]
            try? FileManager.default.createDirectory(at: LAUNCH_AGENT.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? d.write(to: LAUNCH_AGENT)
            }
        }
        loginItem.state = loginEnabled ? .on : .off
    }

    // ── 메뉴 ──
    @objc func menuOpen(_ sender: NSMenuItem) { switchTo(SERVICES[sender.tag].key) }
    @objc func menuQuit() { NSApp.terminate(nil) }
    @objc func menuLogs() { NSWorkspace.shared.open(APP_DIR) }
    @objc func menuHide() { hide() }
    @objc func menuReload() { webs[current]?.reload() }
    @objc func menuBack() { webs[current]?.goBack() }
    @objc func menuForward() { webs[current]?.goForward() }
    @objc func menuInBrowser() {
        if let u = webs[current]?.url { NSWorkspace.shared.open(u) }
    }

    func item(_ title: String, _ action: Selector?, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = target
        return it
    }

    /// 메뉴바에는 안 보이지만 Cmd+C/V/A/Z 같은 단축키가 동작하게 하는 앱 메뉴
    func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(item("숨기기", #selector(menuHide), "w", target: self))
        appItem.submenu = appMenu

        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "편집")
        edit.addItem(item("실행 취소", Selector(("undo:")), "z"))
        let redo = item("다시 실행", Selector(("redo:")), "z"); redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(item("오려두기", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("복사하기", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("붙이기", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("모두 선택", #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        let find = item("찾기", #selector(NSResponder.performTextFinderAction(_:)), "f")
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        edit.addItem(find)
        editItem.submenu = edit

        let viewItem = NSMenuItem(); main.addItem(viewItem)
        let view = NSMenu(title: "보기")
        view.addItem(item("새로고침", #selector(menuReload), "r", target: self))
        view.addItem(item("뒤로", #selector(menuBack), "[", target: self))
        view.addItem(item("앞으로", #selector(menuForward), "]", target: self))
        viewItem.submenu = view

        NSApp.mainMenu = main
    }

    func buildStatusMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AI 컴패니언") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "AI"
        }
        statusItem.button?.toolTip = "AI 컴패니언 (⌥Space)"
        let m = NSMenu()
        for (i, s) in SERVICES.enumerated() {
            let it = item("\(s.name) 열기  ⌥\(i + 1)", #selector(menuOpen(_:)), target: self)
            it.tag = i
            m.addItem(it)
        }
        m.addItem(.separator())
        let hint = NSMenuItem(title: "보이기·숨기기  ⌥Space", action: nil, keyEquivalent: ""); hint.isEnabled = false
        m.addItem(hint)
        m.addItem(item("현재 페이지를 기본 브라우저로 열기", #selector(menuInBrowser), target: self))
        loginItem = item("로그인 시 자동 실행", #selector(toggleLogin), target: self)
        loginItem.state = loginEnabled ? .on : .off
        m.addItem(loginItem)
        m.addItem(item("로그 폴더 열기", #selector(menuLogs), target: self))
        m.addItem(.separator())
        m.addItem(item("종료", #selector(menuQuit), "q", target: self))
        statusItem.menu = m
    }

    func start() {
        loadState()
        buildMainMenu()
        buildStatusMenu()
        buildWindow()
        installKeyMonitor()
        installHotKeyHandler()
        if registerHotKey(1, TOGGLE_KEY, TOGGLE_MODS, { [weak self] in self?.toggle() }) == nil {
            let a = NSAlert(); a.messageText = "AI 컴패니언"
            a.informativeText = "Option+Space를 다른 프로그램이 쓰고 있어서 등록하지 못했어."
            a.runModal()
        }
        log("시작 (WebView)")
    }
}

// ── 실행 ─────────────────────────────────────────────
let me = NSRunningApplication.current
if let bid = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: bid).contains(where: { $0 != me }) {
    exit(0)  // 이미 실행 중
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let companion = Companion()
companion.start()
app.run()
