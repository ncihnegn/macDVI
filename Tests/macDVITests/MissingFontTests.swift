import XCTest
import AppKit
@testable import macDVI

final class MissingFontTests: XCTestCase {

    /// Helper to create a valid minimal DVI file with a specified font name and character code
    private func createDVIWithFont(named fontName: String, characterCode: UInt8 = 65) -> Data {
        var data = Data()

        // 1. Preamble (opcode 247)
        data.append(247)
        data.append(2) // DVI ID
        // num = 25400000 (0x018392C0)
        data.append(contentsOf: [0x01, 0x83, 0x92, 0xC0])
        // den = 473628672 (0x1C3B0000)
        data.append(contentsOf: [0x1C, 0x3B, 0x00, 0x00])
        // mag = 1000 (0x000003E8)
        data.append(contentsOf: [0x00, 0x00, 0x03, 0xE8])
        // comment length = 4
        let comment = "test".utf8
        data.append(UInt8(comment.count))
        data.append(contentsOf: comment)

        // Record bop offset
        let bopOffset = data.count

        // 2. Beginning of page (opcode 139: bop)
        data.append(139)
        // c0 = 1, c1...c9 = 0 (10 × 4 bytes = 40 bytes)
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        data.append(contentsOf: [UInt8](repeating: 0, count: 36))
        // p = -1 (0xFF, 0xFF, 0xFF, 0xFF)
        data.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF])

        // 3. Define font 0 inline (opcode 243: fnt_def1)
        data.append(243)
        data.append(0) // fontNumber 0
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // checksum
        data.append(contentsOf: [0x00, 0x0A, 0x00, 0x00]) // scaledSize (10pt = 655360)
        data.append(contentsOf: [0x00, 0x0A, 0x00, 0x00]) // designSize
        data.append(0) // area length
        let fontNameBytes = Array(fontName.utf8)
        data.append(UInt8(fontNameBytes.count))
        data.append(contentsOf: fontNameBytes)

        // 4. Select font 0 (opcode 171: fnt_num_0)
        data.append(171)

        // 5. Output character (opcode 0...127: set_char)
        data.append(characterCode)

        // 6. End of page (opcode 140: eop)
        data.append(140)

        // Record post offset
        let postOffset = data.count

        // 7. Postamble (opcode 248: post)
        data.append(248)
        // last page offset (bopOffset)
        var bopOffsetBig = UInt32(bopOffset).bigEndian
        data.append(contentsOf: withUnsafeBytes(of: &bopOffsetBig) { Array($0) })
        // num, den, mag
        data.append(contentsOf: [0x01, 0x83, 0x92, 0xC0])
        data.append(contentsOf: [0x1C, 0x3B, 0x00, 0x00])
        data.append(contentsOf: [0x00, 0x00, 0x03, 0xE8])
        // max page height and width
        data.append(contentsOf: [0x00, 0x0A, 0x00, 0x00])
        data.append(contentsOf: [0x00, 0x0A, 0x00, 0x00])
        // max stack depth = 1, total pages = 1
        data.append(contentsOf: [0x00, 0x01])
        data.append(contentsOf: [0x00, 0x01])

        // Font def in postamble
        data.append(243)
        data.append(0) // fontNumber 0
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // checksum
        data.append(contentsOf: [0x00, 0x0A, 0x00, 0x00]) // scaledSize
        data.append(contentsOf: [0x00, 0x0A, 0x00, 0x00]) // designSize
        data.append(0) // area length
        data.append(UInt8(fontNameBytes.count))
        data.append(contentsOf: fontNameBytes)

        // 8. Post-postamble (opcode 249: post_post)
        data.append(249)
        var postOffsetBig = UInt32(postOffset).bigEndian
        data.append(contentsOf: withUnsafeBytes(of: &postOffsetBig) { Array($0) })
        data.append(2) // DVI ID
        // 223 padding (at least 4 bytes)
        data.append(contentsOf: [223, 223, 223, 223])

        return data
    }

    func testDVIParserDetectsMissingFont() throws {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dvi")
        let dviData = createDVIWithFont(named: "nonexistentfont123xyz")
        try dviData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let doc = try DVIParser(url: tempURL).parse()
        XCTAssertFalse(doc.warnings.isEmpty, "Document should produce warnings when font is missing")
        let hasMissingFontWarning = doc.warnings.contains { $0.contains("nonexistentfont123xyz") && $0.contains("not found") }
        XCTAssertTrue(hasMissingFontWarning, "Warnings should contain 'Font nonexistentfont123xyz was not found.' but got: \(doc.warnings)")
    }

    func testSampleDVIHasNoMissingFontWarnings() throws {
        let sampleURL = URL(fileURLWithPath: "Examples/sample.dvi")
        let doc = try DVIParser(url: sampleURL).parse()
        let missingFontWarnings = doc.warnings.filter { $0.contains("was not found") && $0.contains("Font '") }
        XCTAssertTrue(missingFontWarnings.isEmpty, "sample.dvi should not produce missing font warnings: \(missingFontWarnings)")
    }

    func testDVIDocumentViewRecordsMissingFontAndDrawsPlaceholder() {
        let preamble = DVIPreamble(id: 2, numerator: 25400000, denominator: 473628672, magnification: 1000, comment: "test")
        let missingDef = DVIFontDefinition(
            number: 1,
            checksum: 0,
            scaledSize: 655360,
            designSize: 655360,
            area: "",
            name: "missingtestfont"
        )
        // characterCode 32 (space in ascii) with advance > 0
        let glyph = DVIGlyph(
            fontNumber: 1,
            characterCode: 32,
            x: 50,
            baselineY: 100,
            advance: 10,
            height: 10,
            depth: 0,
            italicCorrection: 0,
            fontSize: 12,
            color: .black
        )
        let page = DVIPage(number: 1, counters: [1], items: [.glyph(glyph)], mediaBox: CGSize(width: 612, height: 792))
        let doc = DVIDocument(
            url: URL(fileURLWithPath: "/tmp/test.dvi"),
            preamble: preamble,
            fonts: [1: missingDef],
            pages: [page],
            warnings: ["Font 'missingtestfont' was not found."]
        )

        let dviView = DVIDocumentView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        var encounteredMissing: Set<String> = []
        dviView.onMissingFontsEncountered = { missing in
            encounteredMissing = missing
        }
        dviView.document = doc

        // Render view into a bitmap context
        let rep = dviView.bitmapImageRepForCachingDisplay(in: dviView.bounds)
        XCTAssertNotNil(rep)
        if let rep {
            dviView.cacheDisplay(in: dviView.bounds, to: rep)
        }

        XCTAssertTrue(dviView.missingFonts.contains("missingtestfont"), "dviView should track missing font")
        XCTAssertTrue(encounteredMissing.contains("missingtestfont"), "callback should have received missing font")
    }

    func testDVIDocumentViewNativeGlyphArrayMissingFont() {
        let preamble = DVIPreamble(id: 7, numerator: 25400000, denominator: 473628672, magnification: 1000, comment: "xdv test")
        let missingNativeDef = DVIFontDefinition(
            number: 2,
            checksum: 0,
            scaledSize: 655360,
            designSize: 655360,
            area: "",
            name: "NonExistentNativeFontFamily",
            isNative: true
        )
        let arrayItem = DVINativeGlyphArray(
            fontNumber: 2,
            width: 40,
            glyphs: [
                DVINativeGlyphPosition(x: 0, y: 0, glyphID: 10),
                DVINativeGlyphPosition(x: 10, y: 0, glyphID: 11),
                DVINativeGlyphPosition(x: 20, y: 0, glyphID: 12)
            ],
            x: 50,
            baselineY: 100,
            fontSize: 14,
            color: .black
        )
        let page = DVIPage(number: 1, counters: [1], items: [.nativeGlyphArray(arrayItem)], mediaBox: CGSize(width: 612, height: 792))
        let doc = DVIDocument(
            url: URL(fileURLWithPath: "/tmp/test.xdv"),
            preamble: preamble,
            fonts: [2: missingNativeDef],
            pages: [page],
            warnings: ["Font 'NonExistentNativeFontFamily' was not found."]
        )

        let dviView = DVIDocumentView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        dviView.document = doc

        let rep = dviView.bitmapImageRepForCachingDisplay(in: dviView.bounds)
        if let rep {
            dviView.cacheDisplay(in: dviView.bounds, to: rep)
        }

        XCTAssertTrue(dviView.missingFonts.contains("NonExistentNativeFontFamily"), "dviView should track missing native font")
    }

    func testDocumentPaneWarningBannerDisplayAndDismiss() {
        let pane = DocumentPane()
        let warnings = ["Font 'testfont10' was not found.", "TFM checksum for font testfont10 does not match."]
        pane.showWarnings(warnings)

        XCTAssertEqual(pane.warnings, warnings)

        // Dismiss warning banner
        pane.hideWarningBar()
        XCTAssertTrue(pane.warnings.isEmpty)
    }

    func testDocumentWindowControllerStatusShowsMissingFontWarning() {
        let controller = DocumentWindowController()
        let sampleURL = URL(fileURLWithPath: "Examples/sample.dvi")
        let window = controller.window!
        window.makeKeyAndOrderFront(nil)

        controller.openDocument(url: sampleURL)

        // Wait for document to load
        let exp = expectation(description: "load")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)

        // Trigger warning on pane
        controller.focusedPane.showWarnings(["Font 'nonexistentcmr' was not found."])

        XCTAssertFalse(controller.focusedPane.warnings.isEmpty)
        XCTAssertTrue(controller.focusedPane.warnings[0].contains("nonexistentcmr"))

        let statusField = window.contentView?.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("⚠️") }
        XCTAssertNotNil(statusField)
        XCTAssertTrue(statusField?.stringValue.contains("nonexistentcmr") == true)
        XCTAssertTrue(statusField?.toolTip?.contains("nonexistentcmr") == true)
    }

    func testSyncButtonHasNoOverlappingLockImage() {
        let pane = DocumentPane()
        pane.setSyncState(isLocked: true, offsetText: nil)
        XCTAssertNil(pane.syncButton.image, "syncButton.image must be nil to avoid overlapping lock icon")
        XCTAssertEqual(pane.syncButton.imagePosition, .noImage)
        XCTAssertTrue(pane.syncButton.title.contains("In Sync"))

        pane.setSyncState(isLocked: false, offsetText: nil)
        XCTAssertNil(pane.syncButton.image, "syncButton.image must be nil to avoid overlapping lock icon")
        XCTAssertEqual(pane.syncButton.imagePosition, .noImage)
        XCTAssertTrue(pane.syncButton.title.contains("Lock Sync"))
    }

    // MARK: - PDF non-embedded font warning tests

    private func createMinimalPDF(
        fontName: String,
        subtype: String = "Type1",
        includeFontDescriptor: Bool = true,
        flags: Int = 4
    ) -> Data {
        let stream = "BT /F1 36 Tf 20 30 Td (Hello) Tj ET\n"
        var objs: [String] = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
        ]
        if includeFontDescriptor {
            objs.append("<< /Type /Font /Subtype /\(subtype) /BaseFont /\(fontName) /FirstChar 32 /LastChar 122 /FontDescriptor 6 0 R >>")
        } else {
            objs.append("<< /Type /Font /Subtype /\(subtype) /BaseFont /\(fontName) >>")
        }
        objs.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream")
        if includeFontDescriptor {
            objs.append("<< /Type /FontDescriptor /FontName /\(fontName) /Flags \(flags) /FontBBox [-251 -250 1009 969] /ItalicAngle 0 /Ascent 694 /Descent -194 /CapHeight 683 /StemV 69 >>")
        }

        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (idx, body) in objs.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(idx + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n"
        for off in offsets {
            pdf += String(format: "%010d 00000 n \n", off)
        }
        pdf += "trailer\n<< /Size \(objs.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }

    func testPDFBase14AndSystemFontsDoNotProduceFalsePositiveWarnings() throws {
        for (fontName, subtype) in [("Times-Roman", "Type1"), ("Helvetica", "Type1"), ("Menlo-Regular", "TrueType")] {
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            try createMinimalPDF(fontName: fontName, subtype: subtype, includeFontDescriptor: false).write(to: tempURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }

            XCTAssertEqual(PDFFontInspector.nonEmbeddedFontNames(in: tempURL), [fontName])
            XCTAssertTrue(
                PDFFontInspector.nonEmbeddedFontWarnings(in: tempURL).isEmpty,
                "Expected no false-positive warning for \(fontName)"
            )
        }
    }

    func testPDFMissingNonSystemFontProducesWarning() throws {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try createMinimalPDF(fontName: "NonExistentFontXYZ987", subtype: "Type1").write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let warnings = PDFFontInspector.nonEmbeddedFontWarnings(in: tempURL)
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings[0].contains("NonExistentFontXYZ987"))
    }

    // MARK: - PDF font resolver tests

    private func countDarkPixels(inPDFAt url: URL) -> Int {
        guard let doc = CGPDFDocument(url as CFURL),
              let page = doc.page(at: 1) else {
            return -1
        }
        let w = 200, h = 100
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return -2
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.drawPDFPage(page)
        var dark = 0
        for i in stride(from: 0, to: buf.count, by: 4) {
            if buf[i] < 200 || buf[i + 1] < 200 || buf[i + 2] < 200 {
                dark += 1
            }
        }
        return dark
    }

    func testPDFBase14FontResolvesWithoutWarning() throws {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try createMinimalPDF(fontName: "Helvetica", subtype: "Type1", includeFontDescriptor: false).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let result = PDFFontResolver.resolveAndPrepare(pdfURL: tempURL)
        XCTAssertEqual(result.pdfURL, tempURL)
        XCTAssertTrue(result.resolvedSystemFonts.contains("Helvetica"))
        XCTAssertTrue(result.unresolvedFonts.isEmpty)
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertGreaterThan(countDarkPixels(inPDFAt: result.pdfURL), 100)
    }

    func testPDFSystemTrueTypeFontResolvesWithoutWarning() throws {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try createMinimalPDF(fontName: "Menlo-Regular", subtype: "TrueType", includeFontDescriptor: false).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let result = PDFFontResolver.resolveAndPrepare(pdfURL: tempURL)
        XCTAssertEqual(result.pdfURL, tempURL)
        XCTAssertTrue(result.resolvedSystemFonts.contains("Menlo-Regular"))
        XCTAssertTrue(result.unresolvedFonts.isEmpty)
        XCTAssertGreaterThan(countDarkPixels(inPDFAt: result.pdfURL), 100)
    }

    func testPDFUnresolvableFontProducesWarning() throws {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try createMinimalPDF(fontName: "NonExistentFontXYZ987", subtype: "Type1").write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let result = PDFFontResolver.resolveAndPrepare(pdfURL: tempURL)
        XCTAssertEqual(result.pdfURL, tempURL)
        XCTAssertEqual(result.unresolvedFonts, ["NonExistentFontXYZ987"])
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings[0].contains("NonExistentFontXYZ987"))

        let loadResult = try DVIDocumentLoader.load(url: tempURL)
        if case .pdf(let conversion) = loadResult {
            XCTAssertEqual(conversion.warnings, result.warnings)
        } else {
            XCTFail("Expected PDF load result")
        }
    }

    func testPDFTeXLiveOpenTypeFontRegistersAndRenders() throws {
        guard PDFFontResolver.resolveTeXLiveFontURL(named: "LMRoman10-Regular") != nil else {
            throw XCTSkip("TeX Live LMRoman10-Regular.otf not installed on this machine")
        }

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try createMinimalPDF(fontName: "LMRoman10-Regular", subtype: "TrueType", includeFontDescriptor: false).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let result = PDFFontResolver.resolveAndPrepare(pdfURL: tempURL)
        XCTAssertEqual(result.pdfURL, tempURL)
        XCTAssertTrue(result.resolvedTeXLiveFonts.contains("LMRoman10-Regular"))
        XCTAssertTrue(result.unresolvedFonts.isEmpty)
        XCTAssertGreaterThan(countDarkPixels(inPDFAt: result.pdfURL), 100)
    }

    func testPDFTeXLiveType1FontEmbedsAndRenders() throws {
        guard PDFFontResolver.resolveTeXLiveFontURL(named: "CMR10") != nil,
              PostScriptToPDFConverter.findGhostscript() != nil else {
            throw XCTSkip("TeX Live cmr10.pfb or Ghostscript not installed on this machine")
        }

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try createMinimalPDF(fontName: "CMR10", subtype: "Type1", includeFontDescriptor: true, flags: 4).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        // Before resolution, CMR10 is reported as non-embedded.
        XCTAssertEqual(PDFFontInspector.nonEmbeddedFontNames(in: tempURL), ["CMR10"])

        let result = PDFFontResolver.resolveAndPrepare(pdfURL: tempURL)
        defer {
            if result.pdfURL != tempURL {
                try? FileManager.default.removeItem(at: result.pdfURL.deletingLastPathComponent())
            }
        }
        XCTAssertNotEqual(result.pdfURL, tempURL)
        XCTAssertTrue(result.resolvedTeXLiveFonts.contains("CMR10"))
        XCTAssertTrue(result.unresolvedFonts.isEmpty)
        XCTAssertTrue(result.warnings.isEmpty)
        // After Ghostscript embedding, the output PDF has no non-embedded fonts left and renders full glyphs.
        XCTAssertTrue(PDFFontInspector.nonEmbeddedFontNames(in: result.pdfURL).isEmpty)
        XCTAssertGreaterThan(countDarkPixels(inPDFAt: result.pdfURL), 500)
    }
}
