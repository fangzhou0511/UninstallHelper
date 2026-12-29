import Foundation

// No UI or live system data. Even links and missing paths stay inside our own test directory.
private let fm = FileManager.default
private struct TestError: Error, CustomStringConvertible {
    var description: String
    init(_ text: String) { description = text }
}

private func expect(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
    if try !value() { throw TestError("Assertion at FolderBrowserTests.swift:\(line)") }
}

private struct Fixture {
    let base: URL
    var root: URL { url("sample") }

    // Keep each mutating test independent, even after a failed assertion.
    func isolated() throws -> Fixture {
        try Fixture(base: url("Isolated-" + UUID().uuidString))
    }

    func url(_ key: String) -> URL {
        precondition(!key.contains("..") && !key.hasPrefix("/"))
        return base.appendingPathComponent(key)
    }
    func file(_ name: String, _ bytes: Int, timestamp: Int = 0) throws {
        let path = url(name)
        try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: bytes).write(to: path, options: .withoutOverwriting)
        let modified = Date(timeIntervalSince1970: 1_600_000_000 + Double(timestamp))
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: path.path)
    }
    init(base: URL) throws {
        self.base = base
        try file("sample/readme.txt", 10, timestamp: 1)
        try file("sample/.history.txt", 5, timestamp: 2)
        try file("sample/Photos/frame10.JPG", 25, timestamp: 3)
        try file("sample/Photos/frame2.JPG", 45, timestamp: 4)
        try file("sample/Photos/旅行/湖泊.heic", 30, timestamp: 5)
        try file("sample/Photos/旅行/report.pdf", 8, timestamp: 6)
        try file("sample/.cache/nested/value", 50, timestamp: 7)
        try file("sample/Media/track.mp3", 12, timestamp: 8)
        try fm.createDirectory(at: url("sample/Empty"), withIntermediateDirectories: true)
        try file("outside/unrelated.txt", 120)
        try fm.createSymbolicLink(at: url("sample/link"), withDestinationURL: url("outside"))
        try fm.createSymbolicLink(at: url("sample/Photos/loop"), withDestinationURL: root)
        try file("last/final.txt", 32)
    }
}

private extension FolderReport {
    func index(_ name: String) throws -> Int {
        guard let entry = entries.first(where: { $0.url.lastPathComponent == name }) else {
            throw TestError("Missing sample: " + name)
        }
        return entry.id
    }
    func names(_ ids: [Int]) -> [String] {
        ids.map { entries[$0].url.lastPathComponent }
    }
}

private extension FolderSlice {
    func names(_ report: FolderReport, _ mode: BrowseMode = .level, sort: SortKey = .size,
               kind: FileKind? = nil, query: String = "") throws -> [String] {
        report.names(try matching(report, mode: mode, sort: sort, kind: kind, query: query))
    }
}

@main @MainActor struct FolderBrowserTests {
    static func main() async throws {
        let project = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        try expect(fm.fileExists(atPath: project.appendingPathComponent("Sources/FolderBrowser.swift").path))
        let build = project.appendingPathComponent(".build", isDirectory: true)
        try expect(build.resolvingSymlinksInPath().path == build.path)
        let base = build.appendingPathComponent("BrowserTests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let fixture = try Fixture(base: base)
        let report = try FolderScan.read(fixture.root)
        let groups: [(String, @MainActor () async throws -> Void)] = [
            ("scope, totals and links", { try totals(report) }),
            ("search, hidden items and sorts", { try sorting(report) }),
            ("breadcrumbs and empty folders", { try nested(report) }),
            ("browser navigation, filters and debounce", { try await navigation(fixture) }),
            ("history across filters, folders, search and the chooser", { try await history(fixture) }),
            ("modification age, filter totals and oldest first", { try activity(report) }),
            ("cancellation and rapid restarts", { try await sessions(fixture) }),
            ("invalid root and recovery", { try await recovery(fixture) }),
            ("rapid navigation and sorting", { try await navigationRace(fixture) }),
            ("selection, ancestors and duplicate IDs", { try await selection(fixture) }),
            ("filtered selection across levels and rescan", { try await rescan(fixture.isolated()) }),
            ("simulated move preserves folder and filters", { try await filteredMove(fixture.isolated()) }),
            ("simulated folder move returns to nearest surviving ancestor", { try await ancestorMove(fixture.isolated()) }),
            ("document stepping, selection, path validation and exit", { try await documentPreview(fixture.isolated()) }),
            ("partial move reports failures and refreshes totals", { try await partialMove(fixture.isolated()) })
        ]
        var failures = 0
        for (name, run) in groups {
            do {
                try await run()
                print("PASS", name)
            } catch {
                failures += 1
                print("FAIL", name, error)
            }
        }
        if failures > 0 { exit(1) }
    }

    private static func totals(_ r: FolderReport) throws {
        let root = try FolderSlice.collect(r, index: 0)
        try expect(root.index == 0 && root.trail == [0])
        try expect(Set(root.descendants) == Set(r.entries.indices.dropFirst()))
        try expect(root.descendants.count == r.entries.count - 1)
        try expect(root.types.map(\.kind) == [.image, .cache, .document, .audio])
        try expect(root.types.map(\.count) == [3, 1, 3, 1])
        try expect(root.types.map(\.bytes) == [100, 50, 23, 12])
        try expect(root.types.reduce(0) { $0 + $1.bytes } == r.entries[0].bytes)
        try expect(root.types.reduce(0) { $0 + $1.count } == r.entries[0].files)
        try expect(root.hiddenFiles == 2 && r.entries[0].skipped == 2)
        try expect(root.names(r) == ["Photos", ".cache", "Media", "readme.txt", ".history.txt", "Empty"])
        try expect(root.names(r, .all).count == 8)
        try expect(root.names(r, query: "unrelated").isEmpty)
        try expect(root.names(r, query: "loop").isEmpty)
        try expect(!root.advice.isEmpty)
    }

    private static func sorting(_ r: FolderReport) throws {
        let root = try FolderSlice.collect(r, index: 0)
        try expect(Set(root.names(r, .hidden)) == [".cache", "nested", "value", ".history.txt"])
        try expect(root.names(r, .hidden, kind: .document) == [".history.txt"])
        try expect(root.names(r, .level, kind: .image) == ["frame2.JPG", "湖泊.heic", "frame10.JPG"])
        try expect(root.names(r, .all, sort: .name, query: "  FRamE\n") == ["frame2.JPG", "frame10.JPG"])
        try expect(root.names(r, .level, query: "湖泊") == ["湖泊.heic"])
        try expect(root.names(r, .level, query: "旅行") == ["旅行"])
        try expect(root.names(r, .all, query: "旅行").isEmpty)
        try expect(root.names(r, .all, kind: .audio, query: "pdf").isEmpty)
        try expect(root.names(r, query: "  ") == root.names(r))
        try expect(root.names(r, .all, sort: .newest) ==
            ["track.mp3", "value", "report.pdf", "湖泊.heic", "frame2.JPG", "frame10.JPG", ".history.txt", "readme.txt"])
        let byName = try root.matching(r, mode: .level, sort: .name, kind: nil, query: "")
        try expect(byName.prefix(4).allSatisfy { r.entries[$0].isFolder })
        try expect(byName.suffix(2).allSatisfy { !r.entries[$0].isFolder })
        // Deterministic allocated-size ordering even when tiny files each use one block.
        var custom = r.entries
        custom[try r.index("track.mp3")].allocated = 2_000_000
        custom[try r.index("readme.txt")].allocated = 1_000_000
        let copy = FolderReport(entries: custom, issues: r.issues)
        try expect(Array(root.names(copy, .all, sort: .allocated).prefix(2)) == ["track.mp3", "readme.txt"])
    }

    private static func nested(_ r: FolderReport) throws {
        let photos = try r.index("Photos"), trip = try r.index("旅行")
        let focus = try FolderSlice.collect(r, index: trip)
        try expect(focus.trail == [0, photos, trip])
        try expect(focus.names(r) == ["湖泊.heic", "report.pdf"])
        try expect(focus.names(r, kind: .image) == ["湖泊.heic"])
        try expect(focus.names(r, query: "frame").isEmpty)
        let up = try FolderSlice.collect(r, index: focus.trail[1])
        try expect(up.trail == [0, photos] && up.types.map(\.bytes) == [100, 8])
        try expect(up.names(r, .all).count == 4 && up.hiddenFiles == 0)
        let empty = try FolderSlice.collect(r, index: r.index("Empty"))
        try expect(empty.types.isEmpty && empty.descendants.isEmpty && !empty.advice.isEmpty)
        for mode in BrowseMode.allCases { try expect(empty.names(r, mode).isEmpty) }
        for invalid in [-1, r.entries.count, try r.index("readme.txt")] {
            do { _ = try FolderSlice.collect(r, index: invalid) }
            catch { continue }
            throw TestError("Invalid folder ID accepted")
        }
    }

    private static func wait(_ b: FolderBrowser) async throws {
        let end = ContinuousClock.now + .seconds(6)
        while b.processing || b.sorting || b.moving {
            guard ContinuousClock.now < end else { throw TestError("Browser timed out") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private static func navigation(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        b.start(f.root)
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        try expect(b.message == nil && b.slice?.index == 0 && b.rows.count == 6)
        b.enter(try r.index("Photos"))
        try await wait(b)
        try expect(r.names(b.rows) == ["frame2.JPG", "旅行", "frame10.JPG"])
        b.filter(.image)
        try await wait(b)
        try expect(b.mode == .all && b.kind == .image && b.rows.count == 3)
        b.query = "湖泊"
        b.query = "frame"
        b.query = "10"
        try await wait(b)
        try expect(r.names(b.rows) == ["frame10.JPG"])
        b.enter(try r.index("旅行"))
        try await wait(b)
        try expect(b.query.isEmpty && b.kind == nil && b.mode == .level)
        try expect(b.slice?.trail.count == 3 && b.rows.count == 2)
        b.enter(0)
        try await wait(b)
        b.setMode(.hidden)
        b.setSort(.name)
        try await wait(b)
        try expect(b.rows.count == 4 && b.rows.allSatisfy { r.entries[$0].hidden })
        b.enter(try r.index("readme.txt"))
        try expect(b.slice?.index == 0)
        b.enter(try r.index("Empty"))
        try await wait(b)
        try expect(b.rows.isEmpty && b.slice?.types.isEmpty == true)
    }

    private static func history(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        b.start(f.root, fromPicker: false)
        try await wait(b)
        guard let r = b.report else { throw TestError("No report") }
        let photos = try r.index("Photos"), trip = try r.index("旅行")
        try expect(!b.canGoBack && !b.canGoForward)
        b.setMode(.all)
        try await wait(b)
        b.filter(.image)
        try await wait(b)
        b.query = "f"
        b.query = "frame"
        try await wait(b)
        b.setPicked([try r.index("frame2.JPG")], true)
        b.pageSize = 300
        b.enter(trip)
        try await wait(b)
        try expect(b.canGoBack && b.query == "" && b.kind == nil && b.slice?.index == trip)
        try expect(b.moveHistory(forward:false))
        try await wait(b)
        try expect(b.query == "frame" && b.kind == .image && b.slice?.index == 0 && b.pageSize == 300)
        try expect(b.moveHistory(forward:true))
        try await wait(b)
        try expect(b.slice?.index == trip && b.selection.count == 1)
        b.up()
        try await wait(b)
        try expect(b.slice?.index == photos)
        try expect(b.moveHistory(forward:false))
        try await wait(b)
        b.setMode(.hidden)
        try await wait(b)
        try expect(!b.canGoForward && !b.moveHistory(forward:true))
        b.reviewing = true
        try expect(!b.moveHistory(forward:false))
        b.reviewing = false
        b.start(f.root)
        try await wait(b)
        try expect(b.canGoBack && b.selection.isEmpty)
        try expect(b.moveHistory(forward:false) && b.atPicker && b.canGoForward)
        try expect(b.moveHistory(forward:true) && !b.atPicker && b.rows.count == 6)
        b.enter(photos)
        try await wait(b)
        b.refresh()
        try await wait(b)
        try expect(!b.canGoForward && b.moveHistory(forward:false))
        try await wait(b)
        try expect(b.slice?.index == 0)
        b.forget()
        try expect(!b.canGoBack && !b.canGoForward && !b.atPicker)
    }

    private static func activity(_ r: FolderReport) throws {
        let section = try FolderSlice.collect(r, index:0)
        let images = try section.matching(r, mode:.all, sort:.oldest, kind:.image, query:"")
        try expect(r.names(images) == ["frame10.JPG","frame2.JPG","湖泊.heic"])
        let time = Date(timeIntervalSince1970: 1_600_000_005)
        let result = try FileBreakdown(r, ids: images, now: time)
        try expect(result.bytes == 100 && result.count == 3 && result.recentlyModified == 3)
        let later = try FileBreakdown(r, ids: images, now: time.addingTimeInterval(366*86400))
        try expect(later.older == 3 && later.recentlyModified == 0)
        let level = try FileBreakdown(r, ids:r.entries[0].children, now: time)
        try expect(level.count == 2 && level.bytes == 15)
        let future = try FileBreakdown(r, ids:images, now:.distantPast)
        try expect(future.unknown == 3 && future.recentlyModified == 0)
    }

    private static func sessions(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        b.start(f.root)
        b.forget()
        try await Task.sleep(nanoseconds: 50_000_000)
        try expect(b.report == nil && b.target == nil && b.rows.isEmpty && b.slice == nil)
        try expect(!b.processing && !b.sorting && b.visited == 0 && b.message == nil)
        for _ in 0..<5 {
            b.start(f.root)
            b.start(f.url("missing"))
        }
        b.start(f.url("last"))
        try await wait(b)
        try await Task.sleep(nanoseconds: 50_000_000)
        try expect(b.report?.entries.first?.url.path == f.url("last").path && b.message == nil)
        try expect(b.report?.names(b.rows) == ["final.txt"])
        b.query = "absent"
        b.start(f.root)
        try await wait(b)
        try await Task.sleep(nanoseconds: 220_000_000)
        try expect(b.target?.path == f.root.path && b.slice?.index == 0)
        try expect(b.query.isEmpty && b.rows.count == 6 && b.message == nil)
        b.setSort(.newest)
        b.pageSize = 300
        b.query = "example"
        b.forget()
        try await Task.sleep(nanoseconds: 220_000_000)
        try expect(b.report == nil && b.rows.isEmpty && b.slice == nil && b.message == nil)
        try expect(!b.sorting && b.query.isEmpty && b.sort == .size && b.pageSize == 100)
    }

    private static func recovery(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        b.start(f.url("sample/link"))
        try await wait(b)
        try expect(b.report == nil && b.target == nil && b.message?.isEmpty == false)
        b.start(f.root)
        try await wait(b)
        try expect(b.message == nil && b.report != nil && b.rows.count == 6)
    }

    private static func navigationRace(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        b.start(f.root)
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        let photos = try r.index("Photos")
        b.enter(photos)
        b.setSort(.name)
        try await wait(b)
        try expect(b.slice?.index == photos)
        try expect(r.names(b.rows) == ["旅行", "frame2.JPG", "frame10.JPG"])
    }

    private static func selection(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        b.start(f.root)
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        let trip = try r.index("旅行"), photos = try r.index("Photos")
        let lake = try r.index("湖泊.heic"), pdf = try r.index("report.pdf")
        let readme = try r.index("readme.txt"), empty = try r.index("Empty")
        try expect(b.selection.isEmpty && b.pickedBytes == 0)
        b.setPicked([-1, 0, r.entries.count], true)
        try expect(b.selection.isEmpty)
        b.setPicked([readme, lake, lake], true)
        try expect(b.selection == IndexSet([readme, lake]) && b.pickedBytes == 40)
        try expect(b.covering(lake) == lake && b.covering(pdf) == nil)
        try expect(b.partiallySelected(trip) && b.partiallySelected(photos))
        try expect(!b.partiallySelected(lake) && !b.partiallySelected(empty))
        b.setPicked([trip], true)
        try expect(b.selection == IndexSet([trip, readme]) && b.pickedBytes == 48)
        try expect(b.covering(trip) == trip && b.covering(lake) == trip && b.covering(pdf) == trip)
        try expect(!b.partiallySelected(trip) && b.partiallySelected(photos))
        b.setPicked([lake, pdf], false)
        try expect(b.selection == IndexSet([trip, readme]))
        // Descendants before and after their parent in one batch should count only once.
        b.setPicked([lake, photos, trip, pdf, photos], true)
        try expect(b.selection == IndexSet([photos, readme]) && b.pickedBytes == 118)
        try expect(b.covering(lake) == photos && !b.partiallySelected(photos))
        b.setPicked([photos], false)
        try expect(b.selection == IndexSet([readme]) && b.covering(lake) == nil)
        try expect(!b.partiallySelected(photos))
        b.setPicked([empty], true)
        try expect(b.selection.count == 2 && b.pickedBytes == 10)
        b.setPicked(Array(b.selection), false)
        try expect(b.selection.isEmpty && b.pickedBytes == 0)
        b.setPicked([readme], true)
        b.forget()
        try expect(b.selection.isEmpty && b.pickedBytes == 0)
    }

    private static func rescan(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        b.start(f.root)
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        let readme = try r.index("readme.txt"), lake = try r.index("湖泊.heic")
        b.setPicked([readme], true)
        b.enter(try r.index("Photos"))
        try await wait(b)
        b.filter(.image)
        b.setSort(.newest)
        b.query = "湖泊"
        try await wait(b)
        try expect(b.rows == [lake] && b.selection == IndexSet([readme]))
        b.setPicked(b.rows, true)
        b.query = "frame"
        b.setSort(.name)
        try await wait(b)
        try expect(r.names(b.rows) == ["frame2.JPG", "frame10.JPG"])
        try expect(b.selection == IndexSet([lake, readme]) && b.pickedBytes == 40)
        b.setPicked(b.rows, true)
        try expect(b.selection.count == 4 && b.pickedBytes == 110)
        b.setPicked(b.rows, false)
        try expect(b.selection == IndexSet([lake, readme]))
        b.enter(try r.index("旅行"))
        try await wait(b)
        try expect(b.covering(lake) == lake && b.pickedBytes == 40)
        try f.file("sample/Photos/旅行/new.pdf", 17)
        try expect(b.target?.path == f.root.path)
        b.refresh()
        try await wait(b)
        guard let fresh = b.report, let scope = b.slice else { throw TestError("Missing rescan") }
        try expect(fresh.names(scope.trail) == ["sample", "Photos", "旅行"])
        try expect(fresh.entries[scope.index].bytes == 55 && fresh.entries[scope.index].files == 3)
        try expect(Set(fresh.names(b.rows)) == ["湖泊.heic", "new.pdf", "report.pdf"])
        try expect(b.selection.isEmpty && b.pickedBytes == 0)
    }

    // This is the only browser factory used for move requests. The injected closure has a
    // fixed allowlist of our own synthetic files. Its destination is a sibling of sample/.
    private static func simulatedBrowser(_ f: Fixture, allow: [String], reject: String? = nil) throws -> FolderBrowser {
        let destination = f.url("moved")
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let root = f.root.path
        let allowed = Set(allow.map { f.url("sample/" + $0).path })
        let denied = reject.map { f.url("sample/" + $0).path }
        return FolderBrowser(moveToTrash: { ids, report in
            var moved: [Int] = [], failures: [Int: String] = [:]
            for id in ids {
                guard report.entries.first?.url.path == root, id > 0, report.entries.indices.contains(id),
                      allowed.contains(report.entries[id].url.path) else {
                    failures[id] = "Unexpected test source"
                    continue
                }
                let source = report.entries[id].url
                if source.path == denied {
                    failures[id] = "模拟移动失败"
                    continue
                }
                do {
                    try fm.moveItem(at: source, to: destination.appendingPathComponent(source.lastPathComponent))
                    moved.append(id)
                } catch {
                    failures[id] = "Fixture move failed"
                }
            }
            return FolderTrashResult(moved: moved, failures: failures)
        })
    }

    private static func documentPreview(_ f: Fixture) async throws {
        let b = FolderBrowser()
        defer { b.forget() }
        let linkedParent = f.url("docs-link")
        try fm.createSymbolicLink(at: linkedParent, withDestinationURL: f.base)
        try f.file("sample/ref.webloc", 3)
        try f.file("sample/build.sh", 7)
        b.start(linkedParent.appendingPathComponent("sample", isDirectory: true))
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        try expect(r.entries[0].url.path == f.root.path)
        let photos = try r.index("Photos")
        let a = try r.index("frame2.JPG"), c = try r.index("frame10.JPG")
        try expect(b.canOpen(r.entries[a]) && b.canOpen(r.entries[try r.index("report.pdf")]))
        try expect(!b.canOpen(r.entries[try r.index("ref.webloc")]))
        try expect(!b.canOpen(r.entries[try r.index("build.sh")]))
        b.enter(photos)
        b.query = "frame"
        try await wait(b)
        try expect(b.rows == [a, c])
        b.quickLook(r.entries[a])
        try expect(b.document?.id == a && b.canStepDocument(1) && !b.canStepDocument(-1))
        b.setPicked([a], true)
        b.stepDocument(1)
        try expect(b.document?.id == c && !b.canStepDocument(1))
        b.setPicked([c], true)
        b.stepDocument(-1)
        try expect(b.document?.id == a && b.selection.count == 2)
        b.closeDocument()
        try expect(!b.canStepDocument(1) && b.document == nil && b.slice?.index == photos)
        try expect(b.selection == IndexSet([a,c]) && b.query == "frame")
        try Data([1,2,3]).write(to: r.entries[c].url)
        b.quickLook(r.entries[c])
        try expect(b.message != nil && b.document == nil)
        b.start(f.url("last"))
        try await wait(b)
        try expect(b.document == nil && b.selection.isEmpty && b.message == nil)
    }

    private static func filteredMove(_ f: Fixture) async throws {
        let b = try simulatedBrowser(f, allow: ["Photos/frame2.JPG"])
        defer { b.forget() }
        b.start(f.root)
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        let id = try r.index("frame2.JPG")
        b.enter(try r.index("Photos"))
        try await wait(b)
        b.filter(.image)
        b.setSort(.newest)
        b.query = "frame"
        try await wait(b)
        try expect(r.names(b.rows) == ["frame2.JPG", "frame10.JPG"])
        b.setPicked([id, id], true)
        b.trashSelection()
        try await wait(b)
        guard let fresh = b.report, let scope = b.slice, let result = b.outcome else { throw TestError("No move result") }
        try expect(result.moved == [id] && result.failures.isEmpty)
        try expect(fm.fileExists(atPath: f.url("moved/frame2.JPG").path))
        try expect(!fm.fileExists(atPath: f.url("sample/Photos/frame2.JPG").path))
        try expect(fresh.names(scope.trail) == ["sample", "Photos"])
        try expect(b.query == "frame" && b.sort == .newest && b.kind == .image && b.mode == .all)
        try expect(fresh.names(b.rows) == ["frame10.JPG"])
        try expect(b.selection.isEmpty && b.pickedBytes == 0)
        try expect(scope.types.map(\.count) == [2, 1] && scope.types.map(\.bytes) == [55, 8])
        try expect(fresh.entries[scope.index].bytes == 63 && fresh.entries[0].bytes == 140)
    }

    private static func ancestorMove(_ f: Fixture) async throws {
        let b = try simulatedBrowser(f, allow: ["Photos/旅行"])
        defer { b.forget() }
        b.start(f.root)
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        let trip = try r.index("旅行"), lake = try r.index("湖泊.heic")
        b.setPicked([lake, trip], true)
        b.enter(trip)
        try await wait(b)
        try expect(b.slice?.index == trip && b.covering(lake) == trip)
        b.trashSelection()
        try await wait(b)
        guard let fresh = b.report, let scope = b.slice, let result = b.outcome else { throw TestError("No move result") }
        try expect(result.moved == [trip] && result.failures.isEmpty)
        try expect(fm.fileExists(atPath: f.url("moved/旅行/湖泊.heic").path))
        try expect(fm.fileExists(atPath: f.url("moved/旅行/report.pdf").path))
        try expect(fresh.names(scope.trail) == ["sample", "Photos"])
        try expect(Set(fresh.names(b.rows)) == ["frame2.JPG", "frame10.JPG"])
        try expect(fresh.entries[scope.index].bytes == 70 && fresh.entries[0].bytes == 147)
        try expect(b.selection.isEmpty && b.pickedBytes == 0)
    }

    private static func partialMove(_ f: Fixture) async throws {
        let b = try simulatedBrowser(f, allow: ["readme.txt", "Photos/旅行/report.pdf"], reject: "Photos/旅行/report.pdf")
        defer { b.forget() }
        b.start(f.root)
        try await wait(b)
        guard let r = b.report else { throw TestError("No scan report") }
        let success = try r.index("readme.txt"), failed = try r.index("report.pdf")
        b.filter(.document)
        b.setSort(.newest)
        try await wait(b)
        b.setPicked([success, failed], true)
        b.trashSelection()
        try await wait(b)
        guard let fresh = b.report, let scope = b.slice, let result = b.outcome else { throw TestError("Missing partial result") }
        try expect(result.moved == [success] && result.failures == [failed: "模拟移动失败"])
        try expect(fm.fileExists(atPath: f.url("moved/readme.txt").path))
        try expect(fm.fileExists(atPath: f.url("sample/Photos/旅行/report.pdf").path))
        try expect(fm.fileExists(atPath: f.url("outside/unrelated.txt").path))
        try expect(scope.index == 0 && b.kind == .document && b.sort == .newest)
        try expect(fresh.names(b.rows) == ["report.pdf", ".history.txt"])
        let documents = scope.types.first { $0.kind == .document }
        try expect(documents?.count == 2 && documents?.bytes == 13)
        try expect(fresh.entries[0].bytes == 175 && fresh.entries[0].files == 7)
    }
}
