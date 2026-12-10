import AppKit
import PDFKit

final class DocumentPane: NSObject {
    let containerView = NSView()
    private let contentContainer = NSView()
    private let headerBar = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pageBadge = NSTextField(labelWithString: "")
    let syncButton = NSButton()
    private let closeButton = NSButton()
    private let trailingStack = NSStackView()

    private(set) var currentURL: URL?
    private(set) var pdfView: PDFView?
    private(set) var dviView: DVIDocumentView?
    private(set) var scrollView: NSScrollView?
    private(set) var webView: WebDocumentView?

    var isWebDocument: Bool { webView != nil }
    var isSVGDocument: Bool { webView?.isSVG ?? false }
    var isMarkdownDocument: Bool { webView?.isMarkdown ?? false }

    /// Short description of a single-page image (SVG size) or the reading progress
    /// of a reflowable document, used by the status bar and the pane badge.
    var statusDescriptor: String? {
        guard let webView else { return nil }
        if let size = webView.svgIntrinsicSize {
            return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
        }
        let percent = Int((webView.scrollFraction * 100).rounded())
        if percent <= 0 { return "Top" }
        if percent >= 100 { return "End" }
        return "\(percent)%"
    }

    private var pdfPageChangeObserver: NSObjectProtocol?
    private var pdfScaleChangeObserver: NSObjectProtocol?
    private var scrollViewBoundsObserver: NSObjectProtocol?
    private var isRestoringPage = false
    private var headerHeightConstraint: NSLayoutConstraint?

    let navigationHistory = PageNavigationHistory()
    private var isNavigatingHistory = false
    private var pageSettleTimer: Timer?

    let findBar = FindBarView()
    private var findBarHeightConstraint: NSLayoutConstraint?
    private let dviSearchEngine = DVISearchEngine()

    private let warningBar = NSView()
    private var warningBarHeightConstraint: NSLayoutConstraint?
    private let warningIcon = NSImageView()
    private let warningLabel = NSTextField(labelWithString: "")
    private let closeWarningButton = NSButton()
    private(set) var currentWarnings: [String] = []

    var warnings: [String] {
        if !currentWarnings.isEmpty {
            return currentWarnings
        }
        if let webView {
            return webView.content.warnings
        }
        return dviView?.document?.warnings ?? []
    }

    private(set) var searchQuery: String = ""
    private(set) var isCaseSensitive: Bool = false
    private var dviMatches: [DVISearchMatch] = []
    private var pdfMatches: [PDFSelection] = []
    private(set) var currentMatchIndex: Int = -1

    var isFindBarVisible: Bool {
        !findBar.isHidden
    }

    var isTwoPageView: Bool = false {
        didSet {
            pdfView?.displayMode = isTwoPageView ? .twoUpContinuous : .singlePageContinuous
            pdfView?.displaysAsBook = false
            dviView?.isTwoPageView = isTwoPageView
            if autoScaleMode == .width {
                fitWidth()
            } else if autoScaleMode == .height {
                fitHeight()
            }
            updateBadge()
        }
    }

    typealias AutoScaleMode = DocumentAutoScaleMode

    var autoScaleMode: AutoScaleMode = .none {
        didSet {
            guard autoScaleMode != .none else {
                pdfView?.autoScales = false
                dviView?.autoScaleMode = .none
                webView?.autoScaleMode = .none
                return
            }
            switch autoScaleMode {
            case .width:
                if let pv = pdfView { applyPDFZoomToFitWidth(pv) }
                dviView?.autoScaleMode = .width
                webView?.autoScaleMode = .width
            case .height:
                if let pv = pdfView { applyPDFZoomToFitHeight(pv) }
                dviView?.autoScaleMode = .height
                webView?.autoScaleMode = .height
            case .none:
                break
            }
        }
    }

    var autoScales: Bool {
        get { autoScaleMode != .none }
        set {
            autoScaleMode = newValue ? .width : .none
        }
    }

    var showHeader: Bool = false {
        didSet {
            headerBar.isHidden = !showHeader
            headerHeightConstraint?.constant = showHeader ? 30 : 0
        }
    }

    var showCloseButton: Bool = false {
        didSet {
            closeButton.isHidden = !showCloseButton
        }
    }

    var showSyncButton: Bool = false {
        didSet {
            syncButton.isHidden = !showSyncButton
        }
    }

    var isFocused: Bool = false {
        didSet {
            guard oldValue != isFocused else { return }
            titleLabel.textColor = isFocused ? .labelColor : .secondaryLabelColor
            titleLabel.font = .systemFont(ofSize: 12, weight: isFocused ? .bold : .medium)
            headerBar.layer?.backgroundColor = isFocused
                ? NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
                : NSColor.windowBackgroundColor.cgColor
        }
    }

    var onClose: (() -> Void)?
    var onSyncToggle: (() -> Void)?
    var onPaneActivated: ((DocumentPane) -> Void)?
    var onScroll: ((DocumentPane) -> Void)?
    var onPageChange: ((DocumentPane) -> Void)?
    var onScaleChange: ((DocumentPane) -> Void)?
    var onSyncTeXBackward: ((SyncTeXResult) -> Void)?
    var onDocumentReloaded: ((DocumentPane) -> Void)?
    var onOpenLinkedDocument: ((URL) -> Void)?

    private(set) var fileWatcher: DocumentFileWatcher?
    private(set) var isReloading = false

    override init() {
        super.init()
        setupViews()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppSettingsDidChange),
            name: .appSettingsDidChange,
            object: nil
        )
    }

    deinit {
        stopFileWatcher()
        cleanUpObservers()
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: contentContainer)
        NotificationCenter.default.removeObserver(self)
    }

    private func setupViews() {
        containerView.translatesAutoresizingMaskIntoConstraints = false
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false

        headerBar.wantsLayer = true
        headerBar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        headerBar.isHidden = true

        let headerClickRecognizer = NSClickGestureRecognizer(target: self, action: #selector(headerBarClicked))
        headerBar.addGestureRecognizer(headerClickRecognizer)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        pageBadge.translatesAutoresizingMaskIntoConstraints = false
        pageBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pageBadge.textColor = .secondaryLabelColor

        syncButton.translatesAutoresizingMaskIntoConstraints = false
        syncButton.bezelStyle = .roundRect
        syncButton.controlSize = .small
        syncButton.font = .systemFont(ofSize: 11, weight: .medium)
        syncButton.imagePosition = .noImage
        syncButton.target = self
        syncButton.action = #selector(syncButtonClicked)
        syncButton.isHidden = true

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeButtonClicked)
        closeButton.isHidden = true

        trailingStack.translatesAutoresizingMaskIntoConstraints = false
        trailingStack.orientation = .horizontal
        trailingStack.alignment = .centerY
        trailingStack.spacing = 8
        trailingStack.addArrangedSubview(pageBadge)
        trailingStack.addArrangedSubview(syncButton)
        trailingStack.addArrangedSubview(closeButton)

        headerBar.addSubview(titleLabel)
        headerBar.addSubview(trailingStack)

        let bottomBorder = NSBox()
        bottomBorder.translatesAutoresizingMaskIntoConstraints = false
        bottomBorder.boxType = .separator
        headerBar.addSubview(bottomBorder)

        warningBar.translatesAutoresizingMaskIntoConstraints = false
        warningBar.wantsLayer = true
        warningBar.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.12).cgColor
        warningBar.isHidden = true

        warningIcon.translatesAutoresizingMaskIntoConstraints = false
        warningIcon.image = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill",
            accessibilityDescription: "Warning"
        )
        warningIcon.contentTintColor = .systemOrange

        warningLabel.translatesAutoresizingMaskIntoConstraints = false
        warningLabel.font = .systemFont(ofSize: 11, weight: .medium)
        warningLabel.textColor = .labelColor
        warningLabel.lineBreakMode = .byTruncatingTail
        warningLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        closeWarningButton.translatesAutoresizingMaskIntoConstraints = false
        closeWarningButton.bezelStyle = .inline
        closeWarningButton.isBordered = false
        closeWarningButton.image = NSImage(
            systemSymbolName: "xmark.circle.fill",
            accessibilityDescription: "Dismiss Warning"
        )
        closeWarningButton.contentTintColor = .secondaryLabelColor
        closeWarningButton.target = self
        closeWarningButton.action = #selector(dismissWarningBar)

        let warningBottomBorder = NSBox()
        warningBottomBorder.translatesAutoresizingMaskIntoConstraints = false
        warningBottomBorder.boxType = .separator

        warningBar.addSubview(warningIcon)
        warningBar.addSubview(warningLabel)
        warningBar.addSubview(closeWarningButton)
        warningBar.addSubview(warningBottomBorder)

        containerView.addSubview(headerBar)
        containerView.addSubview(findBar)
        containerView.addSubview(warningBar)
        containerView.addSubview(contentContainer)

        let headerHeight = headerBar.heightAnchor.constraint(equalToConstant: 0)
        headerHeightConstraint = headerHeight

        let findBarHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        findBarHeightConstraint = findBarHeight
        findBar.isHidden = true

        let warningHeight = warningBar.heightAnchor.constraint(equalToConstant: 0)
        warningBarHeightConstraint = warningHeight

        findBar.onSearchTextChanged = { [weak self] text in
            guard let self else { return }
            self.performSearch(query: text, caseSensitive: self.findBar.isCaseSensitive)
        }
        findBar.onNextMatch = { [weak self] in
            self?.findNext()
        }
        findBar.onPreviousMatch = { [weak self] in
            self?.findPrevious()
        }
        findBar.onToggleMatchCase = { [weak self] isCase in
            guard let self else { return }
            self.performSearch(query: self.searchQuery, caseSensitive: isCase)
        }
        findBar.onClose = { [weak self] in
            self?.hideFindBar()
        }

        NSLayoutConstraint.activate([
            headerHeight,
            headerBar.topAnchor.constraint(equalTo: containerView.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -8),

            trailingStack.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            trailingStack.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),

            bottomBorder.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor),
            bottomBorder.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor),
            bottomBorder.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),
            bottomBorder.heightAnchor.constraint(equalToConstant: 1),

            findBarHeight,
            findBar.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            findBar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),

            warningHeight,
            warningBar.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            warningBar.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            warningBar.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),

            warningIcon.leadingAnchor.constraint(equalTo: warningBar.leadingAnchor, constant: 10),
            warningIcon.centerYAnchor.constraint(equalTo: warningBar.centerYAnchor),
            warningIcon.widthAnchor.constraint(equalToConstant: 14),
            warningIcon.heightAnchor.constraint(equalToConstant: 14),

            warningLabel.leadingAnchor.constraint(equalTo: warningIcon.trailingAnchor, constant: 6),
            warningLabel.centerYAnchor.constraint(equalTo: warningBar.centerYAnchor),
            warningLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeWarningButton.leadingAnchor, constant: -6),

            closeWarningButton.trailingAnchor.constraint(equalTo: warningBar.trailingAnchor, constant: -8),
            closeWarningButton.centerYAnchor.constraint(equalTo: warningBar.centerYAnchor),
            closeWarningButton.widthAnchor.constraint(equalToConstant: 14),
            closeWarningButton.heightAnchor.constraint(equalToConstant: 14),

            warningBottomBorder.leadingAnchor.constraint(equalTo: warningBar.leadingAnchor),
            warningBottomBorder.trailingAnchor.constraint(equalTo: warningBar.trailingAnchor),
            warningBottomBorder.bottomAnchor.constraint(equalTo: warningBar.bottomAnchor),
            warningBottomBorder.heightAnchor.constraint(equalToConstant: 1),

            contentContainer.topAnchor.constraint(equalTo: warningBar.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
        ])

        contentContainer.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(contentContainerFrameDidChange),
            name: NSView.frameDidChangeNotification,
            object: contentContainer
        )
    }

    @objc private func contentContainerFrameDidChange() {
        guard autoScaleMode != .none else { return }
        switch autoScaleMode {
        case .width:
            if let pv = pdfView { applyPDFZoomToFitWidth(pv) }
            if let dv = dviView { dv.applyZoomToFitWidth() }
            webView?.applyAutoScale()
        case .height:
            if let pv = pdfView { applyPDFZoomToFitHeight(pv) }
            if let dv = dviView { dv.applyZoomToFitHeight() }
            webView?.applyAutoScale()
        case .none:
            break
        }
    }

    @objc private func headerBarClicked() {
        makeFirstResponder()
        onPaneActivated?(self)
    }

    @objc private func syncButtonClicked() {
        onSyncToggle?()
    }

    func setSyncState(isLocked: Bool, offsetText: String?) {
        syncButton.image = nil
        syncButton.imagePosition = .noImage
        if isLocked {
            let offsetSuffix = (offsetText != nil && !offsetText!.isEmpty) ? " (\(offsetText!))" : ""
            syncButton.title = "🔒 In Sync\(offsetSuffix)"
            syncButton.contentTintColor = .systemGreen
            syncButton.toolTip = "Sync is locked\(offsetSuffix). Click to unlock and manually align pages (⌥⌘S)"
        } else {
            syncButton.title = "🔓 Lock Sync"
            syncButton.contentTintColor = .systemBlue
            syncButton.toolTip = "Align pages manually, then click here to lock sync (⌥⌘S)"
        }
    }

    @objc private func closeButtonClicked() {
        onClose?()
    }

    @objc private func handleAppSettingsDidChange() {
        if AppSettings.shared.isAutoReloadEnabled {
            if fileWatcher == nil, let url = currentURL {
                setupFileWatcher(for: url)
            }
        } else {
            stopFileWatcher()
        }
        webView?.applyBackground()
    }

    func setupFileWatcher(for url: URL) {
        stopFileWatcher()
        guard AppSettings.shared.isAutoReloadEnabled else { return }
        let watcher = DocumentFileWatcher(url: url)
        watcher.onChange = { [weak self] in
            guard let self else { return }
            guard let currentURL = self.currentURL, currentURL.matchesDocumentURL(url) else { return }
            self.reload(isAutomatic: true)
        }
        watcher.start()
        self.fileWatcher = watcher
    }

    func stopFileWatcher() {
        fileWatcher?.stop()
        fileWatcher = nil
    }

    func load(url: URL, completion: @escaping (Result<DVIDocumentLoadResult, Error>) -> Void) {
        stopFileWatcher()
        saveCurrentPage()
        currentURL = url
        dviSearchEngine.clearCache()
        titleLabel.stringValue = url.lastPathComponent
        showLoading(message: "Opening \(url.lastPathComponent)...")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try DVIDocumentLoader.load(url: url) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let loadResult):
                    self.present(
                        loadResult,
                        originalURL: url,
                        initialPosition: nil,
                        initialPage: nil,
                        initialZoom: nil,
                        initialMode: nil
                    ) {
                        self.updateBadge()
                        if self.isFindBarVisible && !self.searchQuery.isEmpty {
                            self.performSearch(query: self.searchQuery, caseSensitive: self.isCaseSensitive)
                        }
                        self.setupFileWatcher(for: url)
                        completion(.success(loadResult))
                    }
                case .failure(let error):
                    self.showError(error)
                    completion(.failure(error))
                }
            }
        }
    }

    func reload(isAutomatic: Bool = false, completion: ((Result<DVIDocumentLoadResult, Error>) -> Void)? = nil) {
        guard let url = currentURL else {
            let error = DVIDocumentLoadError(
                message: "No document is currently open to reload.",
                nativeMessage: "No document open",
                conversionMessage: "No document open"
            )
            completion?(.failure(error))
            return
        }

        guard !isReloading else {
            let error = DVIDocumentLoadError(
                message: "A reload operation is already in progress.",
                nativeMessage: "Reload in progress",
                conversionMessage: "Reload in progress"
            )
            completion?(.failure(error))
            return
        }

        isReloading = true
        let savedPosition = continuousPosition
        let savedPage = currentPageIndex
        let savedZoom = zoomFactor
        let savedMode = autoScaleMode
        let savedQuery = searchQuery
        let savedCase = isCaseSensitive
        let wasFindVisible = isFindBarVisible

        if !isAutomatic {
            showLoading(message: "Reloading \(url.lastPathComponent)...")
        }

        attemptReload(
            url: url,
            isAutomatic: isAutomatic,
            remainingRetries: isAutomatic ? 3 : 0,
            retryDelay: 0.25
        ) { [weak self] result in
            guard let self else { return }
            self.isReloading = false

            switch result {
            case .success(let loadResult):
                self.fileWatcher?.updateSnapshot()
                SyncTeXService.shared.invalidate(for: url)
                self.dviSearchEngine.clearCache()

                self.present(
                    loadResult,
                    originalURL: url,
                    initialPosition: savedPosition,
                    initialPage: savedPage,
                    initialZoom: savedZoom,
                    initialMode: savedMode
                ) {
                    self.updateBadge()

                    if wasFindVisible && !savedQuery.isEmpty {
                        self.performSearch(query: savedQuery, caseSensitive: savedCase)
                    }

                    self.onPageChange?(self)
                    self.onScaleChange?(self)
                    self.onDocumentReloaded?(self)
                    completion?(.success(loadResult))
                }

            case .failure(let error):
                if !isAutomatic {
                    self.showError(error)
                }
                completion?(.failure(error))
            }
        }
    }

    private func attemptReload(
        url: URL,
        isAutomatic: Bool,
        remainingRetries: Int,
        retryDelay: TimeInterval,
        completion: @escaping (Result<DVIDocumentLoadResult, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try DVIDocumentLoader.load(url: url) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let loadResult):
                    completion(.success(loadResult))
                case .failure(let error):
                    if isAutomatic && remainingRetries > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
                            guard let self, self.isReloading else { return }
                            self.attemptReload(
                                url: url,
                                isAutomatic: isAutomatic,
                                remainingRetries: remainingRetries - 1,
                                retryDelay: retryDelay,
                                completion: completion
                            )
                        }
                    } else {
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    private func present(
        _ loadResult: DVIDocumentLoadResult,
        originalURL: URL,
        initialPosition: Double?,
        initialPage: Int?,
        initialZoom: CGFloat?,
        initialMode: AutoScaleMode?,
        completion: @escaping () -> Void
    ) {
        switch loadResult {
        case .pdf(let conversion):
            showPDF(
                url: conversion.pdfURL,
                originalURL: originalURL,
                warnings: conversion.warnings,
                initialPosition: initialPosition,
                initialPage: initialPage,
                initialZoom: initialZoom,
                initialMode: initialMode
            )
            completion()
        case .native(let document):
            showNative(
                document: document,
                initialPosition: initialPosition,
                initialPage: initialPage,
                initialZoom: initialZoom,
                initialMode: initialMode
            )
            completion()
        case .svg(let document):
            showWeb(
                content: .svg(document),
                originalURL: originalURL,
                initialPosition: initialPosition,
                initialZoom: initialZoom,
                initialMode: initialMode,
                completion: completion
            )
        case .markdown(let document):
            showWeb(
                content: .markdown(document),
                originalURL: originalURL,
                initialPosition: initialPosition,
                initialZoom: initialZoom,
                initialMode: initialMode,
                completion: completion
            )
        }
    }

    private func showWeb(
        content: WebDocumentView.Content,
        originalURL: URL,
        initialPosition: Double?,
        initialZoom: CGFloat?,
        initialMode: AutoScaleMode?,
        completion: @escaping () -> Void
    ) {
        if let initialMode {
            self.autoScaleMode = initialMode
        }
        cleanUpObservers()
        pdfView = nil
        dviView = nil
        scrollView = nil
        hideWarningBar()

        let wv = WebDocumentView(content: content)
        wv.translatesAutoresizingMaskIntoConstraints = false
        webView = wv
        wv.autoScaleMode = autoScaleMode

        if !content.warnings.isEmpty {
            showWarnings(content.warnings)
        }

        wv.onMouseDown = { [weak self] in
            guard let self else { return }
            self.onPaneActivated?(self)
        }
        wv.onPageDown = { [weak self] in self?.pageDown(nil) }
        wv.onPageUp = { [weak self] in self?.pageUp(nil) }
        wv.onScroll = { [weak self] in
            guard let self, !self.isRestoringPage else { return }
            self.saveCurrentPage()
            self.updateBadge()
            self.schedulePageSettleRecording()
            self.onScroll?(self)
            self.onPageChange?(self)
        }
        wv.onLinkActivated = { [weak self] url in
            self?.onOpenLinkedDocument?(url)
        }
        wv.onZoomChange = { [weak self] in
            guard let self else { return }
            self.onScaleChange?(self)
        }

        replaceContent(with: wv)
        pinToContainer(wv)
        contentContainer.layoutSubtreeIfNeeded()

        isRestoringPage = true
        let savedFraction = content.isSVG
            ? nil
            : DocumentHistoryStore.lastViewedScrollFraction(for: originalURL)

        wv.onReady = { [weak self, weak wv] in
            guard let self, let wv else { return }
            if let initialZoom, initialZoom > 0, self.autoScaleMode == .none {
                wv.setZoom(initialZoom)
            }
            if self.autoScaleMode != .none {
                wv.applyAutoScale()
            }
            if let initialPosition {
                wv.scrollToContinuousPosition(initialPosition)
            } else if let savedFraction, savedFraction > 0.001 {
                wv.scrollToFraction(savedFraction)
            } else {
                wv.scrollToTop()
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isRestoringPage = false
                self.navigationHistory.clear()
                self.navigationHistory.record(pageNumber: self.currentPageNumber)
                self.updateBadge()
                self.onScaleChange?(self)
                completion()
            }
        }
    }

    private func showLoading(message: String) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.startAnimation(nil)

        let label = NSTextField(labelWithString: message)
        label.textColor = .secondaryLabelColor

        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(label)
        replaceContent(with: stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor)
        ])
    }

    private func showError(_ error: Error) {
        let label = NSTextField(wrappingLabelWithString: error.localizedDescription)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        replaceContent(with: label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: contentContainer.widthAnchor, multiplier: 0.8)
        ])
    }

    private func showPDF(
        url: URL,
        originalURL: URL,
        warnings: [String] = [],
        initialPosition: Double? = nil,
        initialPage: Int? = nil,
        initialZoom: CGFloat? = nil,
        initialMode: AutoScaleMode? = nil
    ) {
        if let initialMode {
            self.autoScaleMode = initialMode
        }
        hideWarningBar()
        cleanUpObservers()
        let pv = MacDVIPDFView()
        self.pdfView = pv
        self.dviView = nil
        self.webView = nil
        self.scrollView = nil

        pv.onCommandClick = { [weak self] pagePoint, page in
            guard let self, let doc = self.pdfView?.document else { return }
            let pageIdx = doc.index(for: page)
            guard pageIdx != NSNotFound else { return }
            let pageNum = pageIdx + 1
            let bounds = page.bounds(for: .cropBox)
            let synctexY = bounds.height - pagePoint.y
            let synctexPt = CGPoint(x: pagePoint.x, y: synctexY)
            if let result = self.backwardSync(page: pageNum, point: synctexPt) {
                let pdfY = bounds.height - result.rect.maxY
                let pdfRect = CGRect(x: result.rect.minX, y: pdfY, width: result.rect.width, height: result.rect.height)
                (self.pdfView as? MacDVIPDFView)?.showHighlight(rect: pdfRect, on: page)
            }
        }

        pv.translatesAutoresizingMaskIntoConstraints = false
        pv.onScrollPageDown = { [weak self, weak pv] in
            guard let self, let pv else { return false }
            if self.autoScaleMode == .height || self.autoScaleMode == .width {
                if pv.canGoToNextPage {
                    pv.goToNextPage(nil)
                    if let cur = pv.currentPage {
                        self.positionPDFViewAtTop(pv, page: cur)
                    }
                }
                self.updateBadge()
                return true
            }
            return false
        }

        pv.onScrollPageUp = { [weak self, weak pv] in
            guard let self, let pv else { return false }
            if self.autoScaleMode == .height || self.autoScaleMode == .width {
                if pv.canGoToPreviousPage {
                    pv.goToPreviousPage(nil)
                    if let cur = pv.currentPage {
                        self.positionPDFViewAtTop(pv, page: cur)
                    }
                }
                self.updateBadge()
                return true
            }
            return false
        }

        pv.displayMode = isTwoPageView ? .twoUpContinuous : .singlePageContinuous
        pv.displaysAsBook = false
        pv.displaysPageBreaks = true
        pv.backgroundColor = .windowBackgroundColor

        let document = PDFDocument(url: url)
        pv.document = document
        replaceContent(with: pv)
        pinToContainer(pv)
        contentContainer.layoutSubtreeIfNeeded()

        // Show warnings for any non-embedded fonts that could not be resolved
        // from system fonts or TeX Live.
        if !warnings.isEmpty {
            showWarnings(warnings)
        }

        let targetIndex: Int
        if let initialPage, initialPage >= 0, let count = document?.pageCount, initialPage < count {
            targetIndex = initialPage
        } else if let saved = DocumentHistoryStore.lastViewedPage(for: originalURL),
           let count = document?.pageCount, saved >= 0 && saved < count {
            targetIndex = saved
        } else {
            targetIndex = 0
        }
        let targetPage = document?.page(at: targetIndex)

        if autoScaleMode == .width {
            applyPDFZoomToFitWidth(pv, page: targetPage)
        } else if autoScaleMode == .height {
            applyPDFZoomToFitHeight(pv, page: targetPage, reposition: false)
        } else {
            pv.autoScales = false
            if let zoom = initialZoom, zoom > 0 {
                pv.scaleFactor = zoom
            }
        }

        if let pos = initialPosition {
            isRestoringPage = true
            if autoScaleMode == .height {
                let pageProgress = pos - floor(pos)
                if pageProgress < 0.05, let targetPage {
                    positionPDFViewAtTop(pv, page: targetPage)
                } else {
                    scrollToContinuousPosition(pos)
                }
            } else {
                scrollToContinuousPosition(pos)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.autoScaleMode == .height {
                    self.applyPDFZoomToFitHeight(pv, page: targetPage, reposition: false)
                    let pageProgress = pos - floor(pos)
                    if pageProgress < 0.05, let targetPage {
                        self.positionPDFViewAtTop(pv, page: targetPage)
                    } else {
                        self.scrollToContinuousPosition(pos)
                    }
                } else if self.autoScaleMode == .width {
                    self.applyPDFZoomToFitWidth(pv, page: targetPage)
                    self.scrollToContinuousPosition(pos)
                } else {
                    self.scrollToContinuousPosition(pos)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isRestoringPage = false
                    self.navigationHistory.clear()
                    self.navigationHistory.record(pageNumber: self.currentPageNumber)
                }
            }
        } else if let targetPage {
            isRestoringPage = true
            positionPDFViewAtTop(pv, page: targetPage)
            DispatchQueue.main.async { [weak self, weak pv] in
                guard let self, let pv else { return }
                if self.autoScaleMode == .height {
                    self.applyPDFZoomToFitHeight(pv, page: targetPage, reposition: true)
                } else if self.autoScaleMode == .width {
                    self.applyPDFZoomToFitWidth(pv, page: targetPage)
                    self.positionPDFViewAtTop(pv, page: targetPage)
                } else {
                    self.positionPDFViewAtTop(pv, page: targetPage)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isRestoringPage = false
                    self.navigationHistory.clear()
                    self.navigationHistory.record(pageNumber: targetIndex + 1)
                }
            }
        } else {
            navigationHistory.clear()
            navigationHistory.record(pageNumber: 1)
        }

        pdfPageChangeObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged,
            object: pv,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.saveCurrentPage()
            self.updateBadge()
            self.schedulePageSettleRecording()
            self.onPageChange?(self)
        }

        pdfScaleChangeObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewScaleChanged,
            object: pv,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.onScaleChange?(self)
        }

        // Attach scroll clip view observer for live scroll synchronization
        if let scroll = pv.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView {
            scroll.contentView.postsBoundsChangedNotifications = true
            scrollViewBoundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView,
                queue: .main
            ) { [weak self] _ in
                guard let self, !self.isRestoringPage else { return }
                self.onScroll?(self)
            }
        }
    }

    private func showNative(
        document: DVIDocument,
        initialPosition: Double? = nil,
        initialPage: Int? = nil,
        initialZoom: CGFloat? = nil,
        initialMode: AutoScaleMode? = nil
    ) {
        if let initialMode {
            self.autoScaleMode = initialMode
        }
        hideWarningBar()
        cleanUpObservers()
        self.pdfView = nil
        self.webView = nil

        let sv = NSScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = true
        sv.autohidesScrollers = false
        sv.backgroundColor = .windowBackgroundColor
        sv.drawsBackground = true

        let dv = DVIDocumentView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        dv.document = document
        dv.isTwoPageView = isTwoPageView
        dv.onCommandClick = { [weak self] pageIndex, pt in
            guard let self else { return }
            let pageNum = pageIndex + 1
            if let result = self.backwardSync(page: pageNum, point: pt) {
                self.dviView?.showSyncTeXHighlight(pageIndex: pageIndex, rect: result.rect)
            }
        }
        dv.onMissingFontsEncountered = { [weak self] missing in
            guard let self else { return }
            var current = self.currentWarnings
            for fontName in missing {
                let warning = "Font '\(fontName)' was not found."
                if !current.contains(warning) {
                    current.append(warning)
                }
            }
            self.showWarnings(current)
            self.onScaleChange?(self)
        }
        sv.documentView = dv
        self.dviView = dv
        self.scrollView = sv

        if !document.warnings.isEmpty {
            showWarnings(document.warnings)
        } else {
            hideWarningBar()
        }

        replaceContent(with: sv)
        pinToContainer(sv)
        contentContainer.layoutSubtreeIfNeeded()
        sv.layoutSubtreeIfNeeded()

        let targetIndex: Int
        if let initialPage, initialPage >= 0, initialPage < document.pages.count {
            targetIndex = initialPage
        } else if let saved = DocumentHistoryStore.lastViewedPage(for: document.url),
           saved >= 0 && saved < document.pages.count {
            targetIndex = saved
        } else {
            targetIndex = 0
        }

        dv.autoScaleMode = autoScaleMode
        if autoScaleMode == .none, let zoom = initialZoom, zoom > 0 {
            dv.zoom = zoom
        } else if autoScaleMode == .height {
            dv.applyZoomToFitHeight(targetPageIndex: targetIndex)
        } else if autoScaleMode == .width {
            dv.applyZoomToFitWidth()
        }

        if let pos = initialPosition {
            isRestoringPage = true
            scrollToContinuousPosition(pos)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.autoScaleMode == .height {
                    dv.applyZoomToFitHeight(targetPageIndex: targetIndex)
                    dv.scrollToPage(index: targetIndex)
                } else if self.autoScaleMode == .width {
                    dv.applyZoomToFitWidth()
                    self.scrollToContinuousPosition(pos)
                } else {
                    self.scrollToContinuousPosition(pos)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isRestoringPage = false
                    self.navigationHistory.clear()
                    self.navigationHistory.record(pageNumber: self.currentPageNumber)
                }
            }
        } else {
            isRestoringPage = true
            dv.scrollToPage(index: targetIndex)
            DispatchQueue.main.async { [weak self, weak dv] in
                guard let self, let dv else { return }
                if self.autoScaleMode == .height {
                    dv.applyZoomToFitHeight(targetPageIndex: targetIndex)
                } else if self.autoScaleMode == .width {
                    dv.applyZoomToFitWidth()
                }
                dv.scrollToPage(index: targetIndex)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isRestoringPage = false
                    self.navigationHistory.clear()
                    self.navigationHistory.record(pageNumber: targetIndex + 1)
                }
            }
        }

        sv.contentView.postsBoundsChangedNotifications = true
        scrollViewBoundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: sv.contentView,
            queue: .main
        ) { [weak self] _ in
            guard let self, !self.isRestoringPage else { return }
            self.saveCurrentPage()
            self.updateBadge()
            self.schedulePageSettleRecording()
            self.onScroll?(self)
            self.onPageChange?(self)
        }
    }

    func showWarnings(_ warnings: [String]) {
        currentWarnings = warnings
        guard !warnings.isEmpty else {
            hideWarningBar()
            return
        }
        let missingFonts = extractMissingFontNames(from: warnings.filter { $0.contains("was not found") })
        let summary: String
        if !missingFonts.isEmpty {
            if missingFonts.count == 1 {
                summary = "Warning: Font '\(missingFonts[0])' was not found. Missing glyphs are indicated."
            } else {
                summary = "Warning: Missing fonts: \(missingFonts.joined(separator: ", ")). Missing glyphs are indicated."
            }
        } else {
            summary = "Warning: \(warnings[0])"
        }
        warningLabel.stringValue = summary
        let fullText = warnings.joined(separator: "\n")
        warningBar.toolTip = fullText
        warningLabel.toolTip = fullText
        warningBar.isHidden = false
        warningBarHeightConstraint?.constant = 28
        onScaleChange?(self)
    }

    func hideWarningBar() {
        currentWarnings = []
        warningBar.isHidden = true
        warningBarHeightConstraint?.constant = 0
        onScaleChange?(self)
    }

    @objc private func dismissWarningBar() {
        warningBar.isHidden = true
        warningBarHeightConstraint?.constant = 0
    }

    private func extractMissingFontNames(from warnings: [String]) -> [String] {
        var names: [String] = []
        for warning in warnings {
            if let firstQuote = warning.firstIndex(of: "'"),
               let secondQuote = warning[warning.index(after: firstQuote)...].firstIndex(of: "'") {
                let name = String(warning[warning.index(after: firstQuote)..<secondQuote])
                if !names.contains(name) {
                    names.append(name)
                }
            }
        }
        return names
    }

    private func replaceContent(with view: NSView) {
        contentContainer.subviews.forEach { $0.removeFromSuperview() }
        contentContainer.addSubview(view)
    }

    private func pinToContainer(_ view: NSView) {
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            view.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
        ])
    }

    private func positionPDFViewAtTop(_ pv: PDFView, page: PDFPage) {
        containerView.window?.contentView?.layoutSubtreeIfNeeded()
        pv.layoutDocumentView()

        let pageBounds = page.bounds(for: pv.displayBox)
        let topOfPage = PDFDestination(
            page: page,
            at: CGPoint(x: pageBounds.midX, y: pageBounds.maxY)
        )
        pv.go(to: topOfPage)
    }

    func cleanUpObservers() {
        pageSettleTimer?.invalidate()
        pageSettleTimer = nil
        if let o = pdfPageChangeObserver {
            NotificationCenter.default.removeObserver(o)
            pdfPageChangeObserver = nil
        }
        if let o = pdfScaleChangeObserver {
            NotificationCenter.default.removeObserver(o)
            pdfScaleChangeObserver = nil
        }
        if let o = scrollViewBoundsObserver {
            NotificationCenter.default.removeObserver(o)
            scrollViewBoundsObserver = nil
        }
    }

    func saveCurrentPage() {
        guard let currentURL, !isRestoringPage else { return }
        if let webView {
            DocumentHistoryStore.setLastViewedScrollFraction(webView.scrollFraction, for: currentURL)
            return
        }
        let index = currentPageIndex
        if index >= 0 {
            DocumentHistoryStore.setLastViewedPage(index, for: currentURL)
        }
    }

    func updateBadge() {
        if let webView {
            if let size = webView.svgIntrinsicSize {
                pageBadge.stringValue = "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
            } else {
                let percent = Int((webView.scrollFraction * 100).rounded())
                if percent <= 0 {
                    pageBadge.stringValue = "Top"
                } else if webView.scrollFraction >= 0.999 {
                    pageBadge.stringValue = "End"
                } else {
                    pageBadge.stringValue = "\(percent)%"
                }
            }
            return
        }
        let total = totalPages
        let current = currentPageNumber
        guard total > 0 else {
            pageBadge.stringValue = ""
            return
        }
        if isTwoPageView && total > 1 {
            let second = min(current + 1, total)
            if second > current {
                pageBadge.stringValue = "Pages \(current)–\(second) of \(total)"
            } else {
                pageBadge.stringValue = "Page \(current) of \(total)"
            }
        } else {
            pageBadge.stringValue = "Page \(current) of \(total)"
        }
    }

    func makeFirstResponder() {
        if let pv = pdfView {
            containerView.window?.makeFirstResponder(pv)
        } else if let dv = dviView {
            containerView.window?.makeFirstResponder(dv)
        } else if let wv = webView {
            containerView.window?.makeFirstResponder(wv.webView)
        }
    }

    // MARK: - Printing

    func printDocument() {
        guard currentURL != nil, let window = containerView.window else {
            NSSound.beep()
            return
        }

        if let pv = pdfView, let document = pv.document, document.pageCount > 0 {
            let printView = PDFPrintView(document: document)
            let printInfo = DocumentPrinting.printInfo(forPageSize: printView.paperSize)
            runPrintOperation(NSPrintOperation(view: printView, printInfo: printInfo), in: window)
            return
        }

        if let dv = dviView, let document = dv.document, !document.pages.isEmpty {
            let printView = DVIPrintView(document: document)
            let printInfo = DocumentPrinting.printInfo(forPageSize: printView.paperSize)
            runPrintOperation(NSPrintOperation(view: printView, printInfo: printInfo), in: window)
            return
        }

        if let wv = webView, wv.isDocumentReady {
            let printInfo = DocumentPrinting.webPrintInfo()
            let operation = wv.webView.printOperation(with: printInfo)
            operation.view?.frame = wv.webView.bounds
            runPrintOperation(operation, in: window)
            return
        }

        NSSound.beep()
    }

    private func runPrintOperation(_ operation: NSPrintOperation, in window: NSWindow) {
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    // MARK: - Navigation & Zoom

    func zoomIn() {
        adjustZoom(by: 1.2)
    }

    func zoomOut() {
        adjustZoom(by: 1.0 / 1.2)
    }

    func actualSize() {
        autoScaleMode = .none
        if let pv = pdfView {
            pv.autoScales = false
            pv.scaleFactor = 1.0
        }
        if let dv = dviView {
            dv.autoScaleMode = .none
            dv.zoom = 1.0
        }
        webView?.actualSize()
        onScaleChange?(self)
    }

    func zoomToFit() {
        fitWidth()
    }

    func zoomToFitWidth() {
        fitWidth()
    }

    func zoomToFitHeight() {
        fitHeight()
    }

    func fitWidth() {
        autoScaleMode = .width
        if let pv = pdfView {
            applyPDFZoomToFitWidth(pv)
        }
        if let dv = dviView {
            dv.autoScaleMode = .width
            dv.applyZoomToFitWidth()
        }
        webView?.fitWidth()
        onScaleChange?(self)
    }

    func fitHeight() {
        autoScaleMode = .height
        if let pv = pdfView {
            applyPDFZoomToFitHeight(pv)
        }
        if let dv = dviView {
            dv.autoScaleMode = .height
            dv.applyZoomToFitHeight()
            dv.scrollToPage(index: dv.currentPageIndex)
        }
        webView?.fitHeight()
        onScaleChange?(self)
    }

    private func adjustZoom(by multiplier: CGFloat) {
        autoScaleMode = .none
        if let pv = pdfView {
            pv.autoScales = false
            pv.scaleFactor = min(max(pv.scaleFactor * multiplier, 0.1), 8.0)
        }
        if let dv = dviView {
            dv.autoScaleMode = .none
            dv.zoom *= multiplier
        }
        if let wv = webView {
            wv.setZoom(wv.zoom * multiplier)
        }
        onScaleChange?(self)
    }

    private func applyPDFZoomToFitWidth(_ pv: PDFView, page: PDFPage? = nil, isRetry: Bool = false) {
        guard let doc = pv.document, doc.pageCount > 0 else { return }
        guard let page = page ?? pv.currentPage ?? doc.page(at: 0) else { return }
        let pageBounds = page.bounds(for: pv.displayBox)
        var pageWidth = pageBounds.width
        if page.rotation == 90 || page.rotation == 270 {
            pageWidth = pageBounds.height
        }
        if isTwoPageView {
            pageWidth = pageWidth * 2 + 16
        }
        let viewportWidth = contentContainer.bounds.width
        guard viewportWidth > 50 else {
            // The frame may simply not be laid out yet, so try once more after the
            // run loop has had a chance to size the pane. Retrying beyond that would
            // reschedule forever in a pane that stays collapsed or very narrow, so
            // give up instead and let contentContainerFrameDidChange apply the fit
            // once the pane has real geometry.
            guard !isRetry else { return }
            DispatchQueue.main.async { [weak self, weak pv] in
                guard let self, let pv, self.autoScaleMode == .width else { return }
                self.applyPDFZoomToFitWidth(pv, page: page, isRetry: true)
            }
            return
        }
        // Reserve space for margins and potential vertical scrollbar
        let availableWidth = max(viewportWidth - 32, 50)
        let scale = availableWidth / max(pageWidth, 1)
        pv.autoScales = false
        pv.scaleFactor = min(max(scale, 0.1), 8.0)
    }

    private func applyPDFZoomToFitHeight(_ pv: PDFView, page: PDFPage? = nil, reposition: Bool = true, isRetry: Bool = false) {
        guard let doc = pv.document, doc.pageCount > 0 else { return }
        guard let page = page ?? pv.currentPage ?? doc.page(at: 0) else { return }
        let pageBounds = page.bounds(for: pv.displayBox)
        var pageHeight = pageBounds.height
        if page.rotation == 90 || page.rotation == 270 {
            pageHeight = pageBounds.width
        }
        let viewportHeight = contentContainer.bounds.height
        guard viewportHeight > 50 else {
            // One deferred attempt only; see applyPDFZoomToFitWidth.
            guard !isRetry else { return }
            DispatchQueue.main.async { [weak self, weak pv] in
                guard let self, let pv, self.autoScaleMode == .height else { return }
                self.applyPDFZoomToFitHeight(pv, page: page, reposition: reposition, isRetry: true)
            }
            return
        }
        // Exactly fit the page height in the viewport and align to top so no stripe of adjacent pages is visible
        let scale = viewportHeight / max(pageHeight, 1)
        pv.autoScales = false
        pv.scaleFactor = min(max(scale, 0.1), 8.0)
        if reposition {
            positionPDFViewAtTop(pv, page: page)
        }
    }

    func pageDown(_ sender: Any?) {
        if let wv = webView {
            wv.pageDown()
            updateBadge()
            return
        }
        if autoScaleMode == .height || autoScaleMode == .width {
            if let pv = pdfView {
                if pv.canGoToNextPage {
                    pv.goToNextPage(sender)
                    if let cur = pv.currentPage {
                        positionPDFViewAtTop(pv, page: cur)
                    }
                }
            }
            if let dv = dviView {
                dv.scrollPageDown()
            }
            updateBadge()
            return
        }
        if let pv = pdfView {
            pv.scrollPageDown(sender)
        }
        if let dv = dviView {
            dv.scrollPageDown()
        }
        updateBadge()
    }

    func pageUp(_ sender: Any?) {
        if let wv = webView {
            wv.pageUp()
            updateBadge()
            return
        }
        if autoScaleMode == .height || autoScaleMode == .width {
            if let pv = pdfView {
                if pv.canGoToPreviousPage {
                    pv.goToPreviousPage(sender)
                    if let cur = pv.currentPage {
                        positionPDFViewAtTop(pv, page: cur)
                    }
                }
            }
            if let dv = dviView {
                dv.scrollPageUp()
            }
            updateBadge()
            return
        }
        if let pv = pdfView {
            pv.scrollPageUp(sender)
        }
        if let dv = dviView {
            dv.scrollPageUp()
        }
        updateBadge()
    }

    var canGoNextPage: Bool {
        navigationHistory.canGoForward
    }

    var canGoPreviousPage: Bool {
        let current = currentPageNumber
        if current > 0 && navigationHistory.currentPage != current && navigationHistory.currentPage != nil {
            return true
        }
        return navigationHistory.canGoBack
    }

    func nextPage(_ sender: Any? = nil) {
        guard navigationHistory.canGoForward, let targetPage = navigationHistory.goForward() else {
            return
        }
        pageSettleTimer?.invalidate()
        isNavigatingHistory = true
        jumpToPageInternal(targetPage)
        isNavigatingHistory = false
        updateBadge()
        onPageChange?(self)
    }

    func previousPage(_ sender: Any? = nil) {
        let current = currentPageNumber
        if current > 0 && navigationHistory.currentPage != current {
            navigationHistory.record(pageNumber: current)
        }

        guard navigationHistory.canGoBack, let targetPage = navigationHistory.goBack() else {
            return
        }
        pageSettleTimer?.invalidate()
        isNavigatingHistory = true
        jumpToPageInternal(targetPage)
        isNavigatingHistory = false
        updateBadge()
        onPageChange?(self)
    }

    func firstPage(_ sender: Any?) {
        if let pv = pdfView {
            pv.goToFirstPage(sender)
        }
        if let dv = dviView {
            dv.scrollToTop()
        }
        if let wv = webView {
            wv.scrollToTop()
        }
        updateBadge()
    }

    func lastPage(_ sender: Any?) {
        if let pv = pdfView {
            pv.goToLastPage(sender)
        }
        if let dv = dviView {
            dv.scrollToBottom()
        }
        if let wv = webView {
            wv.scrollToBottom()
        }
        updateBadge()
    }

    func jumpToPage(_ pageNumber: Int) {
        let count = totalPages
        guard count > 0 else { return }
        let clamped = max(min(pageNumber, count), 1)

        if !isNavigatingHistory {
            pageSettleTimer?.invalidate()
            let current = currentPageNumber
            if current > 0 && navigationHistory.currentPage != current {
                navigationHistory.record(pageNumber: current)
            }
            navigationHistory.record(pageNumber: clamped)
        }

        jumpToPageInternal(clamped)
    }

    private func jumpToPageInternal(_ pageNumber: Int) {
        let count = totalPages
        guard count > 0 else { return }
        let clamped = max(min(pageNumber, count), 1)
        let targetIndex = clamped - 1

        if let wv = webView {
            wv.scrollToContinuousPosition(Double(targetIndex))
            saveCurrentPage()
            updateBadge()
        } else if let dv = dviView {
            dv.scrollToPage(index: targetIndex)
            saveCurrentPage()
            updateBadge()
        } else if let pv = pdfView, let doc = pv.document, let targetPage = doc.page(at: targetIndex) {
            positionPDFViewAtTop(pv, page: targetPage)
            saveCurrentPage()
            updateBadge()
        }
    }

    private func schedulePageSettleRecording() {
        guard !isNavigatingHistory && !isRestoringPage else { return }
        pageSettleTimer?.invalidate()
        pageSettleTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            guard let self, !self.isNavigatingHistory && !self.isRestoringPage else { return }
            let current = self.currentPageNumber
            if current > 0 {
                self.navigationHistory.record(pageNumber: current)
            }
        }
    }

    var currentPageIndex: Int {
        if let webView {
            return webView.currentPageIndex
        }
        if let pv = pdfView, let doc = pv.document {
            if let dest = pv.currentDestination, let destPage = dest.page {
                let idx = doc.index(for: destPage)
                if idx >= 0 { return idx }
            }
            if let currentPage = pv.currentPage {
                let idx = doc.index(for: currentPage)
                return idx >= 0 ? idx : 0
            }
        } else if let dv = dviView {
            return dv.currentPageIndex
        }
        return 0
    }

    var currentPageNumber: Int {
        currentPageIndex + 1
    }

    var totalPages: Int {
        if let webView {
            return webView.totalPages
        }
        if let pv = pdfView, let doc = pv.document {
            return doc.pageCount
        } else if let dv = dviView, let doc = dv.document {
            return doc.pages.count
        }
        return 0
    }

    var zoomFactor: CGFloat {
        if let pv = pdfView {
            return pv.scaleFactor
        } else if let dv = dviView {
            return dv.zoom
        } else if let wv = webView {
            return wv.zoom
        }
        return 1.0
    }

    // MARK: - Synchronized Scrolling Helpers

    var continuousPosition: Double? {
        if let webView {
            return webView.continuousPosition
        }
        guard let pos = currentScrollPosition() else { return nil }
        return Double(pos.pageIndex) + Double(pos.progress)
    }

    func scrollToContinuousPosition(_ pos: Double) {
        if let webView {
            webView.scrollToContinuousPosition(pos)
            updateBadge()
            return
        }
        guard totalPages > 0 else { return }
        let maxPos = Double(max(totalPages - 1, 0))
        let clamped = max(0.0, min(pos, maxPos + 0.999))
        let pageIndex = Int(floor(clamped))
        let progress = CGFloat(clamped - Double(pageIndex))
        scrollToPosition(pageIndex: pageIndex, progress: progress)
    }

    func currentScrollPosition() -> (pageIndex: Int, progress: CGFloat)? {
        if let webView {
            let pages = webView.totalPages
            guard pages > 1 else { return (0, 0) }
            let position = webView.continuousPosition
            let pageIndex = Int(floor(position))
            return (pageIndex, CGFloat(position - Double(pageIndex)))
        }
        if let pv = pdfView, let doc = pv.document {
            if let dest = pv.currentDestination, let destPage = dest.page {
                let pageIndex = doc.index(for: destPage)
                guard pageIndex >= 0 else { return nil }
                let bounds = destPage.bounds(for: pv.displayBox)
                let pointY = dest.point.y
                let progress = max(min((bounds.maxY - pointY) / max(bounds.height, 1), 1.0), 0.0)
                return (pageIndex, progress)
            } else if let currentPage = pv.currentPage {
                let pageIndex = doc.index(for: currentPage)
                guard pageIndex >= 0 else { return nil }
                return (pageIndex, 0.0)
            }
        } else if let dv = dviView {
            return dv.currentScrollPosition()
        }
        return nil
    }

    func scrollToPosition(pageIndex: Int, progress: CGFloat) {
        if let webView {
            webView.scrollToContinuousPosition(Double(pageIndex) + Double(progress))
            updateBadge()
            return
        }
        if let pv = pdfView, let doc = pv.document {
            let clampedIndex = max(min(pageIndex, doc.pageCount - 1), 0)
            if let page = doc.page(at: clampedIndex) {
                let bounds = page.bounds(for: pv.displayBox)
                let targetPointY = bounds.maxY - progress * bounds.height
                let dest = PDFDestination(page: page, at: CGPoint(x: kPDFDestinationUnspecifiedValue, y: targetPointY))
                pv.go(to: dest)
                updateBadge()
            }
        } else if let dv = dviView {
            dv.scrollToPosition(pageIndex: pageIndex, progress: progress)
            updateBadge()
        }
    }

    // MARK: - Search

    func showFindBar() {
        findBar.isHidden = false
        findBarHeightConstraint?.constant = 38
        findBar.makeSearchFieldFirstResponder()
        if !searchQuery.isEmpty {
            performSearch(query: searchQuery, caseSensitive: isCaseSensitive)
        }
    }

    func hideFindBar() {
        findBar.isHidden = true
        findBarHeightConstraint?.constant = 0
        clearSearchHighlights()
        makeFirstResponder()
    }

    func toggleFindBar() {
        if isFindBarVisible {
            hideFindBar()
        } else {
            showFindBar()
        }
    }

    func useSelectionForFind() {
        if let wv = webView {
            wv.selectedText { [weak self] text in
                guard let self else { return }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.showFindBar()
                if !trimmed.isEmpty {
                    self.findBar.setQuery(trimmed)
                }
            }
            return
        }
        var queryToUse: String? = nil
        if let pv = pdfView, let sel = pv.currentSelection?.string, !sel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            queryToUse = sel.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let query = queryToUse {
            showFindBar()
            findBar.setQuery(query)
        } else if !isFindBarVisible {
            showFindBar()
        }
    }

    var totalMatches: Int {
        if let webView {
            return webView.matchCount
        }
        if pdfView != nil {
            return pdfMatches.count
        } else if dviView != nil {
            return dviMatches.count
        }
        return 0
    }

    func performSearch(query: String, caseSensitive: Bool) {
        searchQuery = query
        isCaseSensitive = caseSensitive

        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            clearSearchHighlights()
            currentMatchIndex = -1
            findBar.updateMatchStatus(currentIndex: -1, totalMatches: 0, hasQuery: false)
            return
        }

        if let pv = pdfView, let doc = pv.document {
            var options: NSString.CompareOptions = [.literal]
            if !caseSensitive {
                options.insert(.caseInsensitive)
            }
            let selections = doc.findString(trimmed, withOptions: options)
            pdfMatches = selections
            dviMatches = []
            // PDFKit only discards previously highlighted selections when the
            // property is set to nil; assigning a new array can leave highlights
            // from an earlier, shorter query on pages the new results don't cover.
            pv.highlightedSelections = nil
            pv.highlightedSelections = selections

            if selections.isEmpty {
                currentMatchIndex = -1
                pv.clearSelection()
            } else {
                currentMatchIndex = 0
                jumpToPDFMatch(at: 0)
            }
            findBar.updateMatchStatus(currentIndex: currentMatchIndex, totalMatches: selections.count, hasQuery: true)
        } else if let dv = dviView, let doc = dv.document {
            let matches = dviSearchEngine.search(document: doc, query: trimmed, caseSensitive: caseSensitive)
            dviMatches = matches
            pdfMatches = []
            dv.searchMatches = matches

            if matches.isEmpty {
                currentMatchIndex = -1
                dv.activeSearchMatchIndex = -1
            } else {
                currentMatchIndex = 0
                jumpToDVIMatch(at: 0)
            }
            findBar.updateMatchStatus(currentIndex: currentMatchIndex, totalMatches: matches.count, hasQuery: true)
        } else if let wv = webView {
            dviMatches = []
            pdfMatches = []
            wv.find(query: trimmed, caseSensitive: caseSensitive, mode: .set) { [weak self] index, total in
                guard let self else { return }
                self.currentMatchIndex = total > 0 ? index : -1
                self.findBar.updateMatchStatus(currentIndex: index, totalMatches: total, hasQuery: true)
                if total > 0 {
                    self.updateBadge()
                    self.onPageChange?(self)
                }
            }
        }
    }

    func findNext() {
        if let wv = webView, !searchQuery.isEmpty {
            wv.find(query: searchQuery, caseSensitive: isCaseSensitive, mode: .next) { [weak self] index, total in
                guard let self else { return }
                self.currentMatchIndex = index
                self.findBar.updateMatchStatus(currentIndex: index, totalMatches: total, hasQuery: true)
                self.updateBadge()
            }
            return
        }
        let total = totalMatches
        guard total > 0 else {
            if !isFindBarVisible {
                showFindBar()
            }
            return
        }
        let nextIndex = (currentMatchIndex + 1) % total
        currentMatchIndex = nextIndex
        jumpToMatch(at: nextIndex)
        findBar.updateMatchStatus(currentIndex: currentMatchIndex, totalMatches: total, hasQuery: true)
    }

    func findPrevious() {
        if let wv = webView, !searchQuery.isEmpty {
            wv.find(query: searchQuery, caseSensitive: isCaseSensitive, mode: .previous) { [weak self] index, total in
                guard let self else { return }
                self.currentMatchIndex = index
                self.findBar.updateMatchStatus(currentIndex: index, totalMatches: total, hasQuery: true)
                self.updateBadge()
            }
            return
        }
        let total = totalMatches
        guard total > 0 else {
            if !isFindBarVisible {
                showFindBar()
            }
            return
        }
        let prevIndex = (currentMatchIndex - 1 + total) % total
        currentMatchIndex = prevIndex
        jumpToMatch(at: prevIndex)
        findBar.updateMatchStatus(currentIndex: currentMatchIndex, totalMatches: total, hasQuery: true)
    }

    func jumpToMatch(at index: Int) {
        if let wv = webView {
            wv.find(query: searchQuery, caseSensitive: isCaseSensitive, mode: .focus, targetIndex: index) { [weak self] matchIndex, total in
                guard let self else { return }
                self.currentMatchIndex = matchIndex
                self.findBar.updateMatchStatus(currentIndex: matchIndex, totalMatches: total, hasQuery: true)
                self.updateBadge()
            }
            return
        }
        if pdfView != nil {
            jumpToPDFMatch(at: index)
        } else if dviView != nil {
            jumpToDVIMatch(at: index)
        }
    }

    private func jumpToPDFMatch(at index: Int) {
        guard let pv = pdfView, let doc = pv.document, index >= 0, index < pdfMatches.count else { return }
        let sel = pdfMatches[index]
        if let page = sel.pages.first {
            let pageNum = doc.index(for: page) + 1
            if pageNum > 0 {
                let current = currentPageNumber
                if current > 0 && navigationHistory.currentPage != current {
                    navigationHistory.record(pageNumber: current)
                }
                navigationHistory.record(pageNumber: pageNum)
            }
        }
        pv.setCurrentSelection(sel, animate: true)
        pv.go(to: sel)
        pv.scrollSelectionToVisible(nil)
        updateBadge()
        onPageChange?(self)
    }

    private func jumpToDVIMatch(at index: Int) {
        guard let dv = dviView, index >= 0, index < dviMatches.count else { return }
        dv.activeSearchMatchIndex = index
        let match = dviMatches[index]
        let pageNum = match.pageIndex + 1
        if pageNum > 0 {
            let current = currentPageNumber
            if current > 0 && navigationHistory.currentPage != current {
                navigationHistory.record(pageNumber: current)
            }
            navigationHistory.record(pageNumber: pageNum)
        }
        dv.scrollToSearchMatch(match)
        updateBadge()
        onPageChange?(self)
    }

    func clearSearchHighlights() {
        if let wv = webView {
            wv.clearFind()
        }
        if let pv = pdfView {
            pv.highlightedSelections = nil
            pv.clearSelection()
        }
        if let dv = dviView {
            dv.searchMatches = []
            dv.activeSearchMatchIndex = -1
        }
        pdfMatches = []
        dviMatches = []
    }

    // MARK: - SyncTeX Synchronization

    @discardableResult
    func forwardSync(sourceFile: String, line: Int, column: Int? = nil) -> Bool {
        guard let currentURL else { return false }
        guard let result = SyncTeXService.shared.forwardSync(
            documentURL: currentURL,
            sourceFile: sourceFile,
            line: line,
            column: column
        ) else {
            return false
        }

        let targetPageNum = result.page
        let current = currentPageNumber
        if current > 0 && navigationHistory.currentPage != current {
            navigationHistory.record(pageNumber: current)
        }
        navigationHistory.record(pageNumber: targetPageNum)

        let pageIndex = result.page - 1
        if let dv = dviView {
            dv.scrollToSyncTeX(pageIndex: pageIndex, rect: result.rect)
            updateBadge()
            onPageChange?(self)
            return true
        }

        if let pv = pdfView as? MacDVIPDFView,
           let page = pv.document?.page(at: pageIndex) {
            let bounds = page.bounds(for: .cropBox)
            let pdfY = bounds.height - result.rect.maxY
            let pdfRect = CGRect(x: result.rect.minX, y: pdfY, width: result.rect.width, height: result.rect.height)
            pv.showHighlight(rect: pdfRect, on: page)
            updateBadge()
            onPageChange?(self)
            return true
        }

        return false
    }

    @discardableResult
    func backwardSync(page: Int, point: CGPoint) -> SyncTeXResult? {
        guard let currentURL else { return nil }
        guard let result = SyncTeXService.shared.backwardSync(
            documentURL: currentURL,
            page: page,
            point: point
        ) else {
            return nil
        }

        SyncTeXEditorOpener.open(file: result.file, line: result.line, column: result.column)
        onSyncTeXBackward?(result)
        return result
    }
}

// MARK: - MacDVIPDFView

final class MacDVIPDFView: PDFView {
    var onCommandClick: ((CGPoint, PDFPage) -> Void)?
    var onScrollPageDown: (() -> Bool)?
    var onScrollPageUp: (() -> Bool)?
    private var highlightOverlayView: NSView?
    private var highlightTimer: Timer?

    override func scrollPageDown(_ sender: Any?) {
        if let onScrollPageDown, onScrollPageDown() {
            return
        }
        super.scrollPageDown(sender)
    }

    override func scrollPageUp(_ sender: Any?) {
        if let onScrollPageUp, onScrollPageUp() {
            return
        }
        super.scrollPageUp(sender)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            if event.charactersIgnoringModifiers == String(utf16CodeUnits: [unichar(NSDownArrowFunctionKey)], count: 1) {
                scrollPageDown(nil)
                return
            } else if event.charactersIgnoringModifiers == String(utf16CodeUnits: [unichar(NSUpArrowFunctionKey)], count: 1) {
                scrollPageUp(nil)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)

        if event.modifierFlags.contains(.command) {
            if let page = page(for: viewPoint, nearest: false) {
                let pagePoint = convert(viewPoint, to: page)
                onCommandClick?(pagePoint, page)
                return
            }
        }

        if canStartSelection(at: viewPoint) {
            super.mouseDown(with: event)
            return
        }

        window?.makeFirstResponder(self)
    }

    /// Whether a click at `viewPoint` can start a text selection or activate a link.
    ///
    /// PDFView.mouseDown runs a nested mouse-tracking loop that rebuilds the
    /// selection for every drag update, and falls back to -[PDFPage selectionForAll]
    /// whenever the drag does not start on a character (page margins, gaps between
    /// pages, image-only scans). On large or scanned documents that loop never
    /// returns: the main thread spins and memory grows until the app stops
    /// responding. Clicks that fail this check must never reach PDFKit.
    func canStartSelection(at viewPoint: NSPoint) -> Bool {
        guard let page = page(for: viewPoint, nearest: false) else { return false }
        let pagePoint = convert(viewPoint, to: page)
        return page.characterIndex(at: pagePoint) != NSNotFound
            || page.annotation(at: pagePoint) != nil
    }

    func showHighlight(rect: CGRect, on page: PDFPage) {
        highlightTimer?.invalidate()
        highlightOverlayView?.removeFromSuperview()

        go(to: rect, on: page)

        let targetParent = documentView ?? self
        let viewRect = convert(rect, from: page)
        let parentRect = (documentView != nil) ? convert(viewRect, to: targetParent) : viewRect

        let overlay = NSView(frame: parentRect)
        overlay.wantsLayer = true
        let color = AppSettings.shared.highlightColor.color
        overlay.layer?.backgroundColor = color.withAlphaComponent(0.35).cgColor
        overlay.layer?.borderColor = color.withAlphaComponent(0.85).cgColor
        overlay.layer?.borderWidth = 1.5
        overlay.layer?.cornerRadius = 3.0

        targetParent.addSubview(overlay)
        highlightOverlayView = overlay

        let duration = AppSettings.shared.highlightDuration
        highlightTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self, weak overlay] _ in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                overlay?.animator().alphaValue = 0.0
            } completionHandler: {
                overlay?.removeFromSuperview()
                if self?.highlightOverlayView === overlay {
                    self?.highlightOverlayView = nil
                }
            }
        }
    }
}
