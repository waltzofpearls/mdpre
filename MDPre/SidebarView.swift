//
//  SidebarView.swift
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

import SwiftUI

/// The sidebar of a folder window: the folder's files as a tree.
/// It is AppKit's outline view because the tree SwiftUI builds from disclosure groups
/// stops opening and closing folders a few hundred rows down.
struct SidebarView: NSViewRepresentable {
    let viewModel: FolderViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        let outlineView = NSOutlineView()
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.headerView = nil
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.dataSource = context.coordinator
        outlineView.delegate = context.coordinator
        context.coordinator.outlineView = outlineView

        let scrollView = NSScrollView()
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.show(viewModel.fileTree, selectedFile: viewModel.selectedFile)
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private let viewModel: FolderViewModel
        weak var outlineView: NSOutlineView?
        private var tree: FileTreeNode?
        /// The file whose row was last highlighted, by a click or by `show`.
        private var highlightedFile: URL?
        /// The folders the user closed. Every other folder is open.
        private var closedFolders: Set<URL> = []
        /// The folder the user is closing, while the outline view closes the folders in it too.
        private var folderBeingClosed: FileTreeNode?

        init(viewModel: FolderViewModel) {
            self.viewModel = viewModel
        }

        /// Shows the tree. Highlights the selected file and scrolls to it when it changed.
        func show(_ newTree: FileTreeNode, selectedFile: URL?) {
            guard let outlineView else { return }
            if newTree !== tree {
                let highlighted = (outlineView.item(atRow: outlineView.selectedRow) as? FileTreeNode)?.url
                tree = newTree
                outlineView.reloadData()
                open(newTree)
                highlight(highlighted.flatMap { newTree.node(at: $0) })
            }
            if selectedFile != highlightedFile {
                highlightedFile = selectedFile
                highlight(selectedFile.flatMap { newTree.node(at: $0) })
                outlineView.scrollRowToVisible(outlineView.selectedRow)
            }
        }

        /// Highlights the row, or no row when it is nil or inside a closed folder.
        private func highlight(_ node: FileTreeNode?) {
            guard let outlineView else { return }
            let row = node.map { outlineView.row(forItem: $0) } ?? -1
            outlineView.selectRowIndexes(row < 0 ? [] : [row], byExtendingSelection: false)
        }

        /// Opens the folder unless the user closed it. `outlineViewItemDidExpand` opens the folders in it.
        private func open(_ node: FileTreeNode) {
            guard node.children != nil, !closedFolders.contains(node.url) else { return }
            outlineView?.expandItem(node)
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? FileTreeNode else { return tree == nil ? 0 : 1 }
            return node.children?.count ?? 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? FileTreeNode else { return tree as Any }
            return node.children?[index] as Any
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? FileTreeNode)?.children?.isEmpty == false
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? FileTreeNode else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("row")
            let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
                ?? Self.makeCell(identifier: identifier)
            cell.textField?.stringValue = node.name
            cell.imageView?.image = NSImage(
                systemSymbolName: node.children == nil ? "doc" : "folder",
                accessibilityDescription: nil
            )
            return cell
        }

        private static func makeCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let imageView = NSImageView()
            let textField = NSTextField(labelWithString: "")
            textField.lineBreakMode = .byTruncatingTail
            let cell = NSTableCellView()
            cell.identifier = identifier
            cell.imageView = imageView
            cell.textField = textField
            for view in [imageView, textField] {
                view.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(view)
            }
            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 20),
                textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 5),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard let outlineView,
                  let node = outlineView.item(atRow: outlineView.selectedRow) as? FileTreeNode,
                  node.children == nil, node.url != highlightedFile else { return }
            highlightedFile = node.url
            viewModel.selectedFile = node.url
        }

        func outlineViewItemWillCollapse(_ notification: Notification) {
            guard folderBeingClosed == nil, let node = notification.userInfo?["NSObject"] as? FileTreeNode else { return }
            folderBeingClosed = node
            closedFolders.insert(node.url)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard notification.userInfo?["NSObject"] as? FileTreeNode === folderBeingClosed else { return }
            folderBeingClosed = nil
            // Closing the folder took the highlight off a row in it.
            if outlineView?.selectedRow == -1 {
                highlight(highlightedFile.flatMap { tree?.node(at: $0) })
            }
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard let node = notification.userInfo?["NSObject"] as? FileTreeNode else { return }
            closedFolders.remove(node.url)
            node.children?.forEach(open)
            // Opening the folder shows the selected file again, so its highlight comes back.
            if outlineView?.selectedRow == -1, let file = node.children?.first(where: { $0.url == highlightedFile }) {
                highlight(file)
            }
        }
    }
}
