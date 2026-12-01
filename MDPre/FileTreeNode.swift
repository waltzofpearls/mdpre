//
//  FileTreeNode.swift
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

import Foundation

/// A folder or a file in the sidebar of a folder window.
nonisolated final class FileTreeNode {
    let url: URL
    /// The folders and files inside a folder. Nil for a file.
    let children: [FileTreeNode]?

    var name: String { url.lastPathComponent }

    /// The folder with the given files below it, each in the folder it sits in on disk.
    /// Folders come first, then files, both by name, the way Xcode orders them.
    init(folder: URL, files: [URL]) {
        let depth = folder.pathComponents.count
        var filesBySubfolder: [String: [URL]] = [:]
        var fileNodes: [FileTreeNode] = []
        for file in files {
            let pathBelowFolder = file.pathComponents.dropFirst(depth)
            if pathBelowFolder.count > 1, let subfolder = pathBelowFolder.first {
                filesBySubfolder[subfolder, default: []].append(file)
            } else {
                fileNodes.append(FileTreeNode(file: file))
            }
        }
        let folderNodes = filesBySubfolder.map { subfolder, files in
            FileTreeNode(folder: folder.appendingPathComponent(subfolder), files: files)
        }
        url = folder
        children = folderNodes.sorted(by: Self.isOrderedByName) + fileNodes.sorted(by: Self.isOrderedByName)
    }

    private init(file: URL) {
        url = file
        children = nil
    }

    /// The folder or file at the URL, in this folder or below it.
    func node(at url: URL) -> FileTreeNode? {
        if self.url == url { return self }
        for child in children ?? [] {
            if let node = child.node(at: url) { return node }
        }
        return nil
    }

    /// Compares names without the extension first, so `notes.md` comes before `notes-old.md`.
    private static func isOrderedByName(_ a: FileTreeNode, _ b: FileTreeNode) -> Bool {
        let nameA = a.url.deletingPathExtension().lastPathComponent
        let nameB = b.url.deletingPathExtension().lastPathComponent
        let order = nameA.localizedStandardCompare(nameB)
        if order != .orderedSame { return order == .orderedAscending }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}
