# macDVI

An AppKit DVI viewer for macOS.

The viewer opens `.dvi`, `.xdv`, `.ps`, `.eps`, `.pdf`, `.svg`/`.svgz`, and Markdown (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mkdn`) files in a native macOS window. It renders DVI and PostScript files directly with built-in native parsers and AppKit renderers, and renders PDF files natively via Apple PDFKit:
- **DVI/XDV Engine**: Handles pages, positioning, text, rules, zooming, single and two-page view modes, TeX font metrics, Type 1 outline fonts, PK and GF bitmap fonts, virtual fonts (`.vf`), full Computer Modern glyph mapping (OT1, OT1tt, OML, OMS, OMX, MSAM, MSBM, and T1 / Cork encodings), page-size specials, and common color specials.
- **Native PostScript Engine**: Integrates the native Rust `postscript` virtual machine and vector engine via C-FFI to parse DSC conventions, decode embedded Type 1 fonts (`eexec` and CharStrings), evaluate PostScript drawing routines, and render pages natively in AppKit with interactive zooming and single/two-page view modes. If a PostScript file cannot be parsed natively, the app falls back to Ghostscript (`gs`) and PDFKit.
- **PDF Engine**: Native PDF rendering via Apple PDFKit with interactive zooming, single and two-page view modes, continuous page scrolling, page jumping, text selection and copying, and viewing history persistence.
- **SVG Engine**: Native XML parsing of `.svg` and gzip-compressed `.svgz`, with dimension resolution from `width`/`height` (CSS `px`, `pt`, `pc`, `in`, `cm`, `mm`) or `viewBox`, `<text>`/`<tspan>` extraction for find and search, script/event-handler/`javascript:` sanitizing, and a white, checkerboard, or dark canvas (View ▸ SVG Background). Documents render through WebKit with content JavaScript disabled and a strict Content-Security-Policy.
- **Markdown Engine**: Apple's `swift-markdown` (cmark-gfm) renders headings with GitHub-style anchors, GFM tables, task lists, strikethrough, blockquotes, nested lists, fenced code, and sanitized raw HTML. Offline LaTeX math (`$…$`, `$$…$$`, `\(…\)`, `\[…\]`, and fenced ```` ```math ```` blocks) is rendered with bundled KaTeX assets, so no network access is required. Fit Width reflows to the pane, find-in-page works across inline formatting, and images/links resolve relative to the Markdown file, including opening linked `.md`/`.svg`/`.pdf`/`.dvi` documents in the app.
- **Printing**: Print the focused document (`⌘P`) with one document page per sheet. PDF and native DVI/XDV/PostScript pages are printed at their document page size; SVG and Markdown are paginated by WebKit.
- **Synchronized Side-by-Side Viewing with Manual Alignment**: Open two documents side by side in split view (`⌥⌘O` or toolbar icon, e.g. comparing `.dvi` against `.pdf` or comparing draft vs. final revisions). Allows independently scrolling, paging, and zooming each document to align pages before locking them in sync. Clicking **Lock Sync** (`⌥⌘S`, header button, or toolbar icon) locks continuous scrolling, page up/down, page jumping, and zooming in lockstep while preserving the relative alignment offset. Sync can be unlocked at any time to readjust alignment, or reset via **Reset Alignment**.

## Build and Run

Run directly from SwiftPM:

```sh
swift run macDVI
swift run macDVI path/to/file.dvi
```

Build a `.app` bundle:

```sh
./Scripts/build_app.sh
open build/macDVI.app
```

## Deploy

The build script produces a self-contained `build/macDVI.app` bundle. Deployment is a matter of getting that bundle onto a target Mac.

### Local install

Copy the app into `/Applications` (system-wide) or `~/Applications` (current user):

```sh
./Scripts/build_app.sh
cp -R build/macDVI.app /Applications/
```

### Code signing and notarization

For distribution outside your own machine, sign and notarize the bundle so Gatekeeper accepts it:

```sh
codesign --force --deep --options runtime \
    --sign "Developer ID Application: YOUR NAME (TEAMID)" \
    build/macDVI.app

ditto -c -k --keepParent build/macDVI.app build/macDVI.zip

xcrun notarytool submit build/macDVI.zip \
    --keychain-profile "AC_PASSWORD" --wait

xcrun stapler staple build/macDVI.app
```

`AC_PASSWORD` is a `notarytool` keychain profile created once with `xcrun notarytool store-credentials`. Replace the signing identity with one from your Apple Developer account.

### Distribute as a DMG

Package the signed app for download:

```sh
hdiutil create -volname macDVI -srcfolder build/macDVI.app \
    -ov -format UDZO build/macDVI.dmg
codesign --sign "Developer ID Application: YOUR NAME (TEAMID)" build/macDVI.dmg
xcrun notarytool submit build/macDVI.dmg \
    --keychain-profile "AC_PASSWORD" --wait
xcrun stapler staple build/macDVI.dmg
```

Upload `build/macDVI.dmg` to your release host (GitHub Releases, S3, a static site, etc.). For ad-hoc sharing, the ad-hoc signed `build/macDVI.app` also runs locally if the user clears the quarantine attribute with `xattr -dr com.apple.quarantine /Applications/macDVI.app`.

## Notes

- The native renderer reads `.tfm` files next to the document and through `kpsewhich` when available, using real TFM width, height, depth, and italic-correction metrics.
- Virtual fonts (`.vf`) are resolved next to the document and through `kpsewhich`; character packets are expanded inline against the VF's local fonts, with sizes scaled from the outer font's at-size.
- Type 1 `.pfb` and `.pfa` fonts are resolved next to the document, through TeX map files, and through `kpsewhich`; unsupported or missing outlines fall back to PK bitmaps, then GF bitmaps, then AppKit fonts.
- PK bitmap fonts (`.pk`, `.600pk`, `.300pk`, `.1200pk`) are resolved next to the document and through `kpsewhich --format=pk`; glyph rasters are decoded from PK packed-nybble or raw bitmaps and drawn as masked fills.
- GF bitmap fonts (`.gf`, `.600gf`, `.300gf`, `.1200gf`) are resolved next to the document and through `kpsewhich --format=gf`; glyphs are decoded from paint/skip/new-row opcodes and drawn as masked fills using the same pipeline as PK.
- Computer Modern character codes are mapped to Unicode and PostScript glyph names per font encoding (OT1, OT1tt, OML, OMS, OMX, MSAM, MSBM, T1) so outline glyphs resolve correctly across text, math, and AMS fonts.
- SVG and Markdown documents need no external tools; KaTeX is vendored under `Resources/KaTeX` and copied into the app bundle by `Scripts/build_app.sh`.
- The optional converter fallback requires `dvipdfmx` on the path or in `/Library/TeX/texbin`.
- PostScript and EPS viewing requires Ghostscript (`gs`) on the path or in a standard installation directory such as `/usr/local/bin`.
- Ghostscript is an external dependency and has separate AGPL and commercial licensing options; review its license before distributing it with the application.
- The native renderer is intended for inspection and simple DVI documents.
