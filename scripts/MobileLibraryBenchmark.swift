import Foundation

// use the local enumeration fallback and leave snapshot hydration unused
struct CloudSyncManager {
    static let shared = CloudSyncManager()
    func cloudNoteURLs(under root: URL) async -> [URL] { [] }
}

enum RecentNotesSnapshot {
    struct Entry {
        let path: String
        let title: String
        let modifiedDate: Date
        let isPinned: Bool
        let preview: String
    }
}

@main
enum MobileLibraryBenchmark {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 4, let count = Int(arguments[3]), count > 0 else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let root = URL(fileURLWithPath: arguments[2], isDirectory: true)
        if arguments[1] == "prepare" {
            let body = String(repeating: "A sample paragraph with [[links]].\n", count: 30)
            for index in 0..<count {
                let folder = root.appendingPathComponent("folder-\(index / 500)", isDirectory: true)
                if index.isMultiple(of: 500) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                let tag = index.isMultiple(of: 100) ? "needle" : ""
                try Data("# Note \(index) 📝\n\(body)\(tag)".utf8).write(to: folder.appendingPathComponent("\(index).md"), options: .withoutOverwriting)
            }
            return
        }

        let start = ContinuousClock.now
        let notes = await NoteFileStore.notes(in: root, recursive: true)
        precondition(notes.count == count)
        precondition(start.duration(to: .now) < .seconds(15 + count / 500), "library listing exceeded budget")
        print("notes=\(count) list=\(start.duration(to: .now))")
        for query in ["needle", "paragraph", "missing", "needle"] {
            let searchStart = ContinuousClock.now
            let result = await NoteFileStore.search(query: query, in: root)
            let expected = query == "needle" ? (count + 99) / 100 : (query == "missing" ? 0 : count)
            precondition(result.hits.count == expected && result.skippedDownloadingCount == 0)
            var usage = rusage()
            precondition(getrusage(RUSAGE_SELF, &usage) == 0)
            precondition(usage.ru_maxrss < 768 * 1024 * 1024, "peak RSS exceeded budget")
            precondition(searchStart.duration(to: .now) < .seconds(15 + count / 500), "search exceeded budget")
            print("query=\(query) hits=\(expected) search=\(searchStart.duration(to: .now)) peak_rss_bytes=\(usage.ru_maxrss)")
        }
        withExtendedLifetime(notes) {}
    }
}
