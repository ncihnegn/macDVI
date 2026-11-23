# Plan: SVG and Markdown Support

## Settled Decisions

- **Rendering engine**: Unified Apple `WebKit` (`WKWebView`) pane backend shared by both SVG and Markdown (zero external CLI dependencies).
- **Markdown parser**: Apple's `swift-markdown` (`https://github.com/swiftlang/swift-markdown`, backed by `cmark-gfm`) added via SwiftPM in `Package.swift`.
- **LaTeX math in Markdown**: Included via bundled offline KaTeX assets (`$...$`, `$$...$$`, `\(...\)`, `\[...\]`, and fenced ```` ```math ```` blocks), rendered inside the host's isolated `WKContentWorld.defaultClient` while content JavaScript stays disabled.
- **SVG canvas background**: Defaults to a **white** paper sheet (matching PDF/DVI/PS), with an optional View menu toggle (`White` / `Checkerboard` / `Dark`) persisted in `AppSettings`.
- **Quick Look extensions**: Out of scope for this pass (`macDVIThumbnail.appex` and `macDVIPreview.appex` stay focused on DVI/XDV/PS/EPS, so `Scripts/build_app.sh` `SHARED_RENDER_SOURCES` does not need to link `swift-markdown`).

---

## Architecture & Security Design

### Unified `WKWebView` Backend + Custom `WKURLSchemeHandler`

- Register a custom `WKURLSchemeHandler` (`macdvi-doc://`) scoped per active pane/load UUID token (`LocalDocumentSchemeHandler.swift`).
  - Serves the generated HTML document at `macdvi-doc://doc/<token>/__index__.html` with strict HTTP headers (`Content-Type: text/html; charset=utf-8`, `Cache-Control: no-store`, and `Content-Security-Policy`).
  - Serves bundled offline KaTeX assets (`katex.min.css`, `katex.min.js`, `.woff2` fonts) at `macdvi-doc://doc/<token>/__katex__/...`.
  - Resolves relative local assets (images in Markdown including `.svg`, `<image href="...">` in SVG) strictly beneath the document's parent directory (canonicalizing symlinks and rejecting path traversal). Avoids the macOS WebKit bug where `loadHTMLString(_:baseURL:)` fails to grant sandboxed read access to sibling `file://` assets.
- Lock down untrusted content:
  - Set `configuration.defaultWebpagePreferences.allowsContentJavaScript = false`.
  - Apply strict CSP: `default-src 'none'; img-src data: macdvi-doc:; style-src 'unsafe-inline' macdvi-doc:; font-src data: macdvi-doc:;`.
  - Strip `<script>`, inline `on*` event attributes, and `javascript:` URLs in Swift as defense-in-depth.
  - Execute all host-owned scripts (scroll reporting, layout metrics, find-in-page overlay, and KaTeX math rendering) exclusively in `WKContentWorld.defaultClient`, which runs safely even when page content JavaScript is disabled.
- Use a weak proxy wrapper around `WKScriptMessageHandler` so `WKUserContentController` cannot retain `WebDocumentView`.

---

## Implementation Checklist

### Phase 1: Dependencies, Assets, Models, and Loaders

- [ ] **Update `Package.swift`**:
  - Add `.package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.5.0")` (or latest Swift 5.9+ compatible release).
  - Add `.product(name: "Markdown", package: "swift-markdown")` to `macDVI` target dependencies.
  - Bundle offline KaTeX assets (`Resources/KaTeX/katex.min.js`, `katex.min.css`, `fonts/*.woff2`, plus license) via a SwiftPM target resource or resource lookup helper that checks `Bundle.main.resourceURL` first (for `build/macDVI.app`) and falls back cleanly to `Bundle.module` / repository `Resources/KaTeX` (for `swift run` and `swift test`) without crashing if `macDVI_macDVI.bundle` is absent in the `.app`.
- [ ] **Create `Sources/macDVI/SupportedDocumentTypes.swift`**:
  - Centralize supported extensions (`dvi`, `xdv`, `ps`, `eps`, `pdf`, `svg`, `svgz`, `md`, `markdown`, `mdown`, `mkd`, `mkdn`) and `allowedContentTypes` (`UTType.svg`, plus `UTType(filenameExtension:)`).
- [ ] **Create `Sources/macDVI/SVGDocument.swift`**:
  - Model `SVGDocument` (`url`, `sanitizedSVG`, `intrinsicSize`, `viewBox`, `extractedText`, `warnings`).
  - `SVGDocumentLoader.load(url:)` (thread-safe, background-queue safe):
    - Support `.svg` and gzip-compressed `.svgz`.
    - Parse and validate XML with `<svg>` root via `Foundation.XMLParser`.
    - Resolve `intrinsicSize` from `width`/`height` (supporting CSS units `px`, `pt`, `in`, `cm`, `mm`, `pc`) and `viewBox` fallback/aspect ratio.
    - Extract `<text>` / `<tspan>` text for CLI `--inspect` and `--test-search`.
    - Sanitize `<script>`, `on*` attributes, and `javascript:` links; emit warnings if stripped.
    - Generate HTML5 wrapper rendering the SVG on a centered white paper sheet by default (with CSS classes for `white`, `checkerboard`, and `dark` backgrounds).
- [ ] **Create `Sources/macDVI/MarkdownMathPreprocessor.swift`**:
  - Protect LaTeX math spans before `swift-markdown` parses Markdown so underscores (`_`), asterisks (`*`), backslashes (`\\`), and `<`/`>` inside math are not corrupted by CommonMark emphasis/HTML parsing:
    - Skip fenced code blocks and inline code spans.
    - Extract display math (`$$...$$`, `\[...\]`, fenced ```` ```math ```` blocks) and inline math (`$...$` with Pandoc/KaTeX whitespace/escaped-`\$` heuristics so currency like `$5 and $10` is not misparsed, plus `\(...\)`).
    - Replace with deterministic placeholders prior to `Document(parsing:)`, then restore into `<span class="math-inline" data-math="...">` / `<div class="math-display" data-math="...">` elements (with raw LaTeX text fallback visible if KaTeX fails or in `--test-search`).
- [ ] **Create `Sources/macDVI/MarkdownDocument.swift`**:
  - Models `MarkdownHeading` (`level`, `text`, `slug`) and `MarkdownDocument` (`url`, `source`, `html`, `title`, `headings`, `frontmatter`, `plainText`, `warnings`).
  - `MarkdownDocumentLoader.load(url:)` (thread-safe, background-queue safe):
    - Decode UTF-8 (with fallback encoding + warning).
    - Strip and parse optional leading YAML frontmatter (`--- ... ---`) into a clean metadata header table.
    - Run `MarkdownMathPreprocessor`, parse AST with `swift-markdown` (`Document(parsing:)`), and walk via a custom `MarkupVisitor` HTML emitter:
      - Headings with deduplicated GitHub-style anchor `id` slugs.
      - Paragraphs, emphasis, strong, strikethrough, inline code, blockquotes, ordered/unordered/GFM task lists, fenced/indented code blocks with language labels, GFM tables with column alignment, links, autolinks, images, thematic breaks.
      - Sanitized raw HTML passthrough (strip `<script>`, `<iframe>`, `on*`, `javascript:`).
      - Relative image URL resolution through `macdvi-doc://` + warnings for missing local image files.
    - Wrap in clean macOS-native HTML/CSS supporting Light/Dark mode (`@media (prefers-color-scheme: dark)`), system sans/mono fonts, KaTeX CSS link, and toggleable `body.fit-width` (`max-width: 820px` centered vs fluid `100%` width).
- [ ] **Update `Sources/macDVI/DVIDocumentLoader.swift`**:
  - Add `.svg(SVGDocument)` and `.markdown(MarkdownDocument)` cases to `DVIDocumentLoadResult`.
  - Add `isSVG(url:)` (extension + XML/`<svg` content sniff) and `isMarkdown(url:)` (extension check).
  - Dispatch order in `load(url:)`: PDF → SVG → Markdown → PS/EPS → DVI/XDV.

### Phase 2: `LocalDocumentSchemeHandler` and `WebDocumentView`

- [ ] **Create `Sources/macDVI/LocalDocumentSchemeHandler.swift`**:
  - Implement `WKURLSchemeHandler` for `macdvi-doc://doc/<token>/...`.
  - Thread-safe token registration/unregistration, strict base-directory containment check for relative assets, KaTeX asset serving, MIME-type resolution, and strict CSP headers.
- [ ] **Create `Sources/macDVI/WebDocumentView.swift`**:
  - Subclass `MacDVIWebView: WKWebView`:
    - Keyboard handling matching `DVIDocumentView`/`MacDVIPDFView`: `⌥↓` (`pageDown`), `⌥↑` (`pageUp`), `⌘↑` (`firstPage`), `⌘↓` (`lastPage`), Space/Shift+Space, PgUp/PgDn, Home/End, `Esc` (`cancelOperation`).
    - Mouse click focus callback (`onMouseDown`) for side-by-side pane activation.
    - Pruned context menu (keep Copy, Copy Link, Look Up; hide WebKit Reload / Open Frame).
  - `WebDocumentView: NSView`:
    - Hosts `MacDVIWebView` for `.svg(SVGDocument)` and `.markdown(MarkdownDocument)`.
    - Weak `WKScriptMessageHandler` proxy for scroll/metrics updates (with programmatic-scroll suppression to avoid side-by-side sync loops).
    - `WKNavigationDelegate`:
      - On `didFinish`: run bundled KaTeX rendering in `WKContentWorld.defaultClient` for Markdown math elements; measure SVG `getBBox()` fallback if dimensions were unspecified; measure `scrollHeight`/`viewportHeight`; apply initial zoom/autoScaleMode and restore scroll position; invoke `onReady`.
      - On `decidePolicyFor`: allow initial `macdvi-doc://` load and same-document `#anchor` links; intercept relative links to supported document formats (`.md`, `.svg`, `.pdf`, `.dvi`, `.xdv`, `.ps`, `.eps`) and invoke `onOpenLinkedDocument?(url)`; open `http://`/`https://`/`mailto:` via `NSWorkspace.shared.open(_:)`; cancel all other navigations.
    - Zoom & auto-scale:
      - SVG: CSS canvas scaling (`intrinsicSize * zoom`, clamped `[0.1, 8.0]`, `pageZoom = 1.0`), idempotent `fitWidth`/`fitHeight` updated on resize, plus live background mode switching (`white` / `checkerboard` / `dark`).
      - Markdown: `pageZoom` scaling (`[0.25, 4.0]`), `actualSize` (`pageZoom = 1.0`, centered `820px` column), `fitWidth` (`pageZoom = 1.0`, fluid `body.fit-width`).
    - Navigation & side-by-side sync:
      - SVG: `totalPages = 1`.
      - Markdown: virtual viewport pages (`totalPages = max(ceil(scrollHeight / viewportHeight), 1)`), `continuousPosition` / `scrollToContinuousPosition(_:)`, `pageDown()`, `pageUp()`, `scrollToTop()`, `scrollToBottom()`.
    - Find-in-page (`WKContentWorld.defaultClient`):
      - DOM `TreeWalker` text search + `Range.getClientRects()` overlay highlight layer (works uniformly across Markdown HTML, rendered KaTeX output, and SVG `<text>`/`<tspan>` without mutating SVG layout).
      - Returns `(currentIndex, totalMatches)` for `FindBarView`, supports `caseSensitive`, wrap-around Next/Previous, active orange / inactive yellow highlights, `clearSearchHighlights()`, and `selectedText(completion:)` for `⌘E`.

### Phase 3: `DocumentPane`, Window Controller, Settings, and Persistence

- [ ] **Update `Sources/macDVI/AppSettings.swift`**:
  - Add `SVGBackgroundStyle: String, CaseIterable` (`white` default, `checkerboard`, `dark`) persisted in `UserDefaults`.
- [ ] **Update `Sources/macDVI/DocumentHistoryStore.swift`**:
  - Add fractional scroll position persistence (`lastViewedScrollFraction(for:)` / `setLastViewedScrollFraction(_:for:)`) cleared by `clearHistory()` for restoring Markdown reading positions.
- [ ] **Update `Sources/macDVI/DocumentPane.swift`**:
  - Add `private(set) var webView: WebDocumentView?` and `showWeb(content:originalURL:initialPosition:initialZoom:initialMode:onReady:)`.
  - Wire `.svg` and `.markdown` in `load(url:)` and `reload(isAutomatic:)`, holding `isRestoringPage = true` until `didFinish` restores zoom/scroll before firing completion/`onDocumentReloaded`.
  - Wire `contentContainerFrameDidChange()`, zoom controls, navigation, continuous scroll sync, `FindBarView` search/selection, warning banner, `makeFirstResponder()`, `cleanUpObservers()`, and `onOpenLinkedDocument`.
  - Update `updateBadge()`: show SVG dimensions (e.g. `1024 × 1024`) and Markdown scroll progress (e.g. `42%` / `Top` / `End`).
- [ ] **Update `Sources/macDVI/DocumentWindowController.swift` and `Sources/macDVI/AppDelegate.swift`**:
  - Use `SupportedDocumentTypes.allowedContentTypes` in `openDocument(_:)` and `openSideBySide(_:)`.
  - Update placeholder label and Open toolbar tooltip to include SVG and Markdown.
  - Wire `onOpenLinkedDocument` to `AppDelegate.openDocument(at:)`.
  - Update `updateStatusForCurrentDocument()` for SVG dimensions and Markdown scroll percentage (single pane and side-by-side).
  - Update `validateMenuItem(_:)` in both `DocumentWindowController` and `AppDelegate`:
    - Disable `Two Pages` (`⌥⌘2`) for SVG and Markdown.
    - Disable `Fit Height` (`⌥⌘9`) for Markdown (keep enabled for SVG).
    - Disable `Go to Page…` (`⌥⌘G` / `⌘J`) for single-page SVG and reflowable Markdown.
    - Disable `Jump to TeX Source` (`⇧⌘J`) for SVG and Markdown.
  - Add `SVG Background` submenu (`White`, `Checkerboard`, `Dark`) in the View menu (enabled when viewing an SVG).

### Phase 4: CLI Support, App Bundle, and Docs

- [ ] **Update `Sources/macDVI/main.swift`**:
  - `--load-test <file>`: report SVG dimensions or Markdown title/heading count.
  - `--inspect <file>`: print SVG dimensions/`viewBox`/text summary/warnings, or Markdown title/frontmatter/heading outline/word & math counts/warnings.
  - `--test-search <file> <query> [--case-sensitive]`: search `SVGDocument.extractedText` or `MarkdownDocument.plainText`.
  - `--render-page <file> <pageNumber> <out.png>`: render SVG or Markdown via offscreen `WKWebView` (`takeSnapshot(with:)`) pumped on `RunLoop.main`.
- [ ] **Update `Scripts/build_app.sh`**:
  - Copy `Resources/KaTeX` into `$RESOURCES/KaTeX` inside `build/macDVI.app`.
  - Add `CFBundleDocumentTypes` entries in `Info.plist` for SVG (`svg`, `svgz`, `public.svg-image`, `LSHandlerRank = Alternate`) and Markdown (`md`, `markdown`, `mdown`, `mkd`, `mkdn`, `net.daringfireball.markdown`, `LSHandlerRank = Alternate`).
  - Add `UTImportedTypeDeclarations` for `net.daringfireball.markdown` (conforming to `public.plain-text`, `public.text`; MIME `text/markdown`).
- [ ] **Update `README.md`**: Document SVG and Markdown (with LaTeX math) support.

### Phase 5: Fixtures, Tests, and Verification

- [ ] **Add example fixtures**:
  - `Examples/sample.svg` (vector shapes, gradient, `<text>`).
  - `Examples/sample.md` (YAML frontmatter, headings, GFM table, task list, fenced code block, inline `$...$` and display `$$...$$` LaTeX math, relative link to `sample.svg`).
- [ ] **Add `Tests/macDVITests/SVGDocumentTests.swift`**:
  - `isSVG` detection, `.svgz` decompression, malformed XML error handling.
  - CSS unit conversions (`px`, `pt`, `in`, `cm`, `mm`) and `viewBox`-only sizing.
  - `<script>` / `on*` / `javascript:` sanitization + warning reporting.
  - `DocumentPane` loading `Resources/macDVI-icon.svg` and `Examples/sample.svg`: default white background, background toggle, `fitWidth`/`fitHeight` idempotence, `actualSize`, `zoomIn`/`zoomOut`, `<text>` search (count, wrap-around, case sensitivity, clear), and auto-reload preserving zoom.
- [ ] **Add `Tests/macDVITests/MarkdownDocumentTests.swift`**:
  - `swift-markdown` GFM HTML output (headings + unique slugs, tables + alignment, task lists, code blocks, nested lists/blockquotes, YAML frontmatter, `<script>` stripping, relative image URL rewriting).
  - LaTeX math preprocessing and KaTeX rendering: inline `$E=mc^2$`, display `$$...$$`, `\(...\)`, `\[...\]`, fenced ```` ```math ```` blocks, currency `$5 and $10` untouched, underscores/backslashes inside math preserved, KaTeX DOM output verified in `WebDocumentView`.
  - `DocumentPane` loading Markdown: `fitWidth`, zoom, `pageDown`/`pageUp`/`firstPage`/`lastPage`, `FindBarView` search (including matches across inline tags), auto-reload preserving scroll position & zoom, locked side-by-side sync (`.md` ↔ `.pdf` and `.md` ↔ `.md`), window deduplication, and relative link interception.
- [ ] **Verification commands**:
  ```sh
  swift test
  ./Scripts/build_app.sh
  swift run macDVI --load-test Resources/macDVI-icon.svg
  swift run macDVI --load-test README.md
  swift run macDVI --inspect Resources/macDVI-icon.svg
  swift run macDVI --inspect Examples/sample.md
  swift run macDVI --test-search README.md "PostScript"
  swift run macDVI --render-page Resources/macDVI-icon.svg 1 /tmp/macdvi-svg-check.png
  ```
