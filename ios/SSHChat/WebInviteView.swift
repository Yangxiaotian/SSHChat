import AVFoundation
import SwiftUI
import WebKit

struct WebInviteView: View {
    let title: String
    let url: String
    let key: String
    /// When true (canvas), start edge-to-edge; upload pages keep a normal chrome bar.
    var startsMaximized: Bool = false
    /// Piano: allow landscape while this view is visible.
    var allowLandscape: Bool = false
    /// Chess clock has no unlock key.
    var isClock: Bool = false
    private var isMusic: Bool {
        url.lowercased().contains("/music/")
    }
    @Environment(\.dismiss) private var dismiss
    @State private var maximized = false

    var body: some View {
        Group {
            if startsMaximized {
                maximizedShell
            } else {
                navigationShell
            }
        }
        .onAppear {
            if startsMaximized {
                maximized = true
            }
            if allowLandscape {
                OrientationLock.setLandscape(true)
            }
            if isMusic {
                PlaybackAudio.start()
            }
        }
        .onDisappear {
            if allowLandscape {
                OrientationLock.setLandscape(false)
            }
        }
    }

    private var maximizedShell: some View {
        // Close lives in the page toolbar (canvas/piano/clock) so a floating
        // overlay does not cover sync status / keys / clock faces.
        KeyInjectingWebView(
            url: url,
            key: key.uppercased(),
            isClock: isClock,
            keepsAudio: isMusic,
            onClose: { dismiss() }
        )
        .ignoresSafeArea()
        .statusBarHidden(isClock || allowLandscape)
        .persistentSystemOverlays(.hidden)
    }

    private var navigationShell: some View {
        NavigationStack {
            KeyInjectingWebView(
                url: url,
                key: key.uppercased(),
                isClock: isClock,
                keepsAudio: isMusic,
                onClose: { dismiss() }
            )
                .ignoresSafeArea(edges: maximized ? .all : .bottom)
                .navigationTitle(maximized ? "" : title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(maximized ? L("common.restore") : L("common.maximize")) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                maximized.toggle()
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L("common.close")) { dismiss() }
                    }
                }
                .toolbar(maximized ? .hidden : .automatic, for: .navigationBar)
                .statusBarHidden(maximized)
                .overlay(alignment: .topTrailing) {
                    if maximized {
                        floatingCloseChrome(showRestore: true)
                    }
                }
        }
    }

    /// Large, opaque chrome so WKWebView / notch edge taps do not eat the hit.
    @ViewBuilder
    private func floatingCloseChrome(showRestore: Bool) -> some View {
        HStack(spacing: 10) {
            if showRestore {
                Button(L("common.restore")) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        maximized = false
                    }
                }
                .frame(minWidth: 56, minHeight: 44)
            }
            Button(L("common.close")) { dismiss() }
                .frame(minWidth: 56, minHeight: 44)
        }
        .font(.body.weight(.semibold))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .contentShape(Capsule())
        .padding(.top, 12)
        .padding(.trailing, 12)
    }
}

private struct KeyInjectingWebView: UIViewRepresentable {
    let url: String
    let key: String
    var isClock: Bool = false
    var keepsAudio: Bool = false
    var onClose: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(key: key, isClock: isClock, keepsAudio: keepsAudio, onClose: onClose)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let safe = Self.jsStringLiteral(key)
        // Always expose close(); canvas/piano also get key + saveBlob.
        let bootSource: String
        if isClock {
            bootSource = """
            window.__SSHCHAT_EMBEDDED__ = true;
            window.SSHChatNative = window.SSHChatNative || {};
            window.SSHChatNative.close = function() {
                window.webkit.messageHandlers.sshchatClose.postMessage({});
            };
            """
        } else {
            bootSource = """
            window.__SSHCHAT_EMBEDDED__ = true;
            window.__SSHCHAT_KEY='\(safe)';
            window.SSHChatNative = window.SSHChatNative || {};
            window.SSHChatNative.close = function() {
                window.webkit.messageHandlers.sshchatClose.postMessage({});
            };
            window.SSHChatNative.saveBlob = function(b64, filename, mime) {
                window.webkit.messageHandlers.sshchatSave.postMessage({
                    b64: b64,
                    filename: filename,
                    mime: mime || 'audio/mpeg'
                });
            };
            """
        }
        let boot = WKUserScript(
            source: bootSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(boot)
        config.userContentController.add(context.coordinator, name: "sshchatSave")
        config.userContentController.add(context.coordinator, name: "sshchatClose")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.webView = web
        if let u = URL(string: url) {
            web.load(URLRequest(url: u))
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onClose = onClose
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "sshchatSave")
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "sshchatClose")
        if coordinator.keepsAudio {
            PlaybackAudio.stop()
        }
    }

    private static func jsStringLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let key: String
        let isClock: Bool
        let keepsAudio: Bool
        var onClose: () -> Void
        private var unlockDone = false
        weak var webView: WKWebView?

        init(key: String, isClock: Bool, keepsAudio: Bool, onClose: @escaping () -> Void) {
            self.key = key
            self.isClock = isClock
            self.keepsAudio = keepsAudio
            self.onClose = onClose
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(repaintCanvas),
                name: UIApplication.didBecomeActiveNotification,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            if message.name == "sshchatClose" {
                DispatchQueue.main.async { [weak self] in
                    self?.onClose()
                }
                return
            }
            guard message.name == "sshchatSave",
                  let body = message.body as? [String: Any],
                  let b64 = body["b64"] as? String,
                  let filename = body["filename"] as? String,
                  let data = Data(base64Encoded: b64)
            else { return }
            presentSaveSheet(data: data, filename: filename)
        }

        private func presentSaveSheet(data: Data, filename: String) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let webView = self.webView else { return }
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(filename)
                do {
                    try data.write(to: tmp, options: .atomic)
                } catch {
                    self.presentAlert(
                        from: webView,
                        title: nil,
                        message: "保存失败：\(error.localizedDescription)",
                        actions: [("确定", .default, {})]
                    )
                    return
                }
                let picker = UIDocumentPickerViewController(forExporting: [tmp], asCopy: true)
                guard let presenter = self.topViewController(from: webView) else { return }
                presenter.present(picker, animated: true)
            }
        }

        @objc private func repaintCanvas() {
            webView?.evaluateJavaScript(
                "(function(){ try { if (typeof paintAll === 'function') paintAll(); } catch(e) {} })();",
                completionHandler: nil
            )
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !isClock else { return }
            // Fallback for upload pages / older canvas HTML: retry until gate opens
            // or Excalidraw module binds unlock listeners (CDN can take seconds).
            attemptUnlock(webView, attempt: 0)
        }

        private func attemptUnlock(_ webView: WKWebView, attempt: Int) {
            guard !isClock, !unlockDone, attempt < 40 else { return }
            let safe = KeyInjectingWebView.jsStringLiteral(key)
            let js = """
            (function(){
              window.__SSHCHAT_KEY = '\(safe)';
              var board = document.getElementById('board');
              if (board) {
                var d = board.style.display;
                if (d === 'flex' || d === 'block') return 'done';
              }
              var stage = document.getElementById('stageWrap');
              if (stage && stage.style.display === 'flex') return 'done';
              var el = document.getElementById('key');
              if (!el) return 'wait';
              el.value = '\(safe)';
              el.dispatchEvent(new Event('input', {bubbles:true}));
              if (!/^[A-Z0-9]{6}$/.test('\(safe)')) return 'wait';
              var btn = document.getElementById('unlockBtn');
              if (btn && !btn.disabled) btn.click();
              return 'pending';
            })();
            """
            webView.evaluateJavaScript(js) { [weak self, weak webView] result, _ in
                guard let self, let webView else { return }
                if (result as? String) == "done" {
                    self.unlockDone = true
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    self.attemptUnlock(webView, attempt: attempt + 1)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            presentAlert(
                from: webView,
                title: nil,
                message: message,
                actions: [("确定", .default, { completionHandler() })]
            )
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            presentAlert(
                from: webView,
                title: nil,
                message: message,
                actions: [
                    ("取消", .cancel, { completionHandler(false) }),
                    ("确定", .default, { completionHandler(true) }),
                ]
            )
        }

        private func presentAlert(
            from webView: WKWebView,
            title: String?,
            message: String,
            actions: [(String, UIAlertAction.Style, () -> Void)]
        ) {
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            for (label, style, handler) in actions {
                alert.addAction(UIAlertAction(title: label, style: style) { _ in handler() })
            }
            guard let presenter = topViewController(from: webView) else {
                if let cancel = actions.first(where: { $0.1 == .cancel }) {
                    cancel.2()
                } else {
                    actions.first?.2()
                }
                return
            }
            presenter.present(alert, animated: true)
        }

        private func topViewController(from webView: WKWebView) -> UIViewController? {
            var vc = webView.window?.rootViewController
            while let presented = vc?.presentedViewController {
                vc = presented
            }
            return vc
        }
    }
}

enum PlaybackAudio {
    static func start() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
            try session.setActive(true)
        } catch {
            // page can still play in-foreground without a session
        }
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    static func stop() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
