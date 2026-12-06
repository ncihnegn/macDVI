import Foundation

enum TeXFileLocator {
    private static var cache: [String: String] = [:]
    /// Names already known not to resolve, so a miss is not re-queried (each
    /// `kpsewhich` spawn costs ~66 ms, and a PDF font lookup probes several
    /// candidate file names per font).
    private static var knownMissing: Set<String> = []
    private static var lsRIndexCache: [String: String]?
    private static var _allowSubprocessLookup: Bool = true
    private static let lock = NSLock()
    private static let indexedExtensions: Set<String> = [
        "tfm", "vf", "pfb", "pfa", "otf", "ttf", "pk", "gf", "map", "enc"
    ]

    static var allowSubprocessLookup: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _allowSubprocessLookup
        }
        set {
            lock.lock()
            _allowSubprocessLookup = newValue
            lock.unlock()
        }
    }

    private static let standardSearchDirectories: [URL] = {
        var dirs: [URL] = []
        let fm = FileManager.default

        if let bundledTexmf = Bundle.main.resourceURL?.appendingPathComponent("texmf", isDirectory: true),
           fm.fileExists(atPath: bundledTexmf.path) {
            dirs.append(bundledTexmf)
        }

        let texliveRoot = "/usr/local/texlive"
        if let subdirs = try? fm.contentsOfDirectory(atPath: texliveRoot) {
            for sub in subdirs.sorted().reversed() {
                let base = "\(texliveRoot)/\(sub)"
                let dist = "\(base)/texmf-dist/fonts"
                let varfonts = "\(base)/texmf-var/fonts"
                let varmap1 = "\(base)/texmf-var/fonts/map/pdftex/updmap"
                let varmap2 = "\(base)/texmf-var/fonts/map/dvips/updmap"
                let mapdir = "\(base)/texmf-dist/fonts/map/pdftex/updmap"
                for path in [
                    "\(dist)/type1/public/amsfonts/cm",
                    "\(dist)/type1/public/amsfonts/symbols",
                    "\(dist)/type1/public/amsfonts/latx-fonts",
                    "\(dist)/type1/public/lm",
                    "\(dist)/tfm/public/cm",
                    "\(dist)/tfm/public/amsfonts/cmextra",
                    "\(dist)/tfm/public/amsfonts/symbols",
                    "\(dist)/tfm/public/lm",
                    "\(varfonts)/tfm/public/cm",
                    "\(dist)/vf/public/cm",
                    "\(dist)/vf/public/lm",
                    varmap1,
                    varmap2,
                    mapdir
                ] {
                    if fm.fileExists(atPath: path) {
                        dirs.append(URL(fileURLWithPath: path))
                    }
                }
            }
        }

        for root in ["/Library/TeX/Root/texmf-dist/fonts", "/opt/homebrew/share/texmf-dist/fonts"] {
            for sub in [
                "type1/public/amsfonts/cm",
                "type1/public/lm",
                "tfm/public/cm",
                "tfm/public/lm",
                "vf/public/cm",
                "vf/public/lm",
                "map/pdftex/updmap"
            ] {
                let path = "\(root)/\(sub)"
                if fm.fileExists(atPath: path) {
                    dirs.append(URL(fileURLWithPath: path))
                }
            }
        }

        return dirs
    }()

    static func findFile(named fileName: String) -> String? {
        lock.lock()
        if let cached = cache[fileName] {
            lock.unlock()
            return cached
        }
        if knownMissing.contains(fileName) {
            lock.unlock()
            return nil
        }
        lock.unlock()

        for dir in standardSearchDirectories {
            let candidate = dir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: candidate.path) {
                lock.lock()
                cache[fileName] = candidate.path
                lock.unlock()
                return candidate.path
            }
        }

        if let indexed = findInLsR(named: fileName) {
            lock.lock()
            cache[fileName] = indexed
            lock.unlock()
            return indexed
        }

        // Only a real `kpsewhich` miss is authoritative; a lookup suppressed by
        // the subprocess switch must stay retryable.
        let canUseSubprocess = allowSubprocessLookup
        let result = canUseSubprocess ? runKpsewhich(arguments: [fileName]) : nil

        lock.lock()
        if let result {
            cache[fileName] = result
        } else if canUseSubprocess {
            knownMissing.insert(fileName)
        }
        lock.unlock()
        return result
    }

    static func findTFM(named fontName: String) -> String? {
        findFile(named: "\(fontName).tfm")
    }

    static func findPK(named fontName: String) -> String? {
        findFile(named: fontName, format: "pk")
    }

    static func findGF(named fontName: String) -> String? {
        findFile(named: fontName, format: "gf")
    }

    static func findFile(named fileName: String, format: String) -> String? {
        let lowerFormat = format.lowercased()
        let cacheKey = "\(lowerFormat):\(fileName)"
        lock.lock()
        if let cached = cache[cacheKey] {
            lock.unlock()
            return cached
        }
        if knownMissing.contains(cacheKey) {
            lock.unlock()
            return nil
        }
        lock.unlock()

        if (lowerFormat == "pk" || lowerFormat == "gf"), !fileName.contains(".") {
            let preferredSuffixes = [
                "600\(lowerFormat)",
                lowerFormat,
                "1200\(lowerFormat)",
                "300\(lowerFormat)",
                "2400\(lowerFormat)"
            ]
            for suffix in preferredSuffixes {
                let candidateName = "\(fileName).\(suffix)"
                for dir in standardSearchDirectories {
                    let candidate = dir.appendingPathComponent(candidateName)
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        lock.lock()
                        cache[cacheKey] = candidate.path
                        lock.unlock()
                        return candidate.path
                    }
                }
                if let indexed = findInLsR(named: candidateName) {
                    lock.lock()
                    cache[cacheKey] = indexed
                    lock.unlock()
                    return indexed
                }
            }

            if let closest = findClosestResolutionInIndex(baseName: fileName, format: lowerFormat) {
                lock.lock()
                cache[cacheKey] = closest
                lock.unlock()
                return closest
            }
        } else {
            // Check standard directories first
            let targetName = fileName.contains(".") ? fileName : "\(fileName).\(format)"
            for dir in standardSearchDirectories {
                let candidate = dir.appendingPathComponent(targetName)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    lock.lock()
                    cache[cacheKey] = candidate.path
                    lock.unlock()
                    return candidate.path
                }
            }

            if let indexed = findInLsR(named: targetName) {
                lock.lock()
                cache[cacheKey] = indexed
                lock.unlock()
                return indexed
            }
        }

        let formatArg = "--format=\(format)"
        let canUseSubprocess = allowSubprocessLookup
        let result = canUseSubprocess ? runKpsewhich(arguments: [formatArg, fileName]) : nil

        lock.lock()
        if let result {
            cache[cacheKey] = result
        } else if canUseSubprocess {
            knownMissing.insert(cacheKey)
        }
        lock.unlock()
        return result
    }

    static func prefetchFiles(named fileNames: [String]) {
        var stillMissing: [String] = []
        let lsR = loadLsRIndex()

        lock.lock()
        for name in fileNames {
            if cache[name] != nil || knownMissing.contains(name) { continue }
            var foundPath: String?
            for dir in standardSearchDirectories {
                let candidate = dir.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    foundPath = candidate.path
                    break
                }
            }
            if foundPath == nil, let indexed = lsR[name] ?? lsR[name.lowercased()],
               FileManager.default.fileExists(atPath: indexed) {
                foundPath = indexed
            }
            if let foundPath {
                cache[name] = foundPath
            } else {
                stillMissing.append(name)
            }
        }
        let canUseSubprocess = _allowSubprocessLookup
        lock.unlock()

        guard canUseSubprocess, !stillMissing.isEmpty else { return }

        let executable = executablePath()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = executable.hasSuffix("/env")
            ? ["kpsewhich"] + stillMissing
            : stillMissing

        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return }

        let resolvedLines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var resolvedMap: [String: String] = [:]
        for path in resolvedLines {
            let fileName = (path as NSString).lastPathComponent
            resolvedMap[fileName] = path
            resolvedMap[fileName.lowercased()] = path
        }

        lock.lock()
        for requested in stillMissing {
            if let found = resolvedMap[requested] ?? resolvedMap[requested.lowercased()] {
                cache[requested] = found
            } else {
                knownMissing.insert(requested)
            }
        }
        lock.unlock()
    }

    private static func runKpsewhich(arguments: [String]) -> String? {
        let executable = executablePath()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = executable.hasSuffix("/env")
            ? ["kpsewhich"] + arguments
            : arguments

        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else {
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        let path = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return path?.isEmpty == false ? path : nil
    }

    private static func executablePath() -> String {
        let common = [
            "/usr/local/bin/kpsewhich",
            "/Library/TeX/texbin/kpsewhich",
            "/opt/homebrew/bin/kpsewhich",
            "/usr/texbin/kpsewhich",
            "/usr/bin/kpsewhich"
        ]
        for path in common where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/usr/bin/env"
    }

    private static func isIndexedExtension(_ ext: String) -> Bool {
        if indexedExtensions.contains(ext) {
            return true
        }
        return parseResolutionExtension(ext, suffix: "pk") != nil
            || parseResolutionExtension(ext, suffix: "gf") != nil
    }

    private static func parseResolutionExtension(_ ext: String, suffix: String) -> Int? {
        guard ext.count > suffix.count, ext.hasSuffix(suffix) else {
            return nil
        }
        let prefix = ext.dropLast(suffix.count)
        guard prefix.allSatisfy(\.isASCII), prefix.allSatisfy(\.isNumber) else {
            return nil
        }
        return Int(prefix)
    }

    private static func findClosestResolutionInIndex(baseName: String, format: String) -> String? {
        let lowerPrefix = "\(baseName.lowercased())."
        let index = loadLsRIndex()
        let fm = FileManager.default
        var best: (distance: Int, path: String)?

        for (key, path) in index {
            guard key.hasPrefix(lowerPrefix) else { continue }
            let ext = String(key.dropFirst(lowerPrefix.count))
            guard let dpi = parseResolutionExtension(ext, suffix: format),
                  fm.fileExists(atPath: path) else {
                continue
            }
            let distance = abs(dpi - 600)
            if best == nil || distance < best!.distance {
                best = (distance, path)
            }
        }
        return best?.path
    }

    private static func findInLsR(named fileName: String) -> String? {
        let index = loadLsRIndex()
        guard let candidate = index[fileName] ?? index[fileName.lowercased()],
              FileManager.default.fileExists(atPath: candidate) else {
            return nil
        }
        return candidate
    }

    private static func loadLsRIndex() -> [String: String] {
        lock.lock()
        if let cached = lsRIndexCache {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let fm = FileManager.default
        var lsRFiles: [String] = []
        var fontTreeRoots: [String] = []
        let texliveRoot = "/usr/local/texlive"
        if let subdirs = try? fm.contentsOfDirectory(atPath: texliveRoot) {
            for sub in subdirs.sorted().reversed() {
                lsRFiles.append("\(texliveRoot)/\(sub)/ls-R")
                lsRFiles.append("\(texliveRoot)/\(sub)/texmf-var/ls-R")
                lsRFiles.append("\(texliveRoot)/\(sub)/texmf-dist/ls-R")
                for kind in ["pk", "gf", "tfm"] {
                    fontTreeRoots.append("\(texliveRoot)/\(sub)/texmf-var/fonts/\(kind)")
                }
            }
        }
        lsRFiles.append("/Library/TeX/Root/texmf-dist/ls-R")
        lsRFiles.append("/opt/homebrew/share/texmf-dist/ls-R")
        for kind in ["pk", "gf"] {
            fontTreeRoots.append("/Library/TeX/Root/texmf-var/fonts/\(kind)")
            fontTreeRoots.append("/opt/homebrew/share/texmf-var/fonts/\(kind)")
        }

        let home = NSHomeDirectory()
        if let homeEntries = try? fm.contentsOfDirectory(atPath: home) {
            for entry in homeEntries.filter({ $0.hasPrefix(".texlive") }).sorted().reversed() {
                for kind in ["pk", "gf", "tfm"] {
                    fontTreeRoots.append("\(home)/\(entry)/texmf-var/fonts/\(kind)")
                }
            }
        }
        for kind in ["pk", "gf", "tfm"] {
            fontTreeRoots.append("\(home)/Library/texmf/fonts/\(kind)")
        }

        var index: [String: String] = [:]
        func recordFile(name: String, fullPath: String) {
            if index[name] == nil {
                index[name] = fullPath
            }
            let lower = name.lowercased()
            if index[lower] == nil {
                index[lower] = fullPath
            }
        }

        for lsRPath in lsRFiles {
            guard fm.fileExists(atPath: lsRPath),
                  let content = try? String(contentsOfFile: lsRPath, encoding: .utf8) else {
                continue
            }
            let rootDir = (lsRPath as NSString).deletingLastPathComponent
            var currentDir = rootDir

            content.enumerateLines { line, _ in
                if line.isEmpty || line.hasPrefix("%") {
                    return
                }
                if line.hasSuffix(":") {
                    var rel = String(line.dropLast())
                    if rel == "." || rel == "./" {
                        currentDir = rootDir
                    } else {
                        if rel.hasPrefix("./") {
                            rel = String(rel.dropFirst(2))
                        }
                        currentDir = (rootDir as NSString).appendingPathComponent(rel)
                    }
                    return
                }
                let ext = (line as NSString).pathExtension.lowercased()
                guard isIndexedExtension(ext) else {
                    return
                }
                let fullPath = (currentDir as NSString).appendingPathComponent(line)
                recordFile(name: line, fullPath: fullPath)
            }
        }

        for treeRoot in fontTreeRoots {
            guard fm.fileExists(atPath: treeRoot),
                  let enumerator = fm.enumerator(atPath: treeRoot) else {
                continue
            }
            while let relPath = enumerator.nextObject() as? String {
                let ext = (relPath as NSString).pathExtension.lowercased()
                guard isIndexedExtension(ext) else {
                    continue
                }
                let fileName = (relPath as NSString).lastPathComponent
                let fullPath = (treeRoot as NSString).appendingPathComponent(relPath)
                recordFile(name: fileName, fullPath: fullPath)
            }
        }

        lock.lock()
        if lsRIndexCache == nil {
            lsRIndexCache = index
        }
        let result = lsRIndexCache ?? index
        lock.unlock()
        return result
    }
}
