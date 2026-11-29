//
//  MDPreDocument.swift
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

import os
import SwiftUI
import UniformTypeIdentifiers

nonisolated extension UTType {
    static let markdown = UTType("net.daringfireball.markdown")!
}

nonisolated struct MDPreDocument: FileDocument {
    var text: String
    /// The text last written by a save. Shared by every copy of the document, including the snapshot
    /// a save is made from.
    private let lastSavedText = OSAllocatedUnfairLock<String?>(initialState: nil)

    var isTextSaved: Bool {
        lastSavedText.withLock { $0 } == text
    }

    static let readableContentTypes: [UTType] = [.markdown, .plainText]
    static let writableContentTypes: [UTType] = [.markdown]

    init(text: String = "") {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let string = String(data: data, encoding: .utf8)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        text = string
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        lastSavedText.withLock { $0 = text }
        let data = text.data(using: .utf8)!
        return .init(regularFileWithContents: data)
    }
}
