import Foundation

public enum TextProcessor {
    public static let defaultMaxParagraphChars = 160

    // MARK: - Markdown Cleaner -> Readable Plain Text
    public static func cleanMarkdown(_ input: String) -> String {
        var text = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // 1. Strip Obsidian / YAML frontmatter (--- ... ---) at top of file
        if text.hasPrefix("---\n") {
            if let endRange = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 4)..<text.endIndex) {
                text = String(text[endRange.upperBound...])
            }
        }

        // 2. Remove HTML comments
        text = replacing(text, pattern: #"<!--[\s\S]*?-->"#, with: "")

        var outputLines: [String] = []
        var inCodeFence = false

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            // Code fence markers ```lang
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }

            if inCodeFence {
                outputLines.append(rawLine.trimmingCharacters(in: .whitespaces))
                continue
            }

            // Horizontal rules (---, ***, ___)
            if matches(trimmed, pattern: #"^([-*_]\s*){3,}$"#) {
                outputLines.append("────────")
                continue
            }

            // Markdown table separator row (| --- | :---: |)
            if matches(trimmed, pattern: #"^\|?(\s*:?-{3,}:?\s*\|)+\s*:?-{3,}:?\s*\|?$"#) {
                continue
            }

            var line = trimmed

            // Markdown table data row -> clean dot-separated text
            if line.hasPrefix("|") && line.hasSuffix("|") && line.count > 2 {
                let cells = line
                    .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                line = cells.joined(separator: " · ")
            }

            // Blockquote prefix >
            line = replacing(line, pattern: #"^(>\s*)+"#, with: "")

            // Headings # .. ######
            line = replacing(line, pattern: #"^#{1,6}\s+"#, with: "")

            // Task list checkboxes
            if matches(line, pattern: #"^[-*+]\s+\[[xX]\]\s+"#) {
                line = "☑ " + replacing(line, pattern: #"^[-*+]\s+\[[xX]\]\s+"#, with: "")
            } else if matches(line, pattern: #"^[-*+]\s+\[\s\]\s+"#) {
                line = "☐ " + replacing(line, pattern: #"^[-*+]\s+\[\s\]\s+"#, with: "")
            } else if matches(line, pattern: #"^[-*+]\s+"#) {
                line = "• " + replacing(line, pattern: #"^[-*+]\s+"#, with: "")
            }

            // Images ![alt](url) -> alt (if non-empty)
            line = replacing(line, pattern: #"!\[([^\]]*)\]\([^)]+\)"#, with: "$1")

            // Markdown links [label](url) -> label
            line = replacing(line, pattern: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1")

            // Obsidian wiki links [[Page|Alias]] -> Alias, [[Page]] -> Page
            line = replacing(line, pattern: #"\[\[[^|\]]+\|([^\]]+)\]\]"#, with: "$1")
            line = replacing(line, pattern: #"\[\[([^\]]+)\]\]"#, with: "$1")

            // Inline formatting: bold, italic, strikethrough, highlight, inline code
            line = replacing(line, pattern: #"`([^`]+)`"#, with: "$1")
            line = replacing(line, pattern: #"\*\*\*([^*]+)\*\*\*"#, with: "$1")
            line = replacing(line, pattern: #"___([^_]+)___"#, with: "$1")
            line = replacing(line, pattern: #"\*\*([^*]+)\*\*"#, with: "$1")
            line = replacing(line, pattern: #"__([^_]+)__"#, with: "$1")
            line = replacing(line, pattern: #"(?<!\w)\*([^*]+)\*(?!\w)"#, with: "$1")
            line = replacing(line, pattern: #"(?<!\w)_([^_]+)_(?!\w)"#, with: "$1")
            line = replacing(line, pattern: #"~~([^~]+)~~"#, with: "$1")
            line = replacing(line, pattern: #"==([^=]+)=="#, with: "$1")

            // Escape sequences \* \# \[
            line = replacing(line, pattern: #"\\([\\`*_{}\[\]()#+\-.!|>~])"#, with: "$1")

            // Collapse multiple spaces
            line = replacing(line, pattern: #"[ \t]{2,}"#, with: " ").trimmingCharacters(in: .whitespaces)
            outputLines.append(line)
        }

        // Collapse 2+ consecutive blank lines into single blank line
        var collapsed: [String] = []
        var prevBlank = true
        for l in outputLines {
            if l.isEmpty {
                if !prevBlank {
                    collapsed.append("")
                }
                prevBlank = true
            } else {
                collapsed.append(l)
                prevBlank = false
            }
        }
        while collapsed.last == "" { collapsed.removeLast() }
        return collapsed.joined(separator: "\n")
    }

    // MARK: - Split into Lightweight Paragraphs for Band <list>
    public static func chunkIntoParagraphs(_ text: String, maxChars: Int = defaultMaxParagraphChars) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else { return [] }

        let rawLines = normalized.components(separatedBy: "\n")
        var result: [String] = []

        for rawLine in rawLines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.count <= maxChars {
                result.append(line)
            } else {
                result.append(contentsOf: splitLongLine(line, maxChars: maxChars))
            }
        }
        return result
    }

    private static func splitLongLine(_ line: String, maxChars: Int) -> [String] {
        var chunks: [String] = []
        var remaining = line[...]

        while remaining.count > maxChars {
            let limitIdx = remaining.index(remaining.startIndex, offsetBy: maxChars)
            let window = remaining[..<limitIdx]

            // Prefer splitting at sentence end, then whitespace, else hard cut
            let splitIdx: Substring.Index
            if let punct = window.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0 == ";" }),
               remaining.distance(from: remaining.startIndex, to: punct) > maxChars / 2 {
                splitIdx = remaining.index(after: punct)
            } else if let space = window.lastIndex(where: { $0.isWhitespace }) {
                splitIdx = space
            } else {
                splitIdx = limitIdx
            }

            let piece = String(remaining[..<splitIdx]).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty {
                chunks.append(piece)
            }
            remaining = remaining[splitIdx...].drop(while: { $0.isWhitespace })
        }

        let tail = String(remaining).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            chunks.append(tail)
        }
        return chunks
    }

    // MARK: - Hybrid LaTeX Classification & Deterministic Asset ID
    public static func latexAssetID(for latex: String) -> String {
        let normalized = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = MiWearCrypto.sha256(Data(("v1|" + normalized).utf8))
        return "eq_" + MiWearCrypto.hexString(digest.prefix(6))
    }

    /// Returns true if a LaTeX expression benefits from KaTeX PNG rendering on the watch
    /// (fractions with multi-char terms, roots, integrals, sums, limits, matrices, cases, accents, arrows).
    /// Simple inline expressions like `$x^2$`, `$F_1$`, `$\Delta \ge 0$`, `$\frac{1}{8}$` stay inline Unicode.
    public static func isComplexLatex(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }

        // Always complex structural commands
        let structuralTokens = [
            "\\sqrt", "\\int", "\\iint", "\\iiint", "\\oint",
            "\\sum", "\\prod", "\\lim", "\\begin{", "\\binom", "\\choose",
            "\\over", "\\vec", "\\overrightarrow", "\\overline", "\\underline",
            "\\xrightarrow", "\\xleftarrow", "\\overset", "\\underset", "\\stackrel",
            "\\cfrac", "\\dfrac", "\\tfrac", "\\hat{", "\\bar{"
        ]
        for tok in structuralTokens where s.contains(tok) {
            return true
        }

        // \frac{num}{den}: keep tiny numeric fractions like \frac{1}{8} inline,
        // render algebraic or longer fractions like \frac{-b \pm \sqrt{\Delta}}{2a} or \frac{a+b}{c} as PNG
        if let regex = try? NSRegularExpression(pattern: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            let matches = regex.matches(in: s, options: [], range: range)
            if !matches.isEmpty {
                for m in matches {
                    guard let r1 = Range(m.range(at: 1), in: s),
                          let r2 = Range(m.range(at: 2), in: s) else { continue }
                    let num = String(s[r1]).trimmingCharacters(in: .whitespaces)
                    let den = String(s[r2]).trimmingCharacters(in: .whitespaces)
                    let numSimple = num.count <= 2 && num.allSatisfy(\.isNumber)
                    let denSimple = den.count <= 2 && den.allSatisfy(\.isNumber)
                    if !(numSimple && denSimple) {
                        return true
                    }
                }
            } else if s.contains("\\frac") {
                // Nested \frac{...{...}...}{...}
                return true
            }
        }

        // Complex braced exponents/subscripts with operators or LaTeX commands
        if matches(s, pattern: #"[\^_]\{[^{}]*([+\-*/=\\])[^{}]*\}"#) {
            return true
        }

        return false
    }

    /// Extracts inline LaTeX formulas (`$...$` or `\(...\)`) from a single line that qualify as complex.
    public static func extractComplexInlineLatex(from line: String) -> [String] {
        var found: [String] = []
        let patterns = [
            #"\$\$([^$\n]+)\$\$"#,
            #"(?<!\\)\$([^$\n]+)\$(?!\d)"#,
            #"\\\((.+?)\\\)"#,
            #"\\\[(.+?)\\\]"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            for m in regex.matches(in: line, options: [], range: range) {
                guard m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: line) else { continue }
                let expr = String(line[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if isComplexLatex(expr) && !found.contains(expr) {
                    found.append(expr)
                }
            }
        }
        return found
    }

    private static func standaloneLatexExpression(from trimmed: String) -> (latex: String, isDisplay: Bool)? {
        if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4 {
            let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty && !inner.contains("$$") { return (inner, true) }
        }
        if trimmed.hasPrefix("\\[") && trimmed.hasSuffix("\\]") && trimmed.count > 4 {
            let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { return (inner, true) }
        }
        if trimmed.hasPrefix("$") && trimmed.hasSuffix("$") && !trimmed.hasPrefix("$$") && trimmed.count > 2 {
            let inner = String(trimmed.dropFirst(1).dropLast(1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty && !inner.contains("$") && isComplexLatex(inner) {
                return (inner, false)
            }
        }
        if trimmed.hasPrefix("\\(") && trimmed.hasSuffix("\\)") && trimmed.count > 4 {
            let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty && isComplexLatex(inner) {
                return (inner, false)
            }
        }
        return nil
    }

    private static func makeMathBlock(_ latex: String) -> BandBlock {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        return BandBlock(
            kind: .math,
            text: normalizeFormulasForBand(trimmed),
            latex: trimmed,
            assetId: latexAssetID(for: trimmed)
        )
    }

    // MARK: - Formula & Glyph Normalization for Vela Band Fonts
    public static func normalizeFormulasForBand(_ input: String) -> String {
        var text = input

        // Clean sizing & spacing commands
        text = replacing(text, pattern: #"\\(left|right|displaystyle|textstyle|qquad|quad)\b"#, with: " ")
        text = replacing(text, pattern: #"\\[,;:!]"#, with: " ")

        // Convert LaTeX \frac{a}{b} / \dfrac{a}{b} / \tfrac{a}{b} -> a/b (2 passes for simple nesting)
        for _ in 0..<2 {
            text = replacing(text, pattern: #"\\[dtc]?frac\{([^{}]+)\}\{([^{}]+)\}"#, with: "$1/$2")
        }
        // Convert \sqrt[n]{x} and \sqrt{x}
        text = replacing(text, pattern: #"\\sqrt\[([^\]]+)\]\{([^{}]+)\}"#, with: "$1√($2)")
        text = replacing(text, pattern: #"\\sqrt\{([^{}]+)\}"#, with: "√($1)")
        // Strip wrappers \text{}, \mathrm{}, \mathbf{}, \vec{}, \overline{}
        text = replacing(text, pattern: #"\\(?:text|mathrm|mathbf|mathit|mathbb|mathcal|vec|overrightarrow|overline|underline|hat|bar)\{([^{}]*)\}"#, with: "$1")

        // Common LaTeX operators, calculus, sets & Greek letters
        let latexReplacements: [(String, String)] = [
            (#"\\Longleftrightarrow|\\Leftrightarrow|\\iff\b"#, "⇔"),
            (#"\\Longrightarrow|\\Rightarrow|\\implies\b"#, "⇒"),
            (#"\\Longleftarrow|\\Leftarrow"#, "⇐"),
            (#"\\longrightarrow|\\rightarrow|\\to\b"#, "→"),
            (#"\\longleftarrow|\\leftarrow"#, "←"),
            (#"\\leftrightarrow"#, "↔"),
            (#"\\mapsto\b"#, "↦"),
            (#"\\times\b"#, "×"),
            (#"\\div\b"#, "÷"),
            (#"\\cdot\b"#, "·"),
            (#"\\pm\b"#, "±"),
            (#"\\mp\b"#, "∓"),
            (#"\\leq?\b"#, "≤"),
            (#"\\geq?\b"#, "≥"),
            (#"\\neq?\b"#, "≠"),
            (#"\\approx\b"#, "≈"),
            (#"\\equiv\b"#, "≡"),
            (#"\\infty\b"#, "∞"),
            (#"\\int\b"#, "∫"),
            (#"\\sum\b"#, "∑"),
            (#"\\prod\b"#, "∏"),
            (#"\\in\b"#, "∈"),
            (#"\\notin\b"#, "∉"),
            (#"\\subseteq\b"#, "⊆"),
            (#"\\subset\b"#, "⊂"),
            (#"\\cup\b"#, "∪"),
            (#"\\cap\b"#, "∩"),
            (#"\\forall\b"#, "∀"),
            (#"\\exists\b"#, "∃"),
            (#"\\emptyset|\\varnothing"#, "∅"),
            (#"\\perp\b"#, "⊥"),
            (#"\\parallel\b"#, "∥"),
            (#"\\angle\b"#, "∠"),
            (#"\\degree|\^\\circ|\^\{\\circ\}"#, "°"),
            (#"\\pi\b"#, "π"),
            (#"\\Pi\b"#, "Π"),
            (#"\\omega\b"#, "ω"),
            (#"\\Omega\b"#, "Ω"),
            (#"\\alpha\b"#, "α"),
            (#"\\beta\b"#, "β"),
            (#"\\gamma\b"#, "γ"),
            (#"\\Gamma\b"#, "Γ"),
            (#"\\delta\b"#, "δ"),
            (#"\\Delta\b"#, "Δ"),
            (#"\\varepsilon|\\epsilon"#, "ε"),
            (#"\\lambda\b"#, "λ"),
            (#"\\Lambda\b"#, "Λ"),
            (#"\\mu\b"#, "μ"),
            (#"\\rho\b"#, "ρ"),
            (#"\\sigma\b"#, "σ"),
            (#"\\Sigma\b"#, "Σ"),
            (#"\\tau\b"#, "τ"),
            (#"\\varphi|\\phi"#, "φ"),
            (#"\\Phi\b"#, "Φ"),
            (#"\\theta\b"#, "θ"),
            (#"\\Theta\b"#, "Θ"),
            (#"\\eta\b"#, "η"),
            (#"\\psi\b"#, "ψ"),
            (#"\\Psi\b"#, "Ψ"),
            (#"\\(lim|sin|cos|tan|cot|sec|csc|ln|log|exp|max|min|det)\b"#, "$1")
        ]
        for (pattern, repl) in latexReplacements {
            text = replacing(text, pattern: pattern, with: repl)
        }

        // Convert subscripts F_{1} / F_1 / G_P -> F1 / GP
        text = replacing(text, pattern: #"([A-Za-z])_\{([A-Za-z0-9]+)\}"#, with: "$1$2")
        text = replacing(text, pattern: #"([A-Za-z])_([A-Za-z0-9])"#, with: "$1$2")
        // Convert common superscripts x^{2} / x^2 -> x² / x³ / xⁿ
        text = replacing(text, pattern: #"\^\{0\}|\^0\b"#, with: "⁰")
        text = replacing(text, pattern: #"\^\{1\}|\^1\b"#, with: "¹")
        text = replacing(text, pattern: #"\^\{2\}|\^2\b"#, with: "²")
        text = replacing(text, pattern: #"\^\{3\}|\^3\b"#, with: "³")
        text = replacing(text, pattern: #"\^\{n\}|\^n\b"#, with: "ⁿ")
        text = replacing(text, pattern: #"\^\{([^{}]+)\}"#, with: "^$1")

        // Strip inline/display math wrappers ($$...$$, $...$, \[...\], \(...\))
        text = replacing(text, pattern: #"\$\$([^$]+)\$\$"#, with: "$1")
        text = replacing(text, pattern: #"(?<!\\)\$([^$\n]+)\$(?!\d)"#, with: "$1")
        text = replacing(text, pattern: #"\\\[([\s\S]+?)\\\]"#, with: "$1")
        text = replacing(text, pattern: #"\\\((.+?)\\\)"#, with: "$1")

        // Replace Unicode symbols frequently missing in Xiaomi Vela system fonts
        let glyphMap: [(String, String)] = [
            ("♀\\♂", "Cái/Đực"),
            ("♂\\♀", "Đực/Cái"),
            ("♀/♂", "Cái/Đực"),
            ("♂/♀", "Đực/Cái"),
            ("♂", "(Đực)"),
            ("♀", "(Cái)"),
            ("₀", "0"), ("₁", "1"), ("₂", "2"), ("₃", "3"), ("₄", "4"),
            ("₅", "5"), ("₆", "6"), ("₇", "7"), ("₈", "8"), ("₉", "9"),
            ("½", "1/2"), ("¼", "1/4"), ("¾", "3/4"), ("⅓", "1/3"), ("⅔", "2/3"),
            ("⅛", "1/8"), ("⅜", "3/8"), ("⅝", "5/8"), ("⅞", "7/8")
        ]
        for (src, dst) in glyphMap {
            text = text.replacingOccurrences(of: src, with: dst)
        }

        // Clean extra spaces created by LaTeX command removal
        text = replacing(text, pattern: #"[ \t]{2,}"#, with: " ").trimmingCharacters(in: .whitespaces)
        return text
    }

    // MARK: - Strip Inline Markdown & Normalize Formulas
    private static func cleanInlineMarkdown(_ input: String) -> String {
        var line = normalizeFormulasForBand(input)
        // Images ![alt](url) -> alt
        line = replacing(line, pattern: #"!\[([^\]]*)\]\([^)]+\)"#, with: "$1")
        // Markdown links [label](url) -> label
        line = replacing(line, pattern: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1")
        // Obsidian wiki links [[Page|Alias]] -> Alias, [[Page]] -> Page
        line = replacing(line, pattern: #"\[\[[^|\]]+\|([^\]]+)\]\]"#, with: "$1")
        line = replacing(line, pattern: #"\[\[([^\]]+)\]\]"#, with: "$1")
        // Inline code, bold, italic, strikethrough, highlight
        line = replacing(line, pattern: #"`([^`]+)`"#, with: "$1")
        line = replacing(line, pattern: #"\*\*\*([^*]+)\*\*\*"#, with: "$1")
        line = replacing(line, pattern: #"___([^_]+)___"#, with: "$1")
        line = replacing(line, pattern: #"\*\*([^*]+)\*\*"#, with: "$1")
        line = replacing(line, pattern: #"__([^_]+)__"#, with: "$1")
        line = replacing(line, pattern: #"(?<!\w)\*([^*]+)\*(?!\w)"#, with: "$1")
        line = replacing(line, pattern: #"(?<!\w)_([^_]+)_(?!\w)"#, with: "$1")
        line = replacing(line, pattern: #"~~([^~]+)~~"#, with: "$1")
        line = replacing(line, pattern: #"==([^=]+)=="#, with: "$1")
        // Escape sequences \* \# \[
        line = replacing(line, pattern: #"\\([\\`*_{}\[\]()#+\-.!|>~])"#, with: "$1")
        // Collapse extra whitespace
        line = replacing(line, pattern: #"[ \t]{2,}"#, with: " ").trimmingCharacters(in: .whitespaces)
        return line
    }

    /// Splits a leading `**Bold Label** rest of line` into (label, body) for Band visual emphasis.
    private static func splitLeadingBoldLabel(_ raw: String) -> (label: String, body: String)? {
        guard let regex = try? NSRegularExpression(pattern: #"^\*\*([^*]{1,48})\*\*\s+(.+)$"#) else {
            return nil
        }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        guard let match = regex.firstMatch(in: raw, options: [], range: range),
              let labelRange = Range(match.range(at: 1), in: raw),
              let bodyRange = Range(match.range(at: 2), in: raw) else {
            return nil
        }
        let label = cleanInlineMarkdown(String(raw[labelRange]))
        let body = cleanInlineMarkdown(String(raw[bodyRange]))
        guard !label.isEmpty, !body.isEmpty else { return nil }
        return (label, body)
    }

    private static func isWholeLineBold(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("**") && trimmed.hasSuffix("**") && trimmed.count > 4 {
            let inner = trimmed.dropFirst(2).dropLast(2)
            return !inner.contains("**")
        }
        if trimmed.hasPrefix("__") && trimmed.hasSuffix("__") && trimmed.count > 4 {
            let inner = trimmed.dropFirst(2).dropLast(2)
            return !inner.contains("__")
        }
        return false
    }

    private static func isTableSeparatorRow(_ trimmed: String) -> Bool {
        matches(trimmed, pattern: #"^\|?(\s*:?-{3,}:?\s*\|)+\s*:?-{3,}:?\s*\|?$"#)
    }

    private static func parseTableCells(_ trimmed: String) -> [String] {
        var working = trimmed
        if working.hasPrefix("|") { working.removeFirst() }
        if working.hasSuffix("|") { working.removeLast() }
        return working
            .components(separatedBy: "|")
            .map { cleanInlineMarkdown($0.trimmingCharacters(in: .whitespaces)) }
    }

    // MARK: - Compile Markdown -> Pre-compiled Lightweight BandBlock AST
    public static func parseMarkdownBlocks(
        _ input: String,
        maxParagraphChars: Int = 180,
        renderLatexImages: Bool = true
    ) -> [BandBlock] {
        var text = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Strip YAML frontmatter
        if text.hasPrefix("---\n") {
            if let endRange = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 4)..<text.endIndex) {
                text = String(text[endRange.upperBound...])
            }
        }
        text = replacing(text, pattern: #"<!--[\s\S]*?-->"#, with: "")

        let lines = text.components(separatedBy: "\n")
        var blocks: [BandBlock] = []
        var idx = 0

        while idx < lines.count {
            let rawLine = lines[idx]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                idx += 1
                continue
            }

            // 0. Multi-line or single-line Display LaTeX Block ($$...$$ or \[...\])
            if trimmed == "$$" || (trimmed.hasPrefix("$$") && !trimmed.dropFirst(2).contains("$$")) {
                let firstPart = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                idx += 1
                var mathLines: [String] = firstPart.isEmpty ? [] : [firstPart]
                while idx < lines.count {
                    let curTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                    if curTrimmed == "$$" {
                        idx += 1
                        break
                    }
                    if curTrimmed.hasSuffix("$$") {
                        let tail = String(curTrimmed.dropLast(2)).trimmingCharacters(in: .whitespaces)
                        if !tail.isEmpty { mathLines.append(tail) }
                        idx += 1
                        break
                    }
                    mathLines.append(lines[idx])
                    idx += 1
                }
                let latex = mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !latex.isEmpty {
                    if renderLatexImages {
                        blocks.append(makeMathBlock(latex))
                    } else {
                        blocks.append(BandBlock(kind: .code, text: normalizeFormulasForBand(latex)))
                    }
                }
                continue
            }

            if trimmed == "\\[" || (trimmed.hasPrefix("\\[") && !trimmed.contains("\\]")) {
                let firstPart = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                idx += 1
                var mathLines: [String] = firstPart.isEmpty ? [] : [firstPart]
                while idx < lines.count {
                    let curTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                    if curTrimmed == "\\]" {
                        idx += 1
                        break
                    }
                    if curTrimmed.hasSuffix("\\]") {
                        let tail = String(curTrimmed.dropLast(2)).trimmingCharacters(in: .whitespaces)
                        if !tail.isEmpty { mathLines.append(tail) }
                        idx += 1
                        break
                    }
                    mathLines.append(lines[idx])
                    idx += 1
                }
                let latex = mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !latex.isEmpty {
                    if renderLatexImages {
                        blocks.append(makeMathBlock(latex))
                    } else {
                        blocks.append(BandBlock(kind: .code, text: normalizeFormulasForBand(latex)))
                    }
                }
                continue
            }

            if let standalone = standaloneLatexExpression(from: trimmed) {
                if renderLatexImages {
                    blocks.append(makeMathBlock(standalone.latex))
                } else {
                    blocks.append(BandBlock(kind: .code, text: normalizeFormulasForBand(standalone.latex)))
                }
                idx += 1
                continue
            }

            // 1. Fenced code / formula block (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = trimmed.hasPrefix("```") ? "```" : "~~~"
                idx += 1
                var codeLines: [String] = []
                while idx < lines.count {
                    let cur = lines[idx]
                    if cur.trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                        idx += 1
                        break
                    }
                    codeLines.append(normalizeFormulasForBand(cur))
                    idx += 1
                }
                let joined = codeLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !joined.isEmpty {
                    // Keep individual code blocks compact for LVGL text buffers
                    let parts = splitCodeBlock(joined, maxLines: 10)
                    for part in parts {
                        blocks.append(BandBlock(kind: .code, text: part))
                    }
                }
                continue
            }

            // 2. Markdown Table (header row + |---|---| separator + data rows)
            if trimmed.contains("|"), idx + 1 < lines.count {
                let nextTrimmed = lines[idx + 1].trimmingCharacters(in: .whitespaces)
                if isTableSeparatorRow(nextTrimmed) {
                    var headers = parseTableCells(trimmed)
                    idx += 2
                    var rows: [[String]] = []
                    while idx < lines.count {
                        let rowTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                        guard !rowTrimmed.isEmpty && rowTrimmed.contains("|") && !isTableSeparatorRow(rowTrimmed) else {
                            break
                        }
                        rows.append(parseTableCells(rowTrimmed))
                        idx += 1
                    }
                    let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
                    if colCount > 0 {
                        while headers.count < colCount { headers.append("") }
                        let normalizedRows = rows.map { row -> [String] in
                            var r = row
                            while r.count < colCount { r.append("") }
                            return Array(r.prefix(colCount))
                        }
                        // Precompute pixel widths for 212px Band horizontal scroll table
                        var colWidths: [Int] = []
                        for c in 0..<colCount {
                            var maxChars = headers[c].count
                            for row in normalizedRows {
                                maxChars = max(maxChars, row[c].count)
                            }
                            let px = max(58, min(132, maxChars * 9 + 18))
                            colWidths.append(px)
                        }
                        blocks.append(BandBlock(
                            kind: .table,
                            headers: Array(headers.prefix(colCount)),
                            rows: normalizedRows,
                            colWidths: colWidths
                        ))
                        continue
                    }
                }
            }

            // 3. Horizontal rule (---, ***, ___)
            if matches(trimmed, pattern: #"^([-*_]\s*){3,}$"#) {
                blocks.append(BandBlock(kind: .hr))
                idx += 1
                continue
            }

            // 4. Headings (#, ##, ###..######)
            if let hMatch = firstMatchGroups(trimmed, pattern: #"^(#{1,6})\s+(.+)$"#) {
                let level = hMatch[0].count
                let headingText = cleanInlineMarkdown(hMatch[1])
                if !headingText.isEmpty {
                    let kind: BandBlock.Kind = (level == 1) ? .h1 : (level == 2 ? .h2 : .h3)
                    blocks.append(BandBlock(kind: kind, text: headingText))
                }
                idx += 1
                continue
            }

            // 5. Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                let innerRaw = replacing(trimmed, pattern: #"^(>\s*)+"#, with: "")
                if let split = splitLeadingBoldLabel(innerRaw) {
                    blocks.append(BandBlock(kind: .quote, text: split.body, label: split.label))
                } else {
                    let clean = cleanInlineMarkdown(innerRaw)
                    if !clean.isEmpty {
                        blocks.append(BandBlock(kind: .quote, text: clean))
                    }
                }
                if renderLatexImages {
                    for expr in extractComplexInlineLatex(from: innerRaw) {
                        blocks.append(makeMathBlock(expr))
                    }
                }
                idx += 1
                continue
            }

            // Leading indentation check for 2-level lists
            let leadingSpaces = rawLine.prefix(while: { $0 == " " || $0 == "\t" })
                .reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let indentLevel = leadingSpaces >= 2 ? 1 : 0

            // 6. Task checklist (- [x] / - [ ])
            if let done = firstMatchGroups(trimmed, pattern: #"^[-*+]\s+\[[xX]\]\s+(.+)$"#) {
                let clean = cleanInlineMarkdown(done[0])
                if !clean.isEmpty {
                    blocks.append(BandBlock(kind: .todo, text: clean, indent: indentLevel, checked: true))
                }
                idx += 1
                continue
            }
            if let open = firstMatchGroups(trimmed, pattern: #"^[-*+]\s+\[\s\]\s+(.+)$"#) {
                let clean = cleanInlineMarkdown(open[0])
                if !clean.isEmpty {
                    blocks.append(BandBlock(kind: .todo, text: clean, indent: indentLevel, checked: false))
                }
                idx += 1
                continue
            }

            // 7. Unordered list (- / * / + / • / ◦)
            if let bullet = firstMatchGroups(trimmed, pattern: #"^[-*+•◦]\s+(.+)$"#) {
                let rawBody = bullet[0]
                let marker = indentLevel > 0 ? "◦" : "•"
                if let split = splitLeadingBoldLabel(rawBody) {
                    blocks.append(BandBlock(kind: .li, text: split.body, label: split.label, marker: marker, indent: indentLevel))
                } else {
                    let clean = cleanInlineMarkdown(rawBody)
                    if !clean.isEmpty {
                        blocks.append(BandBlock(kind: .li, text: clean, marker: marker, indent: indentLevel))
                    }
                }
                if renderLatexImages {
                    for expr in extractComplexInlineLatex(from: rawBody) {
                        blocks.append(makeMathBlock(expr))
                    }
                }
                idx += 1
                continue
            }

            // 8. Ordered / lettered list (1. / 2) / a) / b))
            if let ordered = firstMatchGroups(trimmed, pattern: #"^(\d+[.)]|[a-zA-Z]\))\s+(.+)$"#) {
                let marker = ordered[0]
                let rawBody = ordered[1]
                if let split = splitLeadingBoldLabel(rawBody) {
                    blocks.append(BandBlock(kind: .li, text: split.body, label: split.label, marker: marker, indent: indentLevel))
                } else {
                    let clean = cleanInlineMarkdown(rawBody)
                    if !clean.isEmpty {
                        blocks.append(BandBlock(kind: .li, text: clean, marker: marker, indent: indentLevel))
                    }
                }
                if renderLatexImages {
                    for expr in extractComplexInlineLatex(from: rawBody) {
                        blocks.append(makeMathBlock(expr))
                    }
                }
                idx += 1
                continue
            }

            // 9. Standalone bold line (**Đáp án:**, **Câu 1.**)
            if isWholeLineBold(trimmed) {
                let clean = cleanInlineMarkdown(trimmed)
                if !clean.isEmpty {
                    blocks.append(BandBlock(kind: .bold, text: clean))
                }
                idx += 1
                continue
            }

            // 10. Paragraph with bold lead-in label (**Câu 1.** Trong chương trình...)
            if let split = splitLeadingBoldLabel(trimmed) {
                let chunks = split.body.count <= maxParagraphChars
                    ? [split.body]
                    : splitLongLine(split.body, maxChars: maxParagraphChars)
                for (ci, piece) in chunks.enumerated() {
                    blocks.append(BandBlock(kind: .p, text: piece, label: ci == 0 ? split.label : ""))
                }
                if renderLatexImages {
                    for expr in extractComplexInlineLatex(from: trimmed) {
                        blocks.append(makeMathBlock(expr))
                    }
                }
                idx += 1
                continue
            }

            // 11. Standard paragraph (chunked for fast Vela scrolling)
            let clean = cleanInlineMarkdown(trimmed)
            if !clean.isEmpty {
                let chunks = clean.count <= maxParagraphChars
                    ? [clean]
                    : splitLongLine(clean, maxChars: maxParagraphChars)
                for piece in chunks {
                    blocks.append(BandBlock(kind: .p, text: piece))
                }
            }
            if renderLatexImages {
                for expr in extractComplexInlineLatex(from: trimmed) {
                    blocks.append(makeMathBlock(expr))
                }
            }
            idx += 1
        }

        return blocks
    }

    private static func splitCodeBlock(_ text: String, maxLines: Int) -> [String] {
        let lines = text.components(separatedBy: "\n")
        guard lines.count > maxLines else { return [text] }
        var out: [String] = []
        var offset = 0
        while offset < lines.count {
            let end = min(offset + maxLines, lines.count)
            out.append(lines[offset..<end].joined(separator: "\n"))
            offset = end
        }
        return out
    }

    // MARK: - Prepare Full Payload & Hash for Delta Sync
    public static func prepareForBand(note: NoteItem) -> PreparedBandNote {
        let mode = note.effectiveRenderMode
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Không tiêu đề"
            : note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = note.tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let pin = note.isPinned ? 1 : 0

        let blocks: [BandBlock]
        let paragraphs: [String]
        let bodyObj: [String: Any]

        switch mode {
        case .markdown:
            blocks = parseMarkdownBlocks(note.rawContent, renderLatexImages: note.effectiveRenderLatexImages)
            paragraphs = blocks.flatMap { block -> [String] in
                let fb = block.plainFallbackText
                return fb.isEmpty ? [] : [fb]
            }
            bodyObj = [
                "v": 2,
                "id": note.id,
                "b": blocks.map { $0.toJSONObject(allowMathImage: true) }
            ]
        case .cleanPlain:
            let cleaned = cleanMarkdown(note.rawContent)
            paragraphs = chunkIntoParagraphs(cleaned)
            blocks = paragraphs.map { BandBlock(kind: .p, text: $0) }
            bodyObj = ["id": note.id, "p": paragraphs]
        case .rawPlain:
            paragraphs = chunkIntoParagraphs(note.rawContent)
            blocks = paragraphs.map { BandBlock(kind: .p, text: $0) }
            bodyObj = ["id": note.id, "p": paragraphs]
        }

        let bodyData = (try? JSONSerialization.data(withJSONObject: bodyObj, options: [.sortedKeys])) ?? Data("{\"p\":[]}".utf8)

        let latexSeed = blocks
            .filter { $0.kind == .math }
            .map { $0.assetId }
            .joined(separator: ",")
        let hashInput = latexSeed.isEmpty ? bodyData : (bodyData + Data(("|" + latexSeed).utf8))
        let contentHash = shortHash(hashInput)
        let metaSeed = "\(title)|\(tag)|\(pin)|\(contentHash)"
        let fullHash = shortHash(Data(metaSeed.utf8))
        let charCount = blocks.reduce(0) { $0 + $1.approxCharCount }

        return PreparedBandNote(
            id: note.id,
            title: title,
            tag: tag,
            pin: pin,
            renderMode: mode,
            blocks: blocks,
            paragraphs: paragraphs,
            contentHash: contentHash,
            fullHash: fullHash,
            charCount: charCount,
            bodyJsonData: bodyData
        )
    }

    public static func encodeBodyJSON(
        for item: PreparedBandNote,
        renderedDimensions: [String: (width: Int, height: Int)],
        allowMathImages: Bool
    ) -> Data {
        guard item.renderMode == .markdown else {
            return item.bodyJsonData
        }
        let resolvedBlocks = item.blocks.map { block -> BandBlock in
            guard block.kind == .math, allowMathImages, let dims = renderedDimensions[block.assetId] else {
                return block
            }
            return block.withRenderedImage(width: dims.width, height: dims.height)
        }
        let bodyObj: [String: Any] = [
            "v": 2,
            "id": item.id,
            "b": resolvedBlocks.map { $0.toJSONObject(allowMathImage: allowMathImages) }
        ]
        return (try? JSONSerialization.data(withJSONObject: bodyObj, options: [.sortedKeys])) ?? item.bodyJsonData
    }

    public static func encodeLegacyPlainBodyJSON(for item: PreparedBandNote) -> Data {
        let obj: [String: Any] = ["id": item.id, "p": item.paragraphs]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{\"p\":[]}".utf8)
    }

    /// Composite hash format: "<contentHash>:<metaHash>" so Delta Sync can distinguish
    /// content changes (requiring full chunk upload) from metadata-only changes (fast doc_meta).
    public static func encodeCombinedHash(_ note: PreparedBandNote) -> String {
        "\(note.contentHash):\(note.fullHash)"
    }

    public static func splitCombinedHash(_ combined: String) -> (content: String, full: String) {
        let parts = combined.split(separator: ":", maxSplits: 1)
        if parts.count == 2 {
            return (String(parts[0]), String(parts[1]))
        }
        return (combined, combined)
    }

    private static func shortHash(_ data: Data) -> String {
        MiWearCrypto.hexString(MiWearCrypto.sha256(data).prefix(8))
    }

    private static func firstMatchGroups(_ input: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = regex.firstMatch(in: input, options: [], range: range),
              match.numberOfRanges > 1 else {
            return nil
        }
        var groups: [String] = []
        for i in 1..<match.numberOfRanges {
            if let r = Range(match.range(at: i), in: input) {
                groups.append(String(input[r]))
            } else {
                groups.append("")
            }
        }
        return groups
    }

    private static func replacing(_ input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func matches(_ input: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.firstMatch(in: input, options: [], range: range) != nil
    }
}
