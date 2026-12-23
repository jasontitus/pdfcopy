import Foundation
import CryptoKit

/// Disposable, device-local derived PDFs. Keys contain no filenames; originals are untouched.
public actor OCRCache {
    public struct Lookup: Sendable {
        public let key: String
        public let epoch: UInt64
        public let entry: Entry?
    }
    public enum Entry: Sendable, Equatable {
        /// The PDF with recognized text added.
        case recognized(Data)
        /// The listed pages are done; the others still need a pass. There is no PDF if
        /// recognition has added nothing so far.
        case partial(Data?, pages: Set<Int>)
        /// Recognition added nothing. No copy of the PDF is kept.
        case unchanged

        var encoded: Data {
            switch self {
            case .recognized(let data): return data
            case .partial(let data, let pages):
                let list = pages.sorted().map(String.init).joined(separator: ",")
                return OCRCache.partialMarker + Data((list + "\n").utf8) + (data ?? Data())
            case .unchanged: return OCRCache.unchangedMarker
            }
        }
        var pdf: Data? {
            switch self {
            case .recognized(let data): return data
            case .partial(let data, _): return data
            case .unchanged: return nil
            }
        }
        /// Nil if an unfinished copy does not say which pages it covers.
        init?(encoded: Data) {
            if encoded == OCRCache.unchangedMarker { self = .unchanged; return }
            guard encoded.starts(with: OCRCache.partialMarker) else { self = .recognized(encoded); return }
            let rest = encoded.dropFirst(OCRCache.partialMarker.count)
            guard let end = rest.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
            let list = String(decoding: rest[..<end], as: UTF8.self).split(separator: ",")
            let pages = list.compactMap { Int($0) }
            guard !pages.isEmpty, pages.count == list.count else { return nil }
            let data = Data(rest[rest.index(after: end)...])
            self = .partial(data.isEmpty ? nil : data, pages: Set(pages))
        }
    }
    private static let unchangedMarker = Data("PDFCopy: nothing to add".utf8)
    private static let partialMarker = Data("PDFCopy: unfinished, pages ".utf8)
    private static let folderPrefix = "Recognized-"
    public static let shared = OCRCache(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PDFCopy/Recognized-v5", isDirectory: true))
    private let directory: URL
    private let maxBytes: Int
    private let maxEntries: Int
    private let lifetime: TimeInterval
    private var epoch: UInt64 = 0
    public init(directory: URL, maxBytes: Int = 256 * 1024 * 1024, maxEntries: Int = 20,
                lifetime: TimeInterval = 30 * 24 * 60 * 60) {
        self.directory = directory; self.maxBytes = maxBytes
        self.maxEntries = maxEntries; self.lifetime = lifetime
    }
    public func lookup(source: Data) -> Lookup {
        let signature = "PDFCopy-OCR-v5-\(ProcessInfo.processInfo.operatingSystemVersionString)".data(using: .utf8)!
        var hasher = SHA256(); hasher.update(data: signature); hasher.update(data: source)
        let key = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let url = directory.appendingPathComponent(key).appendingPathExtension("pdf")
        prune()
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= maxBytes, let data = try? Data(contentsOf: url) else {
            return Lookup(key: key, epoch: epoch, entry: nil)
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return Lookup(key: key, epoch: epoch, entry: Entry(encoded: data))
    }
    public func store(_ entry: Entry, for lookup: Lookup) throws {
        guard lookup.epoch == epoch, (entry.pdf?.count ?? 0) <= maxBytes else { return }
        let data = entry.encoded
        guard data.count <= maxBytes else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        var folder = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let file = directory.appendingPathComponent(lookup.key).appendingPathExtension("pdf")
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        prune()
    }
    public func clear() throws {
        // In-flight work using an earlier lookup may not silently recreate cleared files.
        epoch &+= 1
        // Try every folder before reporting a failure, starting with the current one.
        var failure: Error?
        for folder in [directory] + outdatedFolders() where FileManager.default.fileExists(atPath: folder.path) {
            do { try FileManager.default.removeItem(at: folder) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
    public func size() -> Int { (try? entries().reduce(0) { $0 + $1.size }) ?? 0 }
    private func entries() throws -> [(url: URL, size: Int, date: Date)] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]).filter { $0.pathExtension == "pdf" }.map {
                let values = try $0.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return ($0, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
            }.sorted { $0.date > $1.date }
    }
    /// Enforces the limits. Call at launch as well, so expired copies do not wait for the next lookup.
    public func prune() {
        // Copies saved by an earlier engine version can no longer be found by key.
        for folder in outdatedFolders() { try? FileManager.default.removeItem(at: folder) }
        var total = 0, count = 0
        for entry in (try? entries()) ?? [] {
            if Date().timeIntervalSince(entry.date) > lifetime || count >= maxEntries || total + entry.size > maxBytes {
                // One undeletable file must not keep the rest from expiring.
                try? FileManager.default.removeItem(at: entry.url)
            } else { total += entry.size; count += 1 }
        }
    }
    private func outdatedFolders() -> [URL] {
        guard directory.lastPathComponent.hasPrefix(Self.folderPrefix) else { return [] }
        let siblings = try? FileManager.default.contentsOfDirectory(at: directory.deletingLastPathComponent(),
                                                                    includingPropertiesForKeys: nil)
        return (siblings ?? []).filter {
            $0.lastPathComponent.hasPrefix(Self.folderPrefix) && $0.lastPathComponent != directory.lastPathComponent
        }
    }
}
