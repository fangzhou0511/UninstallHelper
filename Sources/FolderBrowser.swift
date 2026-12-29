import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum BrowseMode: String, CaseIterable {
    case level = "当前目录"
    case all = "所有文件"
    case hidden = "隐藏项目"
}

enum SortKey: String, CaseIterable {
    case size = "大小"
    case allocated = "占用空间"
    case newest = "修改时间 · 从新到旧"
    case oldest = "修改时间 · 从旧到新"
    case name = "名称"
}

struct TypeAmount: Identifiable {
    let kind: FileKind
    var count = 0
    var bytes: Int64 = 0
    var id: FileKind { kind }
}

// A scope is derived entirely from the in-memory scan. Changing levels never
// enumerates the disk again and does not open any files.
struct FolderSlice {
    let index: Int
    let trail: [Int]
    let types: [TypeAmount]
    let descendants: [Int]
    let hiddenFiles: Int
    let advice: String

    static func collect(_ report: FolderReport, index: Int) throws -> FolderSlice {
        let list = report.entries
        guard list.indices.contains(index), list[index].isFolder else { throw Problem("请选择一个文件夹。") }
        let folder = list[index]
        var trail = [index]
        while let parent = list[trail.last!].parent { trail.append(parent) }
        var totals: [FileKind: TypeAmount] = [:]
        var stack = folder.children, descendants: [Int] = []
        var hiddenFiles = 0
        while let id = stack.popLast() {
            if descendants.count % 1024 == 0 { try Task.checkCancellation() }
            let file = list[id]
            descendants.append(id)
            if file.isFolder {
                stack.append(contentsOf: file.children)
            } else {
                if file.hidden { hiddenFiles += 1 }
                var amount = totals[file.kind] ?? TypeAmount(kind: file.kind)
                amount.bytes = min(Int64.max - file.bytes, amount.bytes) + file.bytes
                amount.count += 1
                totals[file.kind] = amount
            }
        }
        let amounts = totals.values.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.kind.rawValue < $1.kind.rawValue
        }
        let advice = FolderAdvice.summary(folder, children: folder.children.map { list[$0] },
                                          counts: totals.mapValues(\.count))
        return FolderSlice(index: index, trail: trail.reversed(), types: amounts, descendants: descendants,
                           hiddenFiles: hiddenFiles, advice: advice)
    }

    func matching(_ report: FolderReport, mode: BrowseMode, sort: SortKey, kind: FileKind?, query: String) throws -> [Int] {
        let list = report.entries
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = mode == .level && kind == nil && search.isEmpty ? list[index].children : descendants
        var ids: [Int] = []
        for (offset, id) in candidates.enumerated() {
            if offset % 1024 == 0 { try Task.checkCancellation() }
            let entry = list[id]
            if mode == .all && entry.isFolder { continue }
            if mode == .hidden && !entry.hidden { continue }
            if let kind, entry.isFolder || entry.kind != kind { continue }
            if !search.isEmpty && !entry.url.lastPathComponent.localizedCaseInsensitiveContains(search) { continue }
            ids.append(id)
        }
        var comparisons = 0
        try ids.sort { a, b in
            comparisons += 1
            if comparisons % 1024 == 0 { try Task.checkCancellation() }
            let x = list[a], y = list[b]
            switch sort {
            case .size: if x.bytes != y.bytes { return x.bytes > y.bytes }
            case .allocated: if x.allocated != y.allocated { return x.allocated > y.allocated }
            case .newest:
                if x.modified != y.modified { return (x.modified ?? .distantPast) > (y.modified ?? .distantPast) }
            case .oldest:
                if x.modified != y.modified { return (x.modified ?? .distantFuture) < (y.modified ?? .distantFuture) }
            case .name: break
            }
            if x.isFolder != y.isFolder { return x.isFolder }
            if sort == .name {
                let comp = x.url.lastPathComponent.localizedStandardCompare(y.url.lastPathComponent)
                if comp != .orderedSame { return comp == .orderedAscending }
            }
            return a < b
        }
        return ids
    }
}

struct FileBreakdown: Sendable {
    var count = 0
    var bytes: Int64 = 0
    var recentlyModified = 0
    var older = 0
    var unknown = 0

    init() {}
    init(_ report: FolderReport, ids: [Int], now: Date = Date()) throws {
        let recent = now.addingTimeInterval(-30 * 86_400)
        let year = now.addingTimeInterval(-365 * 86_400)
        for (offset, id) in ids.enumerated() {
            if offset % 1024 == 0 { try Task.checkCancellation() }
            let item = report.entries[id]
            guard !item.isFolder else { continue }
            count += 1
            bytes += min(Int64.max - bytes, max(0, item.bytes))
            guard let date = item.modified, date <= now else { unknown += 1; continue }
            if date >= recent { recentlyModified += 1 }
            if date < year { older += 1 }
        }
    }
}

@MainActor
final class FolderBrowser: ObservableObject {
    @Published private(set) var report: FolderReport?
    @Published private(set) var slice: FolderSlice?
    @Published private(set) var rows = [Int]()
    @Published private(set) var target: URL?
    @Published private(set) var visited = 0
    @Published private(set) var processing = false
    @Published private(set) var sorting = false
    @Published private(set) var kind: FileKind?
    @Published private(set) var mode = BrowseMode.level
    @Published private(set) var sort = SortKey.size
    @Published private(set) var revision = 0
    @Published private(set) var breakdown = FileBreakdown()
    @Published var query = "" {
        didSet {
            guard !restoring, query != oldValue, report != nil else { return }
            if oldValue.isEmpty {
                var old = cursor
                old.query = ""
                remember(old)
            } else {
                discardForward()
                if query.isEmpty, previous.last?.sameView(as: cursor) == true { previous.removeLast() }
            }
            updateRows(debounce: true)
        }
    }
    @Published var message: String?
    @Published private(set) var document: FolderEntry?
    @Published private(set) var selection = IndexSet()
    @Published private(set) var moving = false
    @Published private(set) var outcome: FolderTrashResult?
    @Published private(set) var failedItems: [String] = []
    @Published var reviewing = false
    @Published var pageSize = 100
    var onMoving: ((Bool) -> Void)?
    private let moveToTrash: @Sendable ([Int], FolderReport) -> FolderTrashResult
    private var documentRows = [Int]()
    private var documentPosition = 0

    init(moveToTrash: @escaping @Sendable ([Int], FolderReport) -> FolderTrashResult = { FolderTrash.move($0, in: $1) }) {
        self.moveToTrash = moveToTrash
    }

    private struct Location: Sendable {
        var components: [String] = []
        var mode: BrowseMode = .level
        var sort: SortKey = .size
        var kind: FileKind?
        var query = ""
        var pageSize = 100

        func scope(in report: FolderReport) -> Int {
            // Entry numbers are valid for one scan only. The current folder or
            // one of its ancestors may have just been moved to the Trash.
            var index = 0
            for component in components {
                guard let child = report.entries[index].children.first(where: {
                    let entry = report.entries[$0]
                    return entry.isFolder && entry.url.lastPathComponent == component
                }) else { break }
                index = child
            }
            return index
        }
    }

    private var location: Location {
        guard let report, let slice else { return Location() }
        return Location(components: slice.trail.dropFirst().map { report.entries[$0].url.lastPathComponent },
                        mode: mode, sort: sort, kind: kind, query: query, pageSize: pageSize)
    }

    // Cursors refer only to the current immutable scan. They never replay
    // selections, filesystem operations or previously granted directory access.
    private struct Cursor {
        var index: Int
        var mode: BrowseMode
        var sort: SortKey
        var kind: FileKind?
        var query: String
        var limit: Int
        func sameView(as other: Self) -> Bool {
            index == other.index && mode == other.mode && kind == other.kind && query == other.query
        }
    }

    private var cursor: Cursor {
        Cursor(index: desiredIndex, mode: mode, sort: sort, kind: kind, query: query, limit: pageSize)
    }
    @Published private var previous = [Cursor]()
    @Published private var following = [Cursor]()
    @Published private(set) var atPicker = false
    private var restoring = false
    private var pickerOrigin = true
    var onBranch: (() -> Void)?

    private func discardForward() {
        following.removeAll()
        onBranch?()
    }
    private func remember(_ value: Cursor) {
        if previous.last?.sameView(as: value) != true { previous.append(value) }
        if previous.count > 100 { previous.removeFirst() }
        discardForward()
    }
    var canGoBack: Bool {
        report != nil && !atPicker && (!previous.isEmpty || desiredIndex != 0 || mode != .level ||
                                        kind != nil || !query.isEmpty || pickerOrigin)
    }
    var canGoForward: Bool { report != nil && (atPicker || !following.isEmpty) }

    var backLabel: String? {
        guard canGoBack, let report else { return nil }
        if let last = previous.last {
            if last.index == desiredIndex { return "返回上一视图" }
            return "返回 " + report.entries[last.index].url.lastPathComponent
        }
        if kind != nil || mode != .level || !query.isEmpty { return "返回当前目录" }
        return desiredIndex == 0 ? "返回选择文件夹" : "返回上一级"
    }

    @discardableResult
    func moveHistory(forward: Bool) -> Bool {
        guard !moving, !reviewing, !processing, document == nil, let report else { return false }
        if forward {
            if atPicker { atPicker = false; return true }
            guard let next = following.popLast() else { return false }
            previous.append(cursor)
            display(next)
        } else {
            guard canGoBack else { return false }
            if let last = previous.popLast() {
                following.append(cursor)
                display(last)
            } else if kind != nil || !query.isEmpty || mode != .level {
                following.append(cursor)
                display(Cursor(index: desiredIndex, mode: .level, sort: sort, query: "", limit: 100))
            } else if let parent = report.entries[desiredIndex].parent {
                following.append(cursor)
                display(Cursor(index: parent, mode: .level, sort: sort, query: "", limit: 100))
            } else { atPicker = true }
        }
        return true
    }

    func up() {
        guard !atPicker, let report, let id = report.entries[desiredIndex].parent else { return }
        enter(id)
    }

    private func display(_ position: Cursor) {
        restoring = true
        desiredIndex = position.index
        mode = position.mode
        sort = position.sort
        query = position.query
        kind = position.kind
        pageSize = position.limit
        restoring = false
        updateRows(limit: position.limit)
    }

    private var scanTask: Task<Void, Never>?
    private var listTask: Task<Void, Never>?
    private var session = UUID()
    private var request = UUID()
    private var desiredIndex = 0
    // Retain only a temporary scope for the currently selected directory.
    private var resource: URL?

    func choose() {
        guard !moving, !reviewing, document == nil else { return }
        let picker = NSOpenPanel()
        picker.title = "选择要分析的文件夹"
        picker.prompt = "分析"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.resolvesAliases = false
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = false
        picker.treatsFilePackagesAsDirectories = true
        picker.canDownloadUbiquitousContents = false
        if picker.runModal() == .OK, let url = picker.url { start(url) }
    }

    func start(_ url: URL, fromPicker: Bool = true) {
        guard !moving, !reviewing, document == nil else { return }
        pickerOrigin = fromPicker
        onBranch?()
        scan(url, at: Location())
    }

    private func scan(_ url: URL, at location: Location) {
        guard !moving, document == nil, !reviewing else { return }
        guard url.isFileURL else { message = "请从访达选择一个文件夹。"; return }
        let acquired = url.startAccessingSecurityScopedResource()
        forget()
        if acquired { resource = url }
        target = url
        mode = location.mode
        sort = location.sort
        kind = location.kind
        query = location.query
        pageSize = location.pageSize
        let ticket = session
        processing = true
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                // Resolve ancestors once, e.g. /tmp, but never dereference the chosen root itself.
                let physical = url.path == "/" ? url : url.deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent(url.lastPathComponent, isDirectory: true)
                let report = try FolderScan.read(physical) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.session == ticket, self.processing else { return }
                        self.visited = progress
                    }
                }
                try Task.checkCancellation()
                let section = try FolderSlice.collect(report, index: location.scope(in: report))
                let sorted = try section.matching(report, mode: location.mode, sort: location.sort, kind: location.kind, query: location.query)
                try Task.checkCancellation()
                let info = try FileBreakdown(report, ids: sorted)
                await self?.finish(report, section, sorted, info, ticket)
            } catch is CancellationError {
            } catch {
                let error = error as NSError
                let description = error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError
                    ? "系统拒绝访问此文件夹。请从访达选择你有权查看的目录。" : error.localizedDescription
                await self?.fail(description, ticket)
            }
        }
    }

    private func fail(_ reason: String, _ ticket: UUID) {
        guard session == ticket else { return }
        let result = outcome.map { "已移到废纸篓 \($0.moved.count) 项，未能移动 \($0.failures.count) 项。\n" } ?? ""
        let detail = failedItems.prefix(4).joined(separator: "\n")
        forget()
        message = result + reason + (detail.isEmpty ? "" : "\n" + detail)
    }

    private func finish(_ report: FolderReport, _ part: FolderSlice, _ ids: [Int], _ info: FileBreakdown, _ ticket: UUID) {
        guard session == ticket else { return }
        self.report = report
        desiredIndex = part.index
        slice = part
        rows = ids
        breakdown = info
        processing = false
        scanTask = nil
        revision += 1
    }

    func forget() {
        guard !moving else { return }
        session = UUID()
        request = UUID()
        desiredIndex = 0
        previous.removeAll()
        following.removeAll()
        atPicker = false
        breakdown = FileBreakdown()
        scanTask?.cancel()
        listTask?.cancel()
        scanTask = nil
        listTask = nil
        closeDocument()
        reviewing = false
        clearSelection()
        dismissOutcome()
        resource?.stopAccessingSecurityScopedResource()
        resource = nil
        report = nil
        slice = nil
        rows = []
        mode = .level
        sort = .size
        kind = nil
        query = ""
        target = nil
        visited = 0
        pageSize = 100
        message = nil
        sorting = false
        processing = false
        revision += 1
    }

    func refresh() {
        if let target, !atPicker { scan(target, at: location) } else { choose() }
    }

    // An FTS preorder assigns a contiguous range to each subtree. Keep only
    // the explicitly selected roots, even in flat search and hidden results.
    private func subtree(_ entry: FolderEntry) -> Range<Int> {
        entry.id..<(entry.id + 1 + (entry.isFolder ? entry.folders + entry.files : 0))
    }

    func covering(_ id: Int) -> Int? {
        guard let report, report.entries.indices.contains(id),
              let prior = selection.integerLessThanOrEqualTo(id),
              subtree(report.entries[prior]).contains(id) else { return nil }
        return prior
    }

    func partiallySelected(_ id: Int) -> Bool {
        guard let report, report.entries.indices.contains(id), report.entries[id].isFolder,
              !selection.contains(id) else { return false }
        return selection.intersects(integersIn: subtree(report.entries[id]))
    }

    var pickedBytes: Int64 {
        guard let report else { return 0 }
        return selection.reduce(0) { total, id in
            let value = report.entries[id].bytes
            return min(Int64.max - value, total) + value
        }
    }

    func setPicked(_ ids: [Int], _ on: Bool) {
        guard !moving, !processing, let report else { return }
        var selected = selection
        for id in ids where id > 0 && report.entries.indices.contains(id) {
            if on {
                if let prior = selected.integerLessThanOrEqualTo(id), subtree(report.entries[prior]).contains(id) {
                    continue
                }
                selected.remove(integersIn: subtree(report.entries[id]))
                selected.insert(id)
            } else {
                selected.remove(id)
            }
        }
        if selected != selection {
            selection = selected
            if failedItems.isEmpty { outcome = nil }
        }
    }

    func clearSelection() {
        guard !moving else { return }
        selection = []
    }

    func dismissOutcome() {
        outcome = nil
        failedItems = []
    }

    func trashSelection() {
        guard !processing, !moving, !sorting, document == nil, !selection.isEmpty,
              let report, let target else { return }
        let ids = Array(selection)
        let previous = location
        let operation = moveToTrash
        reviewing = false
        moving = true
        onMoving?(true)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                operation(ids, report)
            }.value
            let errors = result.failures.keys.sorted().map {
                report.entries[$0].url.path + "\n" + (result.failures[$0] ?? "未能移动")
            }
            moving = false
            scan(target, at: previous)
            outcome = result
            failedItems = errors
            onMoving?(false)
        }
    }

    func enter(_ id: Int) {
        guard document == nil, !moving, !reviewing, let report, report.entries.indices.contains(id), report.entries[id].isFolder else { return }
        changeView(Cursor(index: id, mode: .level, sort: sort, query: "", limit: 100))
    }
    private func changeView(_ position: Cursor) {
        guard document == nil, !moving, !reviewing, report != nil, !atPicker, !cursor.sameView(as: position) else { return }
        remember(cursor)
        display(position)
    }
    func setMode(_ value: BrowseMode) {
        changeView(Cursor(index: desiredIndex, mode: value, sort: sort, query: "", limit: 100))
    }
    func setSort(_ value: SortKey) {
        guard value != sort else { return }
        sort = value
        updateRows()
    }
    func filter(_ value: FileKind) {
        let selected = kind == value ? nil : value
        changeView(Cursor(index: desiredIndex, mode: selected == nil ? .level : .all, sort: sort,
                          kind: selected, query: query, limit: 100))
    }

    private func updateRows(debounce: Bool = false, limit: Int = 100) {
        guard !moving, !reviewing, document == nil, let report, let part = slice else { return }
        listTask?.cancel()
        let token = UUID()
        request = token
        sorting = true
        let options = (mode, sort, kind, query)
        let scope = desiredIndex
        listTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if debounce { try await Task.sleep(nanoseconds: 170_000_000) }
                let section = scope == part.index ? part : try FolderSlice.collect(report, index: scope)
                let indices = try section.matching(report, mode: options.0, sort: options.1, kind: options.2, query: options.3)
                try Task.checkCancellation()
                let info = try FileBreakdown(report, ids: indices)
                await self?.publish(section, indices, info, limit, token)
            } catch is CancellationError {
            } catch {
                await self?.listFailure(error.localizedDescription, token)
            }
        }
    }

    private func listFailure(_ description: String, _ token: UUID) {
        guard request == token else { return }
        sorting = false
        desiredIndex = slice?.index ?? 0
        message = description
    }
    private func publish(_ part: FolderSlice, _ indices: [Int], _ info: FileBreakdown, _ limit: Int, _ token: UUID) {
        guard request == token else { return }
        if slice?.index != part.index { revision += 1 }
        slice = part
        rows = indices
        breakdown = info
        pageSize = limit
        sorting = false
    }

    func reveal(_ entry: FolderEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    private func validateForViewing(_ entry: FolderEntry) -> Bool {
        guard !moving, let report, report.entries.indices.contains(entry.id),
              report.entries[entry.id].url == entry.url else { return false }
        do {
            try FolderTrash.validate(entry.id, in: report)
            return true
        } catch {
            closeDocument()
            message = error.localizedDescription
            return false
        }
    }

    // Opening is separate from previewing. Only launch a default application
    // for document/media formats, never for scripts, apps, links or installers.
    func canOpen(_ entry: FolderEntry) -> Bool {
        let ext = entry.url.pathExtension.lowercased()
        if entry.isFolder { return ["pages", "numbers", "key", "rtfd"].contains(ext) }
        switch entry.kind {
        case .document: return !["webloc", "webarchive"].contains(ext)
        case .audio, .video, .image: return ext != "m3u8"
        default: return false
        }
    }

    func openDocument(_ entry: FolderEntry) {
        guard canOpen(entry), validateForViewing(entry) else { return }
        guard let info = try? metadata(entry.url),
              (entry.isFolder || info.st_mode & 0o111 == 0),
              let properties = try? entry.url.resourceValues(forKeys: [.isAliasFileKey, .isApplicationKey]),
              properties.isAliasFile != true, properties.isApplication != true,
              NSWorkspace.shared.open(entry.url) else {
            closeDocument()
            message = "无法用默认应用打开这个项目。请在访达中确认文件类型和打开方式。"
            return
        }
    }

    func quickLook(_ entry: FolderEntry) {
        guard !entry.isFolder, !sorting, let report, validateForViewing(entry) else { return }
        let files = rows.filter { !report.entries[$0].isFolder }
        guard let position = files.firstIndex(of: entry.id) else { return }
        documentRows = files
        documentPosition = position
        document = entry
    }

    func canStepDocument(_ direction: Int) -> Bool {
        document != nil && (direction == -1 || direction == 1) && documentRows.indices.contains(documentPosition + direction)
    }

    func stepDocument(_ direction: Int) {
        guard let report, canStepDocument(direction) else { return }
        let index = documentPosition + direction
        let next = report.entries[documentRows[index]]
        guard validateForViewing(next) else { return }
        documentPosition = index
        document = next
    }

    func closeDocument() {
        document = nil
        documentRows = []
        documentPosition = 0
    }
}
