import XCTest
@testable import PDFCopyCore

final class OCRCacheTests: XCTestCase {
    func testContentKeyRoundTripAndClearRejectsInflightWrites() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = OCRCache(directory: folder)
        let source = Data("source PDF contents".utf8), output = Data("recognized PDF contents".utf8)
        let first = await cache.lookup(source: source)
        XCTAssertNil(first.entry)
        try await cache.store(.recognized(output), for: first)
        let hit = await cache.lookup(source: source)
        XCTAssertEqual(hit.entry, .recognized(output))
        let changed = await cache.lookup(source: Data("changed PDF contents".utf8))
        XCTAssertNotEqual(hit.key, changed.key); XCTAssertNil(changed.entry)
        let file = folder.appendingPathComponent(first.key).appendingPathExtension("pdf")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        try await cache.clear()
        try await cache.store(.recognized(output), for: hit)
        let cleared = await cache.lookup(source: source)
        XCTAssertNil(cleared.entry, "A queued write must not recreate explicitly cleared data")
    }
    func testBudgetAndExpiration() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = OCRCache(directory: folder, maxBytes: 10, maxEntries: 2, lifetime: 60)
        let a = await cache.lookup(source: Data("a".utf8))
        try await cache.store(.recognized(Data(repeating: 1, count: 6)), for: a)
        let b = await cache.lookup(source: Data("b".utf8))
        try await cache.store(.recognized(Data(repeating: 2, count: 6)), for: b)
        let size = await cache.size(); XCTAssertLessThanOrEqual(size, 10)
        let file = folder.appendingPathComponent(b.key).appendingPathExtension("pdf")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: file.path)
        let expired = await cache.lookup(source: Data("b".utf8)); XCTAssertNil(expired.entry)
        try await cache.store(.recognized(Data(repeating: 0, count: 20)), for: b)
        let oversize = await cache.lookup(source: Data("b".utf8)); XCTAssertNil(oversize.entry)
    }
    func testUnfinishedCopyRemembersItsPages() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = OCRCache(directory: folder), source = Data("source".utf8)
        let output = Data("%PDF-1.4\nline, 1,2\n%%EOF".utf8)
        let lookup = await cache.lookup(source: source)
        try await cache.store(.partial(output, pages: [12, 0, 3]), for: lookup)
        let unfinished = await cache.lookup(source: source)
        XCTAssertEqual(unfinished.entry, .partial(output, pages: [0, 3, 12]))
        try await cache.store(.partial(nil, pages: [4]), for: lookup)
        let nothingAdded = await cache.lookup(source: source)
        XCTAssertEqual(nothingAdded.entry, .partial(nil, pages: [4]))
        try await cache.store(.recognized(output), for: lookup)
        let finished = await cache.lookup(source: source)
        XCTAssertEqual(finished.entry, .recognized(output))
        for damaged in ["PDFCopy: unfinished, pages 1,2", "PDFCopy: unfinished, pages \n%PDF", "PDFCopy: unfinished, pages 1,x\n%PDF"] {
            try Data(damaged.utf8).write(to: folder.appendingPathComponent(lookup.key).appendingPathExtension("pdf"))
            let entry = await cache.lookup(source: source).entry
            XCTAssertNil(entry, damaged)
        }
    }
    func testUnchangedDocumentIsRememberedWithoutACopy() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = OCRCache(directory: folder)
        let source = Data(repeating: 7, count: 100_000)
        try await cache.store(.unchanged, for: cache.lookup(source: source))
        let hit = await cache.lookup(source: source)
        XCTAssertEqual(hit.entry, .unchanged)
        let size = await cache.size()
        XCTAssertLessThan(size, 100, "No copy of an unchanged PDF should be stored")
    }
    func testCopiesFromEarlierVersionsAreDeleted() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let old = parent.appendingPathComponent("Recognized-v3"), unrelated = parent.appendingPathComponent("Other")
        for folder in [old, unrelated] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("private".utf8).write(to: folder.appendingPathComponent("a.pdf"))
        }
        let cache = OCRCache(directory: parent.appendingPathComponent("Recognized-v5"))
        try await cache.store(.recognized(Data("kept".utf8)), for: cache.lookup(source: Data("a".utf8)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "Unreachable copies must not linger")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        let kept = await cache.lookup(source: Data("a".utf8))
        XCTAssertEqual(kept.entry, .recognized(Data("kept".utf8)))
    }
}
