import AppKit
import Foundation
import QuickLookUI
import SwiftUI

private extension Bundle {
    static let viewer: Bundle = {
        let bundle = Bundle.module
        let languages = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: Locale.preferredLanguages)
        guard let language = languages.first,
              let url = bundle.url(forResource: language, withExtension: "lproj") else { return bundle }
        return Bundle(url: url) ?? bundle
    }()
}

private struct IndexEntry: Decodable {
    let path: String
    let title: String?
    let tags: [String]?
}

private struct NoteEntry: Identifiable, Hashable {
    let path: String
    let title: String
    let location: String
    let tag: String?

    var id: Self { self }
}

private struct NoteGroup: Identifiable, Equatable {
    let id: String
    let name: String
    let notes: [NoteEntry]
}

private struct NoteIndex {
    var projects: [NoteGroup] = []
    var tags: [NoteGroup] = []

    static func load() throws -> NoteIndex {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let indexURL = URL(fileURLWithPath: home).appending(path: ".jots/index.json")
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return NoteIndex() }
        let entries = try JSONDecoder().decode([IndexEntry].self, from: Data(contentsOf: indexURL))
        var projects: [String: [NoteEntry]] = [:]
        var tags: [String: [NoteEntry]] = [:]
        var seen: Set<String> = []

        for entry in entries {
            let path = entry.path
            var isDirectory: ObjCBool = false
            guard seen.insert(path).inserted,
                  FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                continue
            }
            let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
            let projectPath: String
            if path.hasPrefix(home + "/") {
                let components = path.dropFirst(home.count + 1).split(separator: "/")
                if components.count >= 4, components[0] == "ws" {
                    projectPath = home + "/" + components.prefix(3).joined(separator: "/")
                } else {
                    projectPath = directory
                }
            } else {
                projectPath = directory
            }
            let metadata = try? NoteFile.load(path: path).metadata
            let frontmatterTitle = metadata?.first(where: { $0.key == "title" })?.value
            let title = [frontmatterTitle, entry.title, URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? path
            let location = directory == projectPath
                ? String(localized: "Project root", bundle: .viewer)
                : String(directory.dropFirst(projectPath.count + 1))
            projects[projectPath, default: []].append(NoteEntry(path: path, title: title, location: location, tag: nil))

            let project = URL(fileURLWithPath: projectPath).lastPathComponent
            let tagLocation = directory == projectPath ? project : "\(project)/\(location)"
            let noteTags = metadata.map { fields in
                let value = fields.first(where: { $0.key == "tags" })?.value ?? ""
                return value.split(whereSeparator: { $0 == "," || $0.isNewline })
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            } ?? entry.tags ?? []
            for tag in Set(noteTags) where !tag.isEmpty {
                tags[tag, default: []].append(NoteEntry(path: path, title: title, location: tagLocation, tag: tag))
            }
        }

        return NoteIndex(
            projects: sortedGroups(projects) { URL(fileURLWithPath: $0).lastPathComponent },
            tags: sortedGroups(tags) { $0 }
        )
    }

    private static func sortedGroups(_ groups: [String: [NoteEntry]], name: (String) -> String) -> [NoteGroup] {
        groups.map { key, notes in
            NoteGroup(
                id: key,
                name: name(key),
                notes: notes.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private extension URL {
    var isLocalFileLink: Bool {
        isFileURL && ((host() ?? "").isEmpty || host() == "localhost")
    }

    var localLinkError: String? {
        guard isLocalFileLink, !relativeString.hasPrefix("#"),
              !FileManager.default.isReadableFile(atPath: path) else { return nil }
        return FileManager.default.fileExists(atPath: path)
            ? String(localized: "Cannot open file", bundle: .viewer)
            : String(localized: "File not found", bundle: .viewer)
    }

    var isMarkdownFile: Bool {
        ["md", "markdown", "mdown"].contains(pathExtension.lowercased())
    }

    var linkIndicator: String? {
        if isLocalFileLink, !hasDirectoryPath, !relativeString.hasPrefix("#") {
            return isMarkdownFile ? "◫" : "▤"
        }
        switch scheme?.lowercased() {
        case "http", "https": return "↗"
        default: return nil
        }
    }
}

private struct MarkdownBlock {
    let id: Int
    let kind: PresentationIntent.Kind
    var text: AttributedString
    let listItemID: Int?
    let marker: String?
    let indentation: Int
    let quoted: Bool
    let tableRowID: Int?
    let tableHeader: Bool
}

private enum MarkdownElement {
    case block(MarkdownBlock)
    case table([[MarkdownBlock]])
}

private enum MarkdownDocument {
    private static let inlineCodeColor = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.91, green: 0.72, blue: 0.72, alpha: 1)
            : NSColor(calibratedRed: 0.48, green: 0.24, blue: 0.24, alpha: 1)
    })
    private static let inlineCodeBackground = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(calibratedWhite: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0, alpha: 0.05)
    })

    static func parse(_ source: String, baseURL: URL) throws -> [MarkdownElement] {
        let parsed = try AttributedString(markdown: source, options: .init(interpretedSyntax: .full), baseURL: baseURL)
        var blocks: [MarkdownBlock] = []

        for run in parsed.runs {
            guard let components = run.presentationIntent?.components, let leaf = components.first else { continue }
            var text = AttributedString(parsed[run.range])
            if run.inlinePresentationIntent?.contains(.code) == true {
                text.foregroundColor = inlineCodeColor
                text.backgroundColor = inlineCodeBackground
            }
            let continuesBlock = blocks.last?.id == leaf.identity
            if let url = run.link, let error = url.localLinkError {
                text.link = nil
                text.foregroundColor = .red
                text.strikethroughStyle = .single
                let end = run.range.upperBound
                let next = end == parsed.endIndex ? nil : parsed.runs[end]
                if next?.link != url || next?.presentationIntent != run.presentationIntent {
                    var message = AttributedString(" (\(error))")
                    message.foregroundColor = .secondary
                    message.font = .callout
                    text.append(message)
                }
            } else if let url = run.link, !continuesBlock || blocks.last?.text.runs.last?.link != url,
                      let indicator = url.linkIndicator {
                var prefix = AttributedString("\(indicator)\u{00A0}")
                prefix.font = .body
                prefix.link = url
                text.insert(prefix, at: text.startIndex)
            }
            if continuesBlock {
                blocks[blocks.count - 1].text.append(text)
                continue
            }

            let listItem = components.first { component in
                if case .listItem = component.kind { return true }
                return false
            }
            let ordered = components.contains { $0.kind == .orderedList }
            let indentation = components.filter { $0.kind == .orderedList || $0.kind == .unorderedList }.count
            var marker: String?
            if let listItem, blocks.last?.listItemID != listItem.identity {
                if case .listItem(let ordinal) = listItem.kind {
                    marker = ordered ? "\(ordinal)." : "•"
                }
            }
            let row = components.first { component in
                if case .tableRow = component.kind { return true }
                return component.kind == .tableHeaderRow
            }
            blocks.append(MarkdownBlock(
                id: leaf.identity,
                kind: leaf.kind,
                text: text,
                listItemID: listItem?.identity,
                marker: marker,
                indentation: indentation,
                quoted: components.contains { $0.kind == .blockQuote },
                tableRowID: row?.identity,
                tableHeader: components.contains { $0.kind == .tableHeaderRow }
            ))
        }

        var elements: [MarkdownElement] = []
        var rows: [[MarkdownBlock]] = []
        var rowID: Int?
        for block in blocks {
            if let tableRowID = block.tableRowID {
                if rowID != tableRowID {
                    rows.append([])
                    rowID = tableRowID
                }
                rows[rows.count - 1].append(block)
            } else {
                if !rows.isEmpty {
                    elements.append(.table(rows))
                    rows = []
                    rowID = nil
                }
                elements.append(.block(block))
            }
        }
        if !rows.isEmpty { elements.append(.table(rows)) }
        return elements
    }
}

private struct MarkdownContent: View {
    let elements: [MarkdownElement]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(elements.indices, id: \.self) { index in
                switch elements[index] {
                case .block(let block):
                    blockView(block)
                case .table(let rows):
                    VStack(spacing: 0) {
                        ForEach(rows.indices, id: \.self) { row in
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(rows[row].indices, id: \.self) { column in
                                    Text(rows[row][column].text)
                                        .fontWeight(rows[row][column].tableHeader ? .semibold : .regular)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                        .padding(8)
                                    if column < rows[row].count - 1 {
                                        Divider()
                                    }
                                }
                            }
                            .border(.separator)
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block.kind {
        case .header(let level):
            Text(block.text)
                .font(headingFont(level))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .codeBlock:
            Text(block.text)
                .font(.system(.body, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        case .thematicBreak:
            Divider()
        default:
            HStack(alignment: .top, spacing: 8) {
                if block.listItemID != nil {
                    Text(block.marker ?? "")
                        .frame(width: 24, alignment: .trailing)
                }
                Text(block.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(max(0, block.indentation - 1) * 20 + (block.quoted ? 12 : 0)))
            .overlay(alignment: .leading) {
                if block.quoted {
                    Rectangle().fill(.secondary).frame(width: 3)
                }
            }
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .largeTitle.bold()
        case 2: .title.bold()
        case 3: .title2.bold()
        case 4: .title3.bold()
        default: .headline
        }
    }
}

private struct MetadataField: Decodable, Identifiable {
    let key: String
    let value: String

    var id: String { key }
}

private enum FrontmatterError: LocalizedError {
    case unclosed
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .unclosed: String(localized: "The YAML frontmatter is missing its closing delimiter.", bundle: .viewer)
        case .invalid(let message): String(localized: "Could not read YAML frontmatter: \(message)", bundle: .viewer)
        }
    }
}

private enum FrontmatterParser {
    static func parse(_ yaml: String) throws -> [MetadataField] {
        let lines = yaml.components(separatedBy: "\n")
        var fields: [MetadataField] = []
        var index = 0

        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            index += 1
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard lines[index - 1].first?.isWhitespace != true,
                  let colon = line.firstIndex(of: ":") else {
                throw FrontmatterError.invalid(String(localized: "line \(index): expected a key and a value", bundle: .viewer))
            }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else {
                throw FrontmatterError.invalid(String(localized: "line \(index): empty key", bundle: .viewer))
            }
            guard !fields.contains(where: { $0.key == key }) else {
                throw FrontmatterError.invalid(String(localized: "line \(index): duplicate key \(key)", bundle: .viewer))
            }
            let raw = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            let value: String

            if raw == "|" || raw == ">" {
                var parts: [String] = []
                while index < lines.count && (lines[index].hasPrefix("  ") || lines[index].isEmpty) {
                    parts.append(lines[index].hasPrefix("  ") ? String(lines[index].dropFirst(2)) : "")
                    index += 1
                }
                if raw == "|" {
                    value = parts.joined(separator: "\n")
                } else {
                    var folded = ""
                    for position in parts.indices {
                        if position > 0 {
                            folded += parts[position].isEmpty || parts[position - 1].isEmpty ? "\n" : " "
                        }
                        folded += parts[position]
                    }
                    value = folded
                }
            } else if raw.isEmpty, index < lines.count, lines[index].hasPrefix("  - ") {
                var parts: [String] = []
                while index < lines.count, lines[index].hasPrefix("  - ") {
                    parts.append(try scalar(String(lines[index].dropFirst(4)), line: index + 1))
                    index += 1
                }
                value = parts.joined(separator: "\n")
            } else {
                value = try scalar(raw, line: index)
            }
            fields.append(MetadataField(key: key, value: value))
        }
        return fields
    }

    private static func scalar(_ raw: String, line: Int) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") {
            guard let data = value.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(String.self, from: data) else {
                throw FrontmatterError.invalid(String(localized: "line \(line): invalid quoted string", bundle: .viewer))
            }
            return decoded
        }
        if value.hasPrefix("'") {
            guard value.count >= 2, value.hasSuffix("'") else {
                throw FrontmatterError.invalid(String(localized: "line \(line): invalid quoted string", bundle: .viewer))
            }
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        if value.hasPrefix("[") || value.hasPrefix("{") || value.hasPrefix("!") || value.hasPrefix("&") || value.hasPrefix("*") {
            throw FrontmatterError.invalid(String(localized: "line \(line): unsupported YAML structure", bundle: .viewer))
        }
        if let comment = value.firstIndex(of: "#"), comment > value.startIndex,
           value[value.index(before: comment)].isWhitespace {
            return value[..<comment].trimmingCharacters(in: .whitespaces)
        }
        return value
    }
}

private enum NoteFile {
    static func load(path: String) throws -> (body: String, metadata: [MetadataField]) {
        let source = try String(contentsOfFile: path, encoding: .utf8)
        let lines = source.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else {
            return (source, [])
        }
        guard let end = lines.dropFirst().firstIndex(where: {
            let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return line == "---" || line == "..."
        }) else {
            throw FrontmatterError.unclosed
        }

        let yaml = lines[1..<end].joined(separator: "\n")
        let body = lines.dropFirst(end + 1).joined(separator: "\n")
        return (body, try FrontmatterParser.parse(yaml))
    }
}

private struct MarkdownPage: View {
    let url: URL
    var title: String?
    var onMetadata: (([MetadataField]) -> Void)?
    @State private var frontmatterTitle: String?
    @State private var content: [MarkdownElement]?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let title = title ?? frontmatterTitle {
                    Text(title)
                        .font(.title2.bold())
                }
                if let content {
                    MarkdownContent(elements: content)
                } else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 800, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(32)
        }
        .task(id: url) {
            do {
                let note = try NoteFile.load(path: url.path)
                content = try MarkdownDocument.parse(note.body, baseURL: url.deletingLastPathComponent())
                frontmatterTitle = note.metadata.first { $0.key == "title" }?.value
                onMetadata?(note.metadata)
                errorMessage = nil
            } catch {
                content = nil
                frontmatterTitle = nil
                onMetadata?([])
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct FilePreview: View {
    let url: URL
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(url.path)
                Spacer()
                let closeTitle = String(localized: "Close Preview", bundle: .viewer)
                Button(closeTitle, systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(closeTitle)
            }
            .padding(12)
            Divider()
            if let error = url.localLinkError {
                ContentUnavailableView(
                    error,
                    systemImage: "doc.badge.ellipsis",
                    description: Text(url.path)
                )
            } else if url.isMarkdownFile {
                MarkdownPage(url: url)
            } else {
                QuickLookPage(url: url)
            }
        }
    }
}

private struct QuickLookPage: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        QLPreviewView(frame: .zero, style: .normal)
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url {
            view.previewItem = url as NSURL
        }
    }
}

private struct NoteDetail: View {
    let path: String
    let title: String
    @State private var preview: URL?
    @State private var metadata: [MetadataField] = []
    @State private var showsMetadata = false

    var body: some View {
        HSplitView {
            MarkdownPage(url: URL(fileURLWithPath: path), title: title) { fields in
                metadata = fields
                if fields.isEmpty { showsMetadata = false }
            }
            .frame(minWidth: 220)
            if let preview {
                FilePreview(url: preview) { self.preview = nil }
                    .id(preview)
                    .frame(minWidth: 220)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.isLocalFileLink else { return .systemAction }
            if url.relativeString.hasPrefix("#") { return .discarded }
            if url.hasDirectoryPath { return .systemAction }
            preview = URL(fileURLWithPath: url.path)
            return .handled
        })
        .onChange(of: path) { preview = nil }
        .toolbar {
            let revealTitle = String(localized: "Reveal in Finder", bundle: .viewer)
            Button(revealTitle, systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            .help(revealTitle)
            Button(String(localized: "Metadata", bundle: .viewer), systemImage: "sidebar.right") { showsMetadata.toggle() }
                .disabled(metadata.isEmpty)
        }
        .inspector(isPresented: $showsMetadata) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(metadata) { field in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(field.key)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(field.value)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .inspectorColumnWidth(min: 220, ideal: 300)
        }
    }
}

private struct ContentView: View {
    @State private var index = NoteIndex()
    @State private var selectedTags: Set<String> = []
    @State private var showsTagFilter = false
    @State private var collapsedGroups: Set<String> = []
    @State private var selection: NoteEntry?
    @State private var errorMessage: String?

    private var groups: [NoteGroup] {
        selectedTags.isEmpty ? index.projects : index.tags.filter { selectedTags.contains($0.id) }
    }

    private var tagFilter: some View {
        Button {
            showsTagFilter.toggle()
        } label: {
            HStack {
                let title = selectedTags.isEmpty
                    ? String(localized: "Tags", bundle: .viewer)
                    : String(localized: "Tags (\(selectedTags.count))", bundle: .viewer)
                Label(title, systemImage: "tag")
                Spacer()
                Image(systemName: "chevron.down").font(.caption)
            }
        }
        .disabled(index.tags.isEmpty)
        .popover(isPresented: $showsTagFilter, arrowEdge: .bottom) {
            VStack(alignment: .leading) {
                ViewThatFits(in: .vertical) {
                    tagChoices
                    ScrollView { tagChoices }
                }
                .frame(maxHeight: 300)
                Divider()
                Button(String(localized: "Clear Filter", bundle: .viewer)) { selectedTags.removeAll() }
                    .disabled(selectedTags.isEmpty)
            }
            .frame(width: 220)
            .padding()
        }
        .padding(12)
    }

    private var tagChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(index.tags) { tag in
                Toggle(tag.name, isOn: Binding(
                    get: { selectedTags.contains(tag.id) },
                    set: { selected in
                        if selected {
                            selectedTags.insert(tag.id)
                        } else {
                            selectedTags.remove(tag.id)
                        }
                    }
                ))
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(groups) { group in
                    Section(isExpanded: Binding(
                        get: { !collapsedGroups.contains(group.id) },
                        set: { expanded in
                            if expanded {
                                collapsedGroups.remove(group.id)
                            } else {
                                collapsedGroups.insert(group.id)
                            }
                        }
                    )) {
                        ForEach(group.notes) { note in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(note.title)
                                    .lineLimit(2)
                                Text(note.location)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .tag(note)
                            .help(note.path)
                        }
                    } header: {
                        Text(group.name)
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) { tagFilter }
            .navigationTitle("Jots")
            .toolbar {
                Button(String(localized: "Reload", bundle: .viewer), systemImage: "arrow.clockwise", action: reload)
            }
            .frame(minWidth: 280)
        } detail: {
            if let note = selection {
                NoteDetail(path: note.path, title: note.title)
            } else if let errorMessage {
                ContentUnavailableView(
                    String(localized: "Could not read the index", bundle: .viewer),
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if groups.isEmpty {
                ContentUnavailableView(
                    String(localized: "No indexed notes", bundle: .viewer),
                    systemImage: "note.text",
                    description: Text("Notes added with jots will appear here.", bundle: .viewer)
                )
            } else {
                ContentUnavailableView(String(localized: "Select a note", bundle: .viewer), systemImage: "note.text")
            }
        }
        .frame(minWidth: 760, minHeight: 500)
        .onAppear(perform: reload)
        .onChange(of: groups) {
            guard let selection else { return }
            let matches = groups.flatMap(\.notes).filter { $0.path == selection.path }
            self.selection = matches.first { $0.tag == selection.tag } ?? matches.first
        }
    }

    private func reload() {
        do {
            index = try NoteIndex.load()
            selectedTags.formIntersection(index.tags.map(\.id))
            errorMessage = nil
        } catch {
            index = NoteIndex()
            selectedTags.removeAll()
            errorMessage = error.localizedDescription
        }
    }
}

@main
struct JotsViewerApp: App {
    var body: some Scene {
        WindowGroup("Jots") {
            ContentView()
        }
    }
}
