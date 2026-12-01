//
//  FolderViewModel.swift
//  MDPre (Markdown Preview)
//
//  Copyright 2026 Rollie Ma (Ruo-Lei Ma) rollie@rollie.dev
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.
//

import AppKit
import CoreServices

@Observable
class FolderViewModel {
    var folderURL: URL
    var files: [URL] = []
    /// The files grouped into their folders, for the sidebar.
    private(set) var fileTree: FileTreeNode
    var selectedFile: URL?
    var selectedFileContent: String = ""
    var showFindBar = false
    var viewMode: ViewMode = .preview
    var isDirty = false
    var dirtyContent: String?
    var dirtyFileURL: URL?
    /// The selected file's text as last read from or written to disk.
    @ObservationIgnored private var lastContentKnownOnDisk = ""

    @ObservationIgnored weak var window: NSWindow?
    private var eventStream: FSEventStreamRef?
    @ObservationIgnored private var fileWatcher: FileWatcher?

    init(folderURL: URL) {
        self.folderURL = folderURL
        fileTree = FileTreeNode(folder: folderURL, files: [])
        loadFiles()
        startMonitoring()
    }

    deinit {
        stopMonitoring()
        fileWatcher?.stopWatching()
    }

    func loadFiles() {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var markdownFiles: [URL] = []
        // The scan names the folder by its real path, which is not `folderURL` when a
        // folder above it is a symlink, as with /tmp.
        var scannedFolderURL = folderURL
        for case let fileURL as URL in enumerator {
            if enumerator.level == 1 {
                scannedFolderURL = fileURL.deletingLastPathComponent()
            }
            if Self.isMarkdown(fileURL), !fileURL.hasDirectoryPath {
                markdownFiles.append(fileURL)
            }
        }
        let sorted = markdownFiles.sorted(by: fileSortOrder)

        // FSEvents fires for any change in the directory tree, including file
        // content saves. Only proceed when files are actually added or removed.
        // FileWatcher handles content updates for the selected file.
        guard sorted != files else { return }

        let previousSelection = selectedFile
        files = sorted
        fileTree = FileTreeNode(folder: scannedFolderURL, files: sorted)

        if selectedFile == nil || !files.contains(where: { $0 == selectedFile }) {
            selectedFile = files.first
        }
        if selectedFile != previousSelection, let selected = selectedFile {
            loadContent(for: selected)
        }
    }

    /// Sort by directory depth (top-level first), then alphabetically by
    /// relative path within the same depth. This groups files by directory
    /// and keeps the ordering stable and predictable.
    private func fileSortOrder(_ a: URL, _ b: URL) -> Bool {
        let relA = relativePath(for: a)
        let relB = relativePath(for: b)
        let depthA = relA.components(separatedBy: "/").count
        let depthB = relB.components(separatedBy: "/").count
        if depthA != depthB { return depthA < depthB }
        return relA.localizedStandardCompare(relB) == .orderedAscending
    }

    private func relativePath(for url: URL) -> String {
        let filePath = url.path
        let base = folderURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        if filePath.hasPrefix(prefix) {
            return String(filePath.dropFirst(prefix.count))
        }
        return url.lastPathComponent
    }

    func loadContent(for url: URL) {
        selectedFileContent = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        lastContentKnownOnDisk = selectedFileContent
        startFileWatching()
    }

    // MARK: - Directory monitoring (FSEvents)

    /// Monitor the entire folder tree for file additions/removals using FSEvents.
    /// The 0.2s latency coalesces rapid events (e.g. atomic saves that
    /// rename-then-create) so loadFiles() sees the final state.
    private func startMonitoring() {
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var context = FSEventStreamContext(
            version: 0, info: selfPtr,
            retain: nil, release: nil, copyDescription: nil
        )
        guard let stream = FSEventStreamCreate(
            nil,
            { _, info, _, _, _, _ in
                guard let info else { return }
                Unmanaged<FolderViewModel>.fromOpaque(info)
                    .takeUnretainedValue()
                    .loadFiles()
            },
            &context,
            [folderURL.path as CFString] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.2,
            UInt32(kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        eventStream = stream
    }

    private func stopMonitoring() {
        guard let stream = eventStream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        eventStream = nil
    }

    // MARK: - File watching (selected file content)

    private func startFileWatching() {
        fileWatcher?.stopWatching()
        fileWatcher = nil
        guard let selectedFile else { return }
        fileWatcher = FileWatcher(url: selectedFile) { [weak self] newContent in
            guard let self, !self.isDirty else { return }
            self.selectedFileContent = newContent
            self.lastContentKnownOnDisk = newContent
        }
    }

    /// Returns false when the edits are still unsaved, because the user cancelled
    /// or the write failed.
    @discardableResult
    func saveDirtyFile() -> Bool {
        guard isDirty, let fileURL = dirtyFileURL else { return true }

        if hasConflict(at: fileURL) {
            switch Self.showConflictAlert(filename: fileURL.lastPathComponent) {
            case .alertFirstButtonReturn:
                break
            case .alertSecondButtonReturn:
                clearDirtyState()
                // When switching files, the newly selected file is loaded by the caller.
                if selectedFile == fileURL { loadContent(for: fileURL) }
                return true
            default:
                return false
            }
        }

        guard let content = dirtyContent else { return true }
        pauseFileWatcher()
        defer {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.resumeFileWatcher()
            }
        }
        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            lastContentKnownOnDisk = content
            clearDirtyState()
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    /// Whether another application changed the file since it was last read or saved.
    private func hasConflict(at fileURL: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
        guard let current = try? String(contentsOf: fileURL, encoding: .utf8) else { return true }
        return current != lastContentKnownOnDisk && current != dirtyContent
    }

    private static func showConflictAlert(filename: String) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = "\(filename) has been changed by another application."
        alert.informativeText = "Click Save Anyway to keep your changes and replace the other version. Click Revert to load the other version and lose your changes."
        alert.addButton(withTitle: "Save Anyway")
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal()
    }

    func clearDirtyState() {
        isDirty = false
        dirtyContent = nil
        dirtyFileURL = nil
        window?.isDocumentEdited = false
    }

    func pauseFileWatcher() {
        fileWatcher?.stopWatching()
    }

    func resumeFileWatcher() {
        startFileWatching()
    }

    func updateWindowTitle() {
        guard let selectedFile else {
            window?.title = folderURL.lastPathComponent
            window?.subtitle = ""
            return
        }
        window?.title = selectedFile.lastPathComponent

        let filePath = selectedFile.deletingLastPathComponent().path
        let folderPath = folderURL.path
        guard filePath != folderPath else {
            window?.subtitle = "./"
            return
        }
        let prefix = folderPath.hasSuffix("/") ? folderPath : folderPath + "/"
        guard filePath.hasPrefix(prefix) else {
            window?.subtitle = "./"
            return
        }
        window?.subtitle = "./" + String(filePath.dropFirst(prefix.count)) + "/"
    }

    static func isMarkdown(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "md" || ext == "markdown" || ext == "mdown" || ext == "mkd"
    }
}
