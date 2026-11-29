//
//  ContentView.swift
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
import SwiftUI
import WebKit

struct ContentView: View {
    @Binding var document: MDPreDocument
    var fileURL: URL?
    @State private var exportHandler: ExportHandler?
    @State private var renderID = 0
    @State private var hasCheckedAccess = false
    @State private var displayText = ""
    /// The last text known to be on disk. Differs from the document when there are unsaved edits.
    @State private var lastTextKnownOnDisk = ""
    @State private var fileWatcher: FileWatcher?
    @State private var showFindBar = false
    @State private var viewMode: ViewMode = .preview
    @AppStorage("themeMode") private var themeMode: ThemeMode = .system
    @State private var scrollPercent: Double = 0
    @State private var stats: DocumentStats = .empty
    @State private var editorWebView: WKWebView?
    @State private var speech = SpeechController.shared

    var body: some View {
        VStack(spacing: 0) {
            if speech.isSpeaking {
                SpeechBar()
            }
            if showFindBar {
                FindBar(isVisible: $showFindBar, viewMode: viewMode)
            }
            switch viewMode {
            case .preview:
                markdownPreview
            case .edit:
                editorWithToolbar
            case .split:
                HSplitView {
                    editorWithToolbar
                    .frame(minWidth: 200)
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor))
                            .frame(width: 1)
                    }
                    markdownPreview
                        .frame(minWidth: 200)
                }
            }
            StatusBarView(stats: stats)
        }
        .frame(minWidth: 700, idealWidth: 980, minHeight: 500, idealHeight: 700)
        .onAppear {
            displayText = document.text
            lastTextKnownOnDisk = document.text
            exportHandler = ExportHandler(markdown: displayText)
            checkFolderAccessIfNeeded()
            startFileWatcher()
            stats = DocumentStats.compute(from: displayText)
            if fileURL == nil {
                viewMode = .edit
            }
        }
        .onDisappear {
            fileWatcher?.stopWatching()
            fileWatcher = nil
            SpeechController.shared.stop()
        }
        .onChange(of: document.text) { _, newValue in
            displayText = newValue
        }
        .onChange(of: displayText) { _, newValue in
            exportHandler?.markdown = newValue
            checkFolderAccessIfNeeded()
            stats = DocumentStats.compute(from: newValue)
        }
        .onChange(of: viewMode) { _, _ in
            showFindBar = false
            // Speech reads the rendered preview, which edit and split replace.
            SpeechController.shared.stop()
        }
        .focusedSceneValue(\.exportHandler, exportHandler)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                ViewModeToolbarButton(viewMode: $viewMode)
            }
            ToolbarItem(placement: .automatic) {
                TableOfContentsToolbarButton()
                    .disabled(viewMode != .preview)
            }
            ToolbarItem(placement: .automatic) {
                SpeechToolbarButton()
                    .disabled(viewMode != .preview)
            }
            ToolbarItem(placement: .automatic) {
                ThemeToolbarButton(themeMode: $themeMode)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleFindBar)) { _ in
            showFindBar.toggle()
        }
    }

    private var editorWithToolbar: some View {
        VStack(spacing: 0) {
            EditorToolbar(webView: editorWebView)
            Divider()
            editorView
        }
    }

    private var editorView: some View {
        EditorWebView(
            markdown: displayText,
            themeMode: themeMode,
            initialScrollPercent: scrollPercent,
            onContentChange: { content in
                displayText = content
                document.text = content
            },
            onScrollSync: { percent in
                scrollPercent = percent
                if viewMode == .split {
                    syncScroll(percent: percent, fromSource: true)
                }
            },
            onWebViewReady: { wv in
                editorWebView = wv
            },
            onToggleFind: {
                showFindBar.toggle()
            }
        )
    }

    private var markdownPreview: some View {
        MarkdownWebView(
            markdown: displayText,
            sourceFileURL: fileURL,
            exportHandler: exportHandler,
            themeMode: themeMode,
            onNavigateToFile: { url in
                NSDocumentController.shared.openDocument(
                    withContentsOf: url, display: true
                ) { _, _, _ in }
            },
            initialScrollPercent: scrollPercent,
            onScrollSync: { percent in
                scrollPercent = percent
                if viewMode == .split {
                    syncScroll(percent: percent, fromSource: false)
                }
            }
        )
        .id(renderID)
    }

    private func syncScroll(percent: Double, fromSource: Bool) {
        guard let window = NSApp.keyWindow,
              let contentView = window.contentView else { return }
        let webViews = findAllWebViews(in: contentView)
        guard webViews.count >= 2 else { return }
        // Source is first in the HSplitView, preview is second
        let targetWebView = fromSource ? webViews[1] : webViews[0]
        targetWebView.evaluateJavaScript("scrollToPercent(\(percent))")
    }

    private func findAllWebViews(in view: NSView) -> [WKWebView] {
        var results: [WKWebView] = []
        if let wv = view as? WKWebView { results.append(wv) }
        for subview in view.subviews {
            results.append(contentsOf: findAllWebViews(in: subview))
        }
        return results
    }

    private func checkFolderAccessIfNeeded() {
        guard !hasCheckedAccess else { return }
        guard let fileURL else { return }
        guard !displayText.isEmpty else { return }
        guard Self.hasLocalImages(in: displayText) else {
            hasCheckedAccess = true
            return
        }

        hasCheckedAccess = true
        let directory = fileURL.deletingLastPathComponent()

        if FolderAccessManager.shared.startAccessing(directory: directory) { return }

        // Defer to next run loop tick — calling runModal() during SwiftUI's
        // onAppear/onChange blocks the view update cycle and the alert never appears.
        DispatchQueue.main.async {
            FolderAccessManager.shared.requestAccess(for: directory) { granted in
                if granted {
                    renderID += 1
                }
            }
        }
    }

    private func startFileWatcher() {
        fileWatcher?.stopWatching()
        fileWatcher = nil
        guard let fileURL else { return }
        fileWatcher = FileWatcher(url: fileURL) { newContent in
            let hasLocalEdits = document.text != lastTextKnownOnDisk && !isSaved(fileURL)
            lastTextKnownOnDisk = newContent
            guard !hasLocalEdits else { return }
            reloadFromDisk(fileURL)
        }
    }

    /// Whether the text in the window is the text the document last saved. True even when the watcher
    /// missed that save and only saw a later write from another application.
    private func isSaved(_ fileURL: URL) -> Bool {
        guard let nsDocument = NSDocumentController.shared.document(for: fileURL) else { return false }
        return !nsDocument.isDocumentEdited && document.isTextSaved
    }

    /// Setting the text directly would count as an edit and trigger an autosave.
    private func reloadFromDisk(_ fileURL: URL) {
        guard let nsDocument = NSDocumentController.shared.document(for: fileURL),
              let fileType = nsDocument.fileType else { return }
        try? nsDocument.revert(toContentsOf: fileURL, ofType: fileType)
        lastTextKnownOnDisk = document.text
    }

    private static func hasLocalImages(in text: String) -> Bool {
        let patterns: [(String, NSRegularExpression.Options)] = [
            (#"!\[[^\]]*\]\(([^)\s]+)"#, []),
            (#"<img[^>]*\ssrc\s*=\s*["']([^"']+)["']"#, [.caseInsensitive]),
        ]
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        for (pattern, options) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                guard match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound else { continue }
                let src = nsText.substring(with: match.range(at: 1))
                if !src.hasPrefix("http://") && !src.hasPrefix("https://") && !src.hasPrefix("data:") {
                    return true
                }
            }
        }
        return false
    }
}

#Preview {
    ContentView(document: .constant(MDPreDocument()))
}
