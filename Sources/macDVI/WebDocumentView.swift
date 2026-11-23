import AppKit
import WebKit

/// `WKWebView` subclass that forwards the keyboard and mouse behaviour the other
/// document views use, and trims WebKit-only context menu entries.
final class MacDVIWebView: WKWebView {
    var onPageDown: (() -> Void)?
    var onPageUp: (() -> Void)?
    var onFirstPage: (() -> Void)?
    var onLastPage: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onMouseDown: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let characters = event.charactersIgnoringModifiers ?? ""
        let downArrow = String(utf16CodeUnits: [unichar(NSDownArrowFunctionKey)], count: 1)
        let upArrow = String(utf16CodeUnits: [unichar(NSUpArrowFunctionKey)], count: 1)

        if flags.contains(.option), characters == downArrow {
            onPageDown?()
            return
        }
        if flags.contains(.option), characters == upArrow {
            onPageUp?()
            return
        }
        if flags == [.command], characters == upArrow {
            onFirstPage?()
            return
        }
        if flags == [.command], characters == downArrow {
            onLastPage?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() == true { return }
        super.cancelOperation(sender)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let hiddenTitles: Set<String> = [
            "Reload", "Open Frame in New Window", "Open Link in New Window",
            "Download Linked File", "Download Image", "Inspect Element",
            "Open Image in New Tab", "Open Video in New Tab"
        ]
        for item in menu.items.reversed() where hiddenTitles.contains(item.title) {
            menu.removeItem(item)
        }
    }
}

/// WebKit-backed pane used for SVG and Markdown documents.
///
/// The generated HTML is served over the private `macdvi-doc://` scheme so that
/// relative images resolve without granting WebKit file-system access. Content
/// JavaScript stays disabled; all host scripts run in `WKContentWorld.defaultClient`.
final class WebDocumentView: NSView {
    enum Content {
        case svg(SVGDocument)
        case markdown(MarkdownDocument)

        var html: String {
            switch self {
            case .svg(let document): return document.htmlPage
            case .markdown(let document): return document.html
            }
        }

        var baseDirectory: URL {
            switch self {
            case .svg(let document): return document.url.deletingLastPathComponent()
            case .markdown(let document): return document.url.deletingLastPathComponent()
            }
        }

        var warnings: [String] {
            switch self {
            case .svg(let document): return document.warnings
            case .markdown(let document): return document.warnings
            }
        }

        var sourceURL: URL {
            switch self {
            case .svg(let document): return document.url
            case .markdown(let document): return document.url
            }
        }

        var isSVG: Bool {
            if case .svg = self { return true }
            return false
        }
    }

    enum FindMode: String {
        case set
        case next
        case previous = "prev"
        case focus
        case clear
    }

    private(set) var content: Content
    private let schemeHandler = LocalDocumentSchemeHandler()
    private(set) var webView: MacDVIWebView!

    private var token: String?
    private var windowCloseObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var didTearDown = false
    private var isReady = false
    private var didNotifyReady = false
    private var cssContentHeight: CGFloat = 0
    private var cssViewportHeight: CGFloat = 0
    private var scrollFractionValue: Double = 0
    private var metricsCompletion: (() -> Void)?
    private var measurementTimers: [Timer] = []

    var onScroll: (() -> Void)?
    var onMouseDown: (() -> Void)?
    var onPageDown: (() -> Void)?
    var onPageUp: (() -> Void)?
    var onLinkActivated: ((URL) -> Void)?
    var onReady: (() -> Void)?
    var onZoomChange: (() -> Void)?

    private(set) var lastHostScriptError: String?
    private(set) var matchCount: Int = 0
    private(set) var currentMatchIndex: Int = -1

    var isSVG: Bool { content.isSVG }
    var isMarkdown: Bool { !content.isSVG }
    var isDocumentReady: Bool { isReady && didNotifyReady }

    var svgIntrinsicSize: CGSize? {
        if case .svg(let document) = content { return document.intrinsicSize }
        return nil
    }

    var autoScaleMode: DocumentAutoScaleMode = .none {
        didSet { applyAutoScale() }
    }

    private(set) var zoom: CGFloat = 1.0

    init(content: Content, frame: NSRect = .zero) {
        self.content = content
        super.init(frame: frame)
        setupWebView()
        loadDocument()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .appSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyBackground()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
        }
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
        measurementTimers.forEach { $0.invalidate() }
        teardownWebView()
        if let token { schemeHandler.unregister(token: token) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
            self.windowCloseObserver = nil
        }
        guard let window else { return }
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.teardownWebView()
        }
    }

    /// Detaches WebKit before the host window goes away. Releasing a `WKWebView`
    /// that still owns a loading document can crash inside WebKit's teardown.
    private func teardownWebView() {
        guard !didTearDown, let webView else { return }
        didTearDown = true
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: "macdviScroll",
            contentWorld: .defaultClient
        )
        webView.removeFromSuperview()
    }

    // MARK: - Setup

    private func setupWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.suppressesIncrementalRendering = false
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: LocalDocumentSchemeHandler.scheme)
        configuration.userContentController.add(
            WeakScriptMessageHandler(target: self),
            contentWorld: .defaultClient,
            name: "macdviScroll"
        )

        let web = MacDVIWebView(frame: .zero, configuration: configuration)
        web.translatesAutoresizingMaskIntoConstraints = false
        web.navigationDelegate = self
        web.allowsMagnification = false
        web.allowsBackForwardNavigationGestures = false
        web.onPageDown = { [weak self] in self?.onPageDown?() }
        web.onPageUp = { [weak self] in self?.onPageUp?() }
        web.onFirstPage = { [weak self] in self?.scrollToTop() }
        web.onLastPage = { [weak self] in self?.scrollToBottom() }
        web.onMouseDown = { [weak self] in self?.onMouseDown?() }
        web.onEscape = { [weak self] in
            guard let self, self.matchCount > 0 || self.currentMatchIndex >= 0 else { return false }
            self.clearFind()
            return true
        }

        addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: topAnchor),
            web.leadingAnchor.constraint(equalTo: leadingAnchor),
            web.trailingAnchor.constraint(equalTo: trailingAnchor),
            web.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        webView = web
    }

    private func loadDocument() {
        if let token { schemeHandler.unregister(token: token) }
        let newToken = schemeHandler.register(html: content.html, baseDirectory: content.baseDirectory)
        token = newToken
        isReady = false
        didNotifyReady = false
        webView.load(URLRequest(url: LocalDocumentSchemeHandler.documentURL(token: newToken)))
    }

    /// Reloads the page body, keeping the same view and registration.
    func reloadContent(_ newContent: Content, preservingScrollFraction fraction: Double?) {
        content = newContent
        loadDocument()
        if let fraction {
            pendingScrollFraction = fraction
        }
    }

    private var pendingScrollFraction: Double?

    // MARK: - Ready

    private func handleReady() {
        guard !didNotifyReady else { return }
        didNotifyReady = true
        isReady = true
        applyBackground()
        applyZoomToContent()

        let finish = { [weak self] in
            guard let self else { return }
            self.installMetrics { [weak self] in
                guard let self else { return }
                if let fraction = self.pendingScrollFraction {
                    self.pendingScrollFraction = nil
                    self.scrollToFraction(fraction)
                } else if self.isSVG, self.autoScaleMode == .none {
                    let available = self.bounds.width - 48
                    if let size = self.svgIntrinsicSize, available > 50, size.width > available {
                        self.applyFitWidth()
                    }
                }
                self.onZoomChange?()
                self.onReady?()
            }
        }

        if case .markdown(let document) = content, document.hasMath {
            injectKaTeX { finish() }
        } else {
            finish()
        }
    }

    // MARK: - Scroll metrics

    /// macOS WebKit exposes no public scroll view, so scroll offset, document
    /// height, and viewport height come from host JavaScript running in
    /// `WKContentWorld.defaultClient` and are cached for synchronous callers.
    private func installMetrics(completion: @escaping () -> Void) {
        evaluate(Self.metricsInstallScript) { [weak self] _ in
            guard let self else {
                completion()
                return
            }
            self.refreshMetrics()
            self.awaitFirstMetrics(completion: completion)

            for delay in [0.3, 1.0, 2.0] {
                let timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                    self?.refreshMetrics()
                }
                RunLoop.main.add(timer, forMode: .common)
                self.measurementTimers.append(timer)
            }
        }
    }

    private func refreshMetrics() {
        evaluate("(function(){ if (window.__macdviReport) { window.__macdviReport(); return 1; } return 0; })()")
    }

    private func awaitFirstMetrics(completion: @escaping () -> Void) {
        if cssContentHeight > 0 {
            completion()
            return
        }
        metricsCompletion = completion
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, let pending = self.metricsCompletion else { return }
            self.metricsCompletion = nil
            pending()
        }
    }

    static let metricsInstallScript = """
    (function(){
        if (!window.__macdviReport) {
            window.__macdviReport = function() {
                try {
                    window.webkit.messageHandlers.macdviScroll.postMessage({
                        y: window.scrollY || 0,
                        h: document.documentElement.scrollHeight,
                        vh: window.innerHeight
                    });
                } catch (error) { }
            };
            var scheduled = false;
            window.addEventListener('scroll', function(){
                if (scheduled) { return; }
                scheduled = true;
                window.requestAnimationFrame(function(){
                    scheduled = false;
                    if (window.__macdviReport) { window.__macdviReport(); }
                });
            }, { passive: true });
            window.addEventListener('resize', function(){
                if (window.__macdviReport) { window.__macdviReport(); }
            });
        }
        window.__macdviReport();
        return 1;
    })()
    """

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.name == "macdviScroll",
              let payload = message.body as? [String: Any],
              let offset = (payload["y"] as? NSNumber)?.doubleValue,
              let height = (payload["h"] as? NSNumber)?.doubleValue,
              let viewport = (payload["vh"] as? NSNumber)?.doubleValue else {
            return
        }

        let maxOffset = max(height - viewport, 1)
        scrollFractionValue = max(0, min(offset / maxOffset, 1))
        let heightChanged = abs(CGFloat(height) - cssContentHeight) > 1
        cssContentHeight = CGFloat(height)
        cssViewportHeight = CGFloat(viewport)

        if let pending = metricsCompletion {
            metricsCompletion = nil
            DispatchQueue.main.async { pending() }
        }

        onScroll?()
        if heightChanged {
            onZoomChange?()
        }
    }

    private var viewportHeight: CGFloat {
        cssViewportHeight > 0 ? cssViewportHeight : max(bounds.height, 1)
    }

    var contentHeight: CGFloat {
        max(cssContentHeight, viewportHeight)
    }

    var scrollFraction: Double {
        scrollFractionValue
    }

    var totalPages: Int {
        if isSVG { return 1 }
        return max(Int(ceil(contentHeight / max(viewportHeight, 1))), 1)
    }

    var currentPageIndex: Int {
        if isSVG { return 0 }
        let pages = totalPages
        guard pages > 1 else { return 0 }
        return min(Int(floor(scrollFractionValue * Double(pages))), pages - 1)
    }

    var continuousPosition: Double {
        let pages = totalPages
        guard pages > 1 else { return 0 }
        return scrollFractionValue * Double(pages - 1)
    }

    func scrollToContinuousPosition(_ position: Double) {
        let pages = totalPages
        guard pages > 1 else {
            scrollToFraction(position > 0 ? 1 : 0)
            return
        }
        scrollToFraction(position / Double(pages - 1))
    }

    func scrollToFraction(_ fraction: Double) {
        let clamped = max(0, min(fraction, 1))
        scrollFractionValue = clamped
        evaluate(Self.scrollToScript(fraction: clamped)) { [weak self] _ in
            self?.onScroll?()
        }
    }

    static func scrollToScript(fraction: Double) -> String {
        """
        (function(){
            var max = Math.max(document.documentElement.scrollHeight - window.innerHeight, 0);
            window.scrollTo(0, \(fraction) * max);
            if (window.__macdviReport) { window.__macdviReport(); }
            return 1;
        })()
        """
    }

    func scrollToTop() {
        scrollToFraction(0)
    }

    func scrollToBottom() {
        scrollToFraction(1)
    }

    func pageDown() {
        evaluate(Self.scrollByViewportScript(multiplier: 1)) { [weak self] _ in
            self?.onScroll?()
        }
    }

    func pageUp() {
        evaluate(Self.scrollByViewportScript(multiplier: -1)) { [weak self] _ in
            self?.onScroll?()
        }
    }

    static func scrollByViewportScript(multiplier: Int) -> String {
        """
        (function(){
            window.scrollBy(0, window.innerHeight * 0.9 * \(multiplier));
            if (window.__macdviReport) { window.__macdviReport(); }
            return 1;
        })()
        """
    }

    // MARK: - Zoom

    func setZoom(_ value: CGFloat) {
        let range: ClosedRange<CGFloat> = isSVG ? 0.1...8.0 : 0.25...4.0
        zoom = min(max(value, range.lowerBound), range.upperBound)
        applyZoomToContent()
        refreshMetrics()
        onZoomChange?()
    }

    func zoomIn() {
        setZoom(zoom * 1.2)
    }

    func zoomOut() {
        setZoom(zoom / 1.2)
    }

    func actualSize() {
        autoScaleMode = .none
        if isSVG {
            setZoom(1.0)
        } else {
            zoom = 1.0
            webView.pageZoom = 1.0
            evaluate("document.body.classList.remove('fit-width');")
            onZoomChange?()
        }
    }

    func fitWidth() {
        autoScaleMode = .width
        applyFitWidth()
    }

    func fitHeight() {
        autoScaleMode = .height
        if isSVG {
            applyFitHeight()
        } else {
            applyFitWidth()
        }
    }

    func applyAutoScale() {
        switch autoScaleMode {
        case .width:
            applyFitWidth()
        case .height:
            if isSVG { applyFitHeight() } else { applyFitWidth() }
        case .none:
            break
        }
    }

    private func applyFitWidth() {
        if isSVG {
            guard let size = svgIntrinsicSize else { return }
            let available = max(bounds.width - 48, 50)
            zoom = min(max(available / max(size.width, 1), 0.1), 8.0)
            applyZoomToContent()
            onZoomChange?()
        } else {
            zoom = 1.0
            webView.pageZoom = 1.0
            evaluate("if (document.body) document.body.classList.add('fit-width');")
            refreshMetrics()
            onZoomChange?()
        }
    }

    private func applyFitHeight() {
        guard let size = svgIntrinsicSize else { return }
        let available = max(bounds.height - 48, 50)
        zoom = min(max(available / max(size.height, 1), 0.1), 8.0)
        applyZoomToContent()
        onZoomChange?()
    }

    private func applyZoomToContent() {
        guard isReady else { return }
        if isSVG {
            guard let size = svgIntrinsicSize else { return }
            let width = size.width * zoom
            let height = size.height * zoom
            evaluate("""
            (function(){
                var sheet = document.getElementById('macdvi-sheet');
                if (!sheet) return;
                sheet.style.width = '\(width)px';
                sheet.style.height = '\(height)px';
            })()
            """)
        } else {
            webView.pageZoom = zoom
            evaluate("if (document.body) document.body.classList.toggle('fit-width', \(autoScaleMode == .width ? "true" : "false"));")
        }
    }

    func applyBackground() {
        guard isSVG else { return }
        let name = AppSettings.shared.svgBackgroundStyle.rawValue
        evaluate("if (document.body) { document.body.className = 'bg-\(name)'; }")
    }

    var isFindActive: Bool {
        matchCount > 0 || currentMatchIndex >= 0
    }

    // MARK: - KaTeX

    private func injectKaTeX(completion: @escaping () -> Void) {
        guard let url = KaTeXAssets.fileURL(forRelativePath: "katex.min.js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            completion()
            return
        }
        webView.evaluateJavaScript(source, in: nil, in: .defaultClient) { [weak self] _ in
            guard let self else {
                completion()
                return
            }
            let render = """
            (function(){
                if (typeof katex === 'undefined') return 0;
                var nodes = document.querySelectorAll('[data-math]');
                for (var i = 0; i < nodes.length; i++) {
                    var el = nodes[i];
                    try {
                        katex.render(el.getAttribute('data-math'), el, {
                            displayMode: el.classList.contains('math-display'),
                            throwOnError: false,
                            strict: false
                        });
                    } catch (error) { }
                }
                return nodes.length;
            })()
            """
            self.evaluate(render) { _ in completion() }
        }
    }

    // MARK: - Find

    func find(
        query: String,
        caseSensitive: Bool,
        mode: FindMode,
        targetIndex: Int = -1,
        completion: ((Int, Int) -> Void)? = nil
    ) {
        let trimmed = query
        guard !trimmed.isEmpty else {
            clearFind()
            completion?(-1, 0)
            return
        }
        guard isReady else {
            completion?(-1, 0)
            return
        }

        let script = Self.findScript(
            query: trimmed,
            caseSensitive: caseSensitive,
            mode: mode,
            targetIndex: targetIndex
        )
        evaluate(script) { [weak self] value in
            guard let self else { return }
            let dictionary = value as? [String: Any]
            let index = (dictionary?["index"] as? NSNumber)?.intValue ?? -1
            let total = (dictionary?["total"] as? NSNumber)?.intValue ?? 0
            self.matchCount = total
            self.currentMatchIndex = index
            completion?(index, total)
        }
    }

    func clearFind() {
        matchCount = 0
        currentMatchIndex = -1
        evaluate(Self.findScript(query: "", caseSensitive: false, mode: .clear, targetIndex: -1))
    }

    func selectedText(completion: @escaping (String) -> Void) {
        evaluate("(function(){ var s = window.getSelection(); return s ? String(s) : ''; })()") { value in
            completion((value as? String) ?? "")
        }
    }

    static func findScript(
        query: String,
        caseSensitive: Bool,
        mode: FindMode,
        targetIndex: Int
    ) -> String {
        """
        (function () {
            var QUERY = "\(HTMLText.javascriptString(caseSensitive ? query : query.lowercased()))";
            var CASE = \(caseSensitive ? "true" : "false");
            var MODE = "\(mode.rawValue)";
            var TARGET = \(targetIndex);
            var LAYER_ID = 'macdvi-find-layer';

            function removeLayer() {
                var existing = document.getElementById(LAYER_ID);
                if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
            }

            if (MODE === 'clear' || !QUERY) {
                removeLayer();
                window.__macdviFindState = null;
                return { index: -1, total: 0 };
            }

            function blockAncestor(node) {
                var element = node.parentNode;
                while (element && element.nodeType === 1) {
                    var tag = element.tagName;
                    if (tag === 'P' || tag === 'DIV' || tag === 'LI' || tag === 'TD' || tag === 'TH' ||
                        tag === 'PRE' || tag === 'BLOCKQUOTE' || tag === 'TABLE' || tag === 'H1' || tag === 'H2' ||
                        tag === 'H3' || tag === 'H4' || tag === 'H5' || tag === 'H6' || tag === 'BODY') {
                        return element;
                    }
                    element = element.parentNode;
                }
                return null;
            }

            function buildRanges() {
                var nodes = [];
                var text = '';
                var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null, false);
                var node;
                var previousBlock = null;
                while ((node = walker.nextNode())) {
                    var parent = node.parentNode;
                    var skip = false;
                    while (parent) {
                        if (parent.id === LAYER_ID || parent.tagName === 'SCRIPT' || parent.tagName === 'STYLE') {
                            skip = true;
                            break;
                        }
                        parent = parent.parentNode;
                    }
                    if (skip) continue;
                    var value = node.nodeValue || '';
                    if (!value) continue;
                    var block = blockAncestor(node);
                    if (previousBlock !== null && block !== previousBlock) text += '\\n';
                    previousBlock = block;
                    nodes.push({ node: node, start: text.length });
                    text += value;
                }

                function entryFor(position) {
                    var low = 0;
                    var high = nodes.length - 1;
                    var result = nodes.length > 0 ? nodes[0] : null;
                    while (low <= high) {
                        var middle = (low + high) >> 1;
                        if (nodes[middle].start <= position) {
                            result = nodes[middle];
                            low = middle + 1;
                        } else {
                            high = middle - 1;
                        }
                    }
                    return result;
                }

                var ranges = [];
                var hay = CASE ? text : text.toLowerCase();
                var offset = 0;
                while (offset <= hay.length) {
                    var found = hay.indexOf(QUERY, offset);
                    if (found < 0) break;
                    var startEntry = entryFor(found);
                    var endEntry = entryFor(found + QUERY.length - 1);
                    if (startEntry && endEntry) {
                        var range = document.createRange();
                        range.setStart(startEntry.node, found - startEntry.start);
                        range.setEnd(endEntry.node, (found + QUERY.length) - endEntry.start);
                        ranges.push(range);
                    }
                    offset = found + Math.max(QUERY.length, 1);
                }
                return ranges;
            }

            function render(state) {
                removeLayer();
                if (!state || state.ranges.length === 0) return;
                var layer = document.createElement('div');
                layer.id = LAYER_ID;
                layer.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none;';
                var scrollX = window.pageXOffset || 0;
                var scrollY = window.pageYOffset || 0;
                for (var i = 0; i < state.ranges.length; i++) {
                    var rects = state.ranges[i].getClientRects();
                    for (var j = 0; j < rects.length; j++) {
                        var rect = rects[j];
                        if (rect.width <= 0 || rect.height <= 0) continue;
                        var box = document.createElement('div');
                        var color = (i === state.index) ? 'rgba(255,140,0,0.55)' : 'rgba(255,235,59,0.45)';
                        box.style.cssText = 'position:absolute;background:' + color + ';border-radius:2px;';
                        box.style.left = (rect.left + scrollX) + 'px';
                        box.style.top = (rect.top + scrollY) + 'px';
                        box.style.width = rect.width + 'px';
                        box.style.height = rect.height + 'px';
                        layer.appendChild(box);
                    }
                }
                document.body.appendChild(layer);
            }

            var state = window.__macdviFindState;
            if (!state || state.query !== QUERY || state.caseSensitive !== CASE) {
                state = { query: QUERY, caseSensitive: CASE, ranges: buildRanges(), index: -1 };
                window.__macdviFindState = state;
            }

            var total = state.ranges.length;
            if (total === 0) {
                render(state);
                return { index: -1, total: 0 };
            }

            if (MODE === 'set') state.index = 0;
            else if (MODE === 'next') state.index = (state.index + 1 + total) % total;
            else if (MODE === 'prev') state.index = (state.index - 1 + total + total) % total;
            else if (MODE === 'focus') state.index = ((TARGET % total) + total) % total;

            render(state);

            var active = state.ranges[state.index];
            var rects = active.getClientRects();
            var scrollY = window.pageYOffset || 0;
            if (rects.length > 0) {
                var top = rects[0].top + scrollY;
                window.scrollTo(0, Math.max(top - (window.innerHeight / 2), 0));
            }
            return { index: state.index, total: total };
        })()
        """
    }

    // MARK: - JavaScript bridge

    private func evaluate(_ script: String, completion: ((Any?) -> Void)? = nil) {
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
            switch result {
            case .success(let value):
                completion?(value)
            case .failure(let error):
                self.lastHostScriptError = error.localizedDescription
                completion?(nil)
            }
        }
    }

    // MARK: - Snapshot

    /// Test/CLI hook for inspecting host-side state in `WKContentWorld.defaultClient`.
    func evaluateHostScript(_ script: String, completion: ((Any?) -> Void)? = nil) {
        evaluate(script, completion: completion)
    }

    func takeSnapshot(completion: @escaping (NSImage?) -> Void) {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(origin: .zero, size: bounds.size)
        configuration.snapshotWidth = NSNumber(value: Double(bounds.width))
        webView.takeSnapshot(with: configuration) { image, _ in
            completion(image)
        }
    }

    // MARK: - Links

    private func resolveLocalLink(_ url: URL) -> URL? {
        let components = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.count >= 2 else { return nil }
        let relativePath = components.dropFirst().joined(separator: "/")
        guard let resolved = LocalDocumentSchemeHandler.resolveAsset(
            relativePath: relativePath,
            baseDirectory: content.baseDirectory
        ) else { return nil }
        guard SupportedDocumentTypes.isSupportedExtension(resolved) else { return nil }
        return resolved
    }
}

extension WebDocumentView: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        handleReady()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleReady()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        if url.scheme?.lowercased() == LocalDocumentSchemeHandler.scheme {
            if navigationAction.navigationType == .linkActivated {
                if let local = resolveLocalLink(url) {
                    onLinkActivated?(local)
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
            return
        }

        if navigationAction.navigationType == .linkActivated,
           let scheme = url.scheme?.lowercased(),
           ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        if navigationAction.navigationType == .other {
            decisionHandler(.allow)
            return
        }

        decisionHandler(.cancel)
    }
}

/// Breaks the retain cycle `WKUserContentController` → handler → `WebDocumentView`.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WebDocumentView?

    init(target: WebDocumentView) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.handleScriptMessage(message)
    }
}

// MARK: - Offscreen rendering

/// Renders SVG/Markdown content offscreen for `--render-page` and for tests.
/// The caller is responsible for pumping the main run loop.
final class OffscreenWebRenderer {
    private let window: NSWindow
    private let documentView: WebDocumentView
    private let completion: (NSImage?) -> Void
    private var onBeforeSnapshot: (() -> Void)?
    private var finished = false

    init?(
        content: WebDocumentView.Content,
        viewport: CGSize,
        onBeforeSnapshot: (() -> Void)? = nil,
        completion: @escaping (NSImage?) -> Void
    ) {
        guard viewport.width >= 16, viewport.height >= 16 else { return nil }
        self.completion = completion
        self.onBeforeSnapshot = onBeforeSnapshot
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: viewport),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        documentView = WebDocumentView(content: content, frame: NSRect(origin: .zero, size: viewport))
        window.contentView = documentView
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFront(nil)
        documentView.onReady = { [weak self] in
            self?.snapshot()
        }
    }

    private func snapshot() {
        guard !finished else { return }
        finished = true
        onBeforeSnapshot?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.documentView.takeSnapshot { [weak self] image in
                guard let self else { return }
                self.window.orderOut(nil)
                self.completion(image)
            }
        }
    }

    func scrollToPage(_ pageNumber: Int) {
        documentView.scrollToContinuousPosition(Double(max(pageNumber - 1, 0)))
    }

    /// Failsafe so the caller never blocks forever when WebKit cannot load.
    func failAfter(_ seconds: TimeInterval) {        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.window.orderOut(nil)
            self.completion(nil)
        }
    }
}
