import Foundation

/// One LaTeX span lifted out of the Markdown source before CommonMark parsing.
struct MarkdownMathItem {
    let placeholder: String
    let latex: String
    let isDisplay: Bool
}

struct MarkdownMathPreprocessResult {
    let source: String
    let items: [MarkdownMathItem]

    var inlineCount: Int { items.filter { !$0.isDisplay }.count }
    var displayCount: Int { items.filter(\.isDisplay).count }
}

/// Replaces LaTeX math with placeholders so that CommonMark emphasis, escapes,
/// inline HTML, and underscore rules cannot corrupt the formulas. The HTML
/// emitter substitutes the placeholders back into math elements.
enum MarkdownMathPreprocessor {
    static func preprocess(_ source: String) -> MarkdownMathPreprocessResult {
        let lines = source.components(separatedBy: "\n")
        var output: [String] = []
        var items: [MarkdownMathItem] = []
        var index = 0
        var fence: String?

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let activeFence = fence {
                if trimmed.hasPrefix(activeFence) {
                    fence = nil
                }
                output.append(line)
                index += 1
                continue
            }

            if let opening = fenceMarker(in: trimmed) {
                // ```math blocks become display math instead of code.
                if opening.info.lowercased() == "math" {
                    var body: [String] = []
                    var cursor = index + 1
                    while cursor < lines.count {
                        let candidate = lines[cursor].trimmingCharacters(in: .whitespaces)
                        if candidate.hasPrefix(opening.marker) {
                            break
                        }
                        body.append(lines[cursor])
                        cursor += 1
                    }
                    let latex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latex.isEmpty {
                        let item = makeItem(latex: latex, isDisplay: true, source: source, existing: items)
                        items.append(item)
                        output.append(item.placeholder)
                    }
                    index = min(cursor + 1, lines.count)
                    continue
                }

                fence = opening.marker
                output.append(line)
                index += 1
                continue
            }

            // Display math blocks: $$ ... $$ or \[ ... \] spanning lines.
            if let blockResult = consumeDisplayBlock(lines: lines, start: index, source: source, existing: items) {
                items.append(blockResult.item)
                output.append(blockResult.item.placeholder)
                index = blockResult.nextIndex
                continue
            }

            output.append(processInline(line, source: source, items: &items))
            index += 1
        }

        return MarkdownMathPreprocessResult(source: output.joined(separator: "\n"), items: items)
    }

    // MARK: - Block math

    private static func consumeDisplayBlock(
        lines: [String],
        start: Int,
        source: String,
        existing: [MarkdownMathItem]
    ) -> (item: MarkdownMathItem, nextIndex: Int)? {
        let line = lines[start]
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        for (opening, closing) in [("$$", "$$"), ("\\[", "\\]")] {
            guard trimmed.hasPrefix(opening) else { continue }
            let remainder = String(trimmed.dropFirst(opening.count))

            if let closeRange = remainder.range(of: closing) {
                // Single-line $$...$$ or \[...\]
                let latex = String(remainder[..<closeRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !latex.isEmpty {
                    let item = makeItem(latex: latex, isDisplay: true, source: source, existing: existing)
                    return (item, start + 1)
                }
            }

            var body: [String] = []
            if !remainder.isEmpty {
                body.append(remainder)
            }
            var cursor = start + 1
            var found = false
            while cursor < lines.count {
                let candidate = lines[cursor]
                if let range = candidate.range(of: closing) {
                    let head = String(candidate[..<range.lowerBound])
                    if !head.trimmingCharacters(in: .whitespaces).isEmpty {
                        body.append(head)
                    }
                    found = true
                    break
                }
                body.append(candidate)
                cursor += 1
            }
            guard found else { continue }

            let latex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !latex.isEmpty else { return nil }
            let item = makeItem(latex: latex, isDisplay: true, source: source, existing: existing)
            return (item, cursor + 1)
        }
        return nil
    }

    // MARK: - Inline math

    private static func processInline(
        _ line: String,
        source: String,
        items: inout [MarkdownMathItem]
    ) -> String {
        let characters = Array(line)
        var result = ""
        var index = 0

        while index < characters.count {
            let character = characters[index]

            // Inline code spans are copied verbatim.
            if character == "`" {
                let runLength = backtickRunLength(characters, at: index)
                let marker = String(repeating: "`", count: runLength)
                if let close = matchingBacktickRun(characters, from: index + runLength, length: runLength) {
                    result += String(characters[index..<(close + runLength)])
                    index = close + runLength
                } else {
                    result += marker
                    index += runLength
                }
                continue
            }

            if character == "\\", index + 1 < characters.count {
                let next = characters[index + 1]
                if next == "(" || next == "[" {
                    let closing: Character = next == "(" ? ")" : "]"
                    if let closeIndex = indexOfEscapedClosing(characters, from: index + 2, terminator: closing) {
                        let latex = String(characters[(index + 2)..<closeIndex]).trimmingCharacters(in: .whitespaces)
                        if !latex.isEmpty {
                            let item = makeItem(
                                latex: latex,
                                isDisplay: false,
                                source: source,
                                existing: items
                            )
                            items.append(item)
                            result += item.placeholder
                            index = closeIndex + 2
                            continue
                        }
                    }
                }
                result.append(character)
                if index + 1 < characters.count {
                    result.append(characters[index + 1])
                    index += 2
                } else {
                    index += 1
                }
                continue
            }

            if character == "$" {
                if let item = inlineDollarMath(characters, at: index, source: source, existing: items) {
                    items.append(item.item)
                    result += item.item.placeholder
                    index = item.end
                    continue
                }
                result.append(character)
                index += 1
                continue
            }

            result.append(character)
            index += 1
        }

        return result
    }

    private static func inlineDollarMath(
        _ characters: [Character],
        at start: Int,
        source: String,
        existing: [MarkdownMathItem]
    ) -> (item: MarkdownMathItem, end: Int)? {
        let isDouble = start + 1 < characters.count && characters[start + 1] == "$"
        let openLength = isDouble ? 2 : 1
        let contentStart = start + openLength
        guard contentStart < characters.count else { return nil }

        // An opening $ must be followed by non-whitespace.
        let first = characters[contentStart]
        guard first != "$", !first.isWhitespace else { return nil }

        var cursor = contentStart
        while cursor < characters.count {
            if characters[cursor] == "\\", cursor + 1 < characters.count {
                cursor += 2
                continue
            }
            if characters[cursor] == "$" {
                let closingLength = isDouble ? 2 : 1
                if isDouble {
                    guard cursor + 1 < characters.count, characters[cursor + 1] == "$" else {
                        cursor += 1
                        continue
                    }
                }
                let previous = characters[cursor - 1]
                // The closing $ must follow non-whitespace. For single dollars we
                // also require the next character to not be a digit so currency
                // such as "$5 and $10" is left alone.
                let next = cursor + closingLength < characters.count ? characters[cursor + closingLength] : " "
                let looksLikeCurrency = !isDouble && next.isNumber
                if !previous.isWhitespace && !looksLikeCurrency {
                    let rawLatex = String(characters[contentStart..<cursor])
                    let latex = rawLatex.trimmingCharacters(in: .whitespaces)
                    if !latex.isEmpty {
                        let item = makeItem(
                            latex: latex.replacingOccurrences(of: "\\$", with: "$"),
                            isDisplay: false,
                            source: source,
                            existing: existing
                        )
                        return (item, cursor + closingLength)
                    }
                }
                cursor += closingLength
                continue
            }
            if characters[cursor] == "`" {
                // Stop at an inline code span; the $ is probably literal.
                return nil
            }
            cursor += 1
        }
        return nil
    }

    // MARK: - Helpers

    private static func makeItem(
        latex: String,
        isDisplay: Bool,
        source: String,
        existing: [MarkdownMathItem]
    ) -> MarkdownMathItem {
        var counter = existing.count
        var placeholder = placeholderText(for: counter, isDisplay: isDisplay)
        while source.contains(placeholder) || existing.contains(where: { $0.placeholder == placeholder }) {
            counter += 1
            placeholder = placeholderText(for: counter, isDisplay: isDisplay)
        }
        return MarkdownMathItem(placeholder: placeholder, latex: latex, isDisplay: isDisplay)
    }

    private static func placeholderText(for counter: Int, isDisplay: Bool) -> String {
        "@@macdvi-math-\(isDisplay ? "d" : "i")\(counter)@@"
    }

    private static func backtickRunLength(_ characters: [Character], at index: Int) -> Int {
        var length = 0
        var cursor = index
        while cursor < characters.count, characters[cursor] == "`" {
            length += 1
            cursor += 1
        }
        return length
    }

    private static func matchingBacktickRun(
        _ characters: [Character],
        from index: Int,
        length: Int
    ) -> Int? {
        var cursor = index
        while cursor < characters.count {
            if characters[cursor] == "`" {
                let run = backtickRunLength(characters, at: cursor)
                if run == length {
                    return cursor
                }
                cursor += run
            } else {
                cursor += 1
            }
        }
        return nil
    }

    /// Finds a closing sequence such as `\)` or `\]`, where the backslash is part
    /// of the delimiter rather than an escape of the character after it.
    private static func indexOfEscapedClosing(
        _ characters: [Character],
        from index: Int,
        terminator: Character
    ) -> Int? {
        var cursor = index
        while cursor + 1 < characters.count {
            if characters[cursor] == "\\", characters[cursor + 1] == terminator {
                return cursor
            }
            cursor += 1
        }
        return nil
    }

    private static func fenceMarker(in trimmedLine: String) -> (marker: String, info: String)? {
        guard let first = trimmedLine.first, first == "`" || first == "~" else { return nil }
        var length = 0
        for character in trimmedLine {
            if character == first {
                length += 1
            } else {
                break
            }
        }
        guard length >= 3 else { return nil }
        let marker = String(repeating: first, count: length)
        let info = String(trimmedLine.dropFirst(length)).trimmingCharacters(in: .whitespaces)
        return (marker, info)
    }
}
