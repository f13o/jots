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
    let archived: Bool?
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
    private static let indexURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".jots/index.json")
    var projects: [NoteGroup] = []
    var tags: [NoteGroup] = []

    static func setArchived(_ archived: Bool, path: String) throws {
        let data = try Data(contentsOf: indexURL)
        guard var entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let index = entries.firstIndex(where: { $0["path"] as? String == path }) else { return }
        entries[index]["archived"] = archived ? true : nil
        let updated = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .withoutEscapingSlashes])
        try updated.write(to: indexURL, options: .atomic)
    }

    static func load(archived: Bool) throws -> NoteIndex {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return NoteIndex() }
        let entries = try JSONDecoder().decode([IndexEntry].self, from: Data(contentsOf: indexURL))
        var projects: [String: [NoteEntry]] = [:]
        var tags: [String: [NoteEntry]] = [:]
        var seen: Set<String> = []

        for entry in entries where (entry.archived ?? false) == archived {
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
            let metadata = try? NoteFile(path: path).metadata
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

    func previewLines(after offset: Int) -> [ClosedRange<Int>] {
        guard let fragment = fragment(percentEncoded: false) else { return [] }
        var ranges: [ClosedRange<Int>] = []
        for part in fragment.split(separator: ",", omittingEmptySubsequences: false) {
            guard let match = part.wholeMatch(of: /L([0-9]+)(?:-L([0-9]+))?/),
                  let start = Int(match.1), start > 0,
                  let end = Int(match.2 ?? match.1), end >= start else { return [] }
            ranges.append((start - offset)...(end - offset))
        }
        return ranges
    }

    var isWebLink: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    var linkIndicator: String? {
        if isLocalFileLink, !hasDirectoryPath, !relativeString.hasPrefix("#") {
            return isMarkdownFile ? "◫" : "▤"
        }
        return isWebLink ? "↗" : nil
    }
}

private extension NSAttributedString.Key {
    static let disabledLink = NSAttributedString.Key("JotsDisabledLink")
    static let previewHighlight = NSAttributedString.Key("JotsPreviewHighlight")
    static let taskCheckbox = NSAttributedString.Key("JotsTaskCheckbox")
}

private struct TaskCheckbox {
    let note: NoteFile
    let offset: Int

    var checked: Bool { note.data[offset] != UInt8(ascii: " ") }

    init?(_ text: inout AttributedSubstring, note: NoteFile) {
        guard let first = text.runs.first, first.inlinePresentationIntent == nil, first.link == nil,
              let position = first.markdownSourcePosition, let range = Range(position, in: note.body),
              let match = note.body[range.lowerBound...].prefixMatch(of: /\[([ xX])\](?=\s|$)/),
              text.characters.starts(with: match.0) else { return nil }
        self.note = note
        offset = note.data.count - note.body[match.1.startIndex...].utf8.count
        let label = text.characters.dropFirst(match.0.count).drop(while: \.isWhitespace)
        text = text[label.startIndex...]
    }

    @MainActor
    func updateColor(in layout: NSLayoutManager, range: NSRange) {
        if checked {
            layout.addTemporaryAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, forCharacterRange: range)
        } else {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        }
    }

    @MainActor
    var image: NSImage? {
        let symbol = checked ? "checkmark.square.fill" : "square"
        let label = checked
            ? String(localized: "Mark incomplete", bundle: .viewer)
            : String(localized: "Mark complete", bundle: .viewer)
        let size = NSFont.preferredFont(forTextStyle: .body).pointSize + 1
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(.init(paletteColors: checked ? [.white, .controlAccentColor] : [.labelColor]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(config)
    }
}

@MainActor
private enum MarkdownDocument {
    @MainActor
    private struct Alert {
        let name: String
        let symbol: String
        let color: NSColor
        let block: NSTextTableBlock
        let title: AttributedSubstring
        let line: Int
        let body: AttributedSubstring

        init?(_ text: AttributedSubstring, source: String) {
            guard let first = text.runs.first, first.inlinePresentationIntent == nil, first.link == nil,
                  let position = first.markdownSourcePosition, let range = Range(position, in: source),
                  source[range].hasPrefix("[!"),
                  let match = String(text[first.range].characters).prefixMatch(of: /\[!([A-Za-z]+)\](?:[ \t]+|$)/)
            else { return nil }

            let light, dark, darkBorder: Int
            switch match.1.uppercased() {
            case "NOTE":
                name = String(localized: "Note", bundle: .viewer)
                symbol = "info.circle"
                (light, dark, darkBorder) = (0x0969da, 0x4493f8, 0x1f6feb)
            case "TIP":
                name = String(localized: "Tip", bundle: .viewer)
                symbol = "lightbulb"
                (light, dark, darkBorder) = (0x1a7f37, 0x3fb950, 0x238636)
            case "IMPORTANT":
                name = String(localized: "Important", bundle: .viewer)
                symbol = "exclamationmark.bubble"
                (light, dark, darkBorder) = (0x8250df, 0xab7df8, 0x8957e5)
            case "WARNING":
                name = String(localized: "Warning", bundle: .viewer)
                symbol = "exclamationmark.triangle"
                (light, dark, darkBorder) = (0x9a6700, 0xd29922, 0x9e6a03)
            case "CAUTION":
                name = String(localized: "Caution", bundle: .viewer)
                symbol = "exclamationmark.octagon"
                (light, dark, darkBorder) = (0xd1242f, 0xf85149, 0xda3633)
            default: return nil
            }
            color = Self.color(light: light, dark: dark)
            block = standaloneBlock()
            block.table.collapsesBorders = false
            block.setBorderColor(Self.color(light: light, dark: darkBorder))
            block.setWidth(3, type: .absolute, for: .border, edge: .minX)
            block.setWidth(7, type: .absolute, for: .padding)
            block.setWidth(16, type: .absolute, for: .padding, edge: .minX)

            line = position.startLine
            let lineBreak = text.runs.first { run in
                guard let intent = run.inlinePresentationIntent else { return false }
                return intent.contains(.softBreak) || intent.contains(.lineBreak)
            }
            let start = text.characters.dropFirst(match.0.count).startIndex
            title = text[start..<(lineBreak?.range.lowerBound ?? text.endIndex)]
            body = text[(lineBreak?.range.upperBound ?? text.endIndex)...]
        }

        func appendHeading(to paragraph: NSMutableAttributedString, font: NSFont, source: String,
                           lines: [ClosedRange<Int>]) {
            let style = NSMutableParagraphStyle()
            style.textBlocks = [block]
            style.tabStops = [NSTextTab(textAlignment: .left, location: 24)]
            style.minimumLineHeight = 20
            style.paragraphSpacing = 14
            let heading = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
            var values: [NSAttributedString.Key: Any] = [
                .font: heading, .foregroundColor: color, .paragraphStyle: style
            ]
            let config = NSImage.SymbolConfiguration(pointSize: font.pointSize + 1, weight: .regular)
                .applying(.init(paletteColors: [color]))
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?.withSymbolConfiguration(config) {
                let icon = NSTextAttachment()
                icon.image = image
                icon.bounds = NSRect(origin: NSPoint(x: 0, y: heading.descender), size: image.size)
                values[.attachment] = icon
                paragraph.append(NSAttributedString(string: "\u{FFFC}", attributes: values))
                values[.attachment] = nil
                paragraph.append(NSAttributedString(string: "\t", attributes: values))
            }
            if title.characters.isEmpty {
                if lines.contains(where: { $0.contains(line) }) { values[.previewHighlight] = true }
                paragraph.append(NSAttributedString(string: name, attributes: values))
            } else {
                appendInline(title, to: paragraph, font: heading, attributes: values, source: source, lines: lines)
            }
            paragraph.append(NSAttributedString(string: "\n", attributes: values))
        }

        private static func color(light: Int, dark: Int) -> NSColor {
            NSColor(name: nil) { appearance in
                let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
        }
    }

    private static let inlineCodeColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.91, green: 0.72, blue: 0.72, alpha: 1)
            : NSColor(calibratedRed: 0.48, green: 0.24, blue: 0.24, alpha: 1)
    }
    private static let inlineCodeBackground = NSColor(name: nil) { appearance in
        NSColor(calibratedWhite: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0, alpha: 0.05)
    }

    static func parse(_ note: NoteFile, url: URL, title: String?) throws -> NSAttributedString {
        let source = note.body
        let lines = url.previewLines(after: note.lineOffset)
        let options = AttributedString.MarkdownParsingOptions(
            appliesSourcePositionAttributes: !lines.isEmpty || source.contains("[")
        )
        let baseURL = URL(fileURLWithPath: url.path).deletingLastPathComponent()
        let parsed = try AttributedString(markdown: source, options: options, baseURL: baseURL)
        let document = NSMutableAttributedString()
        if let title {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 20
            document.append(NSAttributedString(string: title + "\n", attributes: [
                .font: headingFont(3), .foregroundColor: NSColor.labelColor, .paragraphStyle: style
            ]))
        }

        var previousItem: Int?
        var tableID: Int?
        var table = makeTable(columns: 1)
        var previousBlock: NSTextBlock?
        var previousQuote: Int?
        var alertBlock: NSTextTableBlock?
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard let components = intent?.components, let leaf = components.first else { continue }
            let quote = components.last { $0.kind == .blockQuote }
            var alert: Alert?
            if quote?.identity != previousQuote {
                if quote != nil, components.count == 2, leaf.kind == .paragraph {
                    alert = Alert(parsed[range], source: source)
                }
                alertBlock = alert?.block
                previousQuote = quote?.identity
            }
            let style = NSMutableParagraphStyle()
            var font = NSFont.preferredFont(forTextStyle: .body)
            var marker = ""
            let item = components.first { component in
                if case .listItem = component.kind { return true }
                return false
            }
            switch leaf.kind {
            case .header(let level):
                font = headingFont(level)
            case .tableCell(let column):
                var row = 0
                for component in components {
                    if case .tableRow(let index) = component.kind { row = index }
                    if case .table(let columns) = component.kind, tableID != component.identity {
                        tableID = component.identity
                        table = makeTable(columns: columns.count)
                    }
                }
                if row == 0 { font = .systemFont(ofSize: font.pointSize, weight: .semibold) }
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setContentWidth(100 / CGFloat(table.numberOfColumns), type: .percentage)
                cell.setWidth(8, type: .absolute, for: .padding)
                cell.setWidth(1, type: .absolute, for: .border)
                cell.setBorderColor(.separatorColor)
                style.textBlocks = [cell]
            case .codeBlock:
                font = .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
                let block = standaloneBlock()
                block.backgroundColor = .quaternaryLabelColor
                block.setWidth(12, type: .absolute, for: .padding)
                style.textBlocks = [block]
            case .thematicBreak:
                let rule = standaloneBlock()
                rule.setWidth(1, type: .absolute, for: .border, edge: .minY)
                rule.setBorderColor(.separatorColor)
                style.textBlocks = [rule]
                font = .systemFont(ofSize: 1)
            default:
                if let item, case .listItem(let ordinal) = item.kind {
                    let lists = components.filter { $0.kind == .orderedList || $0.kind == .unorderedList }
                    style.headIndent = CGFloat(lists.count - 1) * 20 + 32
                    style.firstLineHeadIndent = style.headIndent
                    if item.identity != previousItem {
                        style.firstLineHeadIndent -= 32
                        style.tabStops = [
                            NSTextTab(textAlignment: .right, location: style.headIndent - 8),
                            NSTextTab(textAlignment: .left, location: style.headIndent)
                        ]
                        marker = lists.first?.kind == .orderedList ? "\t\(ordinal).\t" : "\t•\t"
                    }
                }
                if quote != nil, alertBlock == nil {
                    let quote = standaloneBlock()
                    quote.setWidth(3, type: .absolute, for: .border, edge: .minX)
                    quote.setBorderColor(.secondaryLabelColor)
                    quote.setWidth(9, type: .absolute, for: .padding, edge: .minX)
                    style.textBlocks = [quote]
                }
            }
            if let alertBlock {
                style.textBlocks.insert(alertBlock, at: 0)
                style.minimumLineHeight = 20
            }
            previousItem = item?.identity
            if style.textBlocks.isEmpty {
                style.paragraphSpacing = 14
                if previousBlock != nil { style.paragraphSpacingBefore = 14 }
            } else if let previousBlock, let block = style.textBlocks.first as? NSTextTableBlock,
                      block !== previousBlock, block.startingRow == 0 {
                block.setWidth(14, type: .absolute, for: .margin, edge: .minY)
            }
            previousBlock = style.textBlocks.first
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style
            ]
            var text = alert?.body ?? parsed[range]
            let paragraph = NSMutableAttributedString()
            let task = marker.isEmpty ? nil : TaskCheckbox(&text, note: note)
            if let task {
                let cell = NSTextAttachmentCell(imageCell: task.image)
                let attachment = NSTextAttachment()
                attachment.attachmentCell = cell
                paragraph.append(NSAttributedString(string: "\t\u{FFFC}\t", attributes: attributes))
                paragraph.addAttributes([
                    .attachment: attachment, .cursor: NSCursor.pointingHand, .baselineOffset: font.descender
                ], range: NSRange(location: 1, length: 1))
            } else {
                paragraph.append(NSAttributedString(string: marker, attributes: attributes))
            }
            alert?.appendHeading(to: paragraph, font: font, source: source, lines: lines)
            if leaf.kind != .thematicBreak {
                appendInline(text, to: paragraph, font: font, attributes: attributes,
                             source: source, lines: lines)
            }
            if !paragraph.string.hasSuffix("\n") {
                paragraph.append(NSAttributedString(string: "\n", attributes: attributes))
            }
            if let task {
                paragraph.addAttribute(.taskCheckbox, value: task, range: NSRange(location: 0, length: paragraph.length))
            }
            document.append(paragraph)
        }
        return document
    }

    private static func makeTable(columns: Int) -> NSTextTable {
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.layoutAlgorithm = .fixed
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentage)
        return table
    }

    private static func standaloneBlock() -> NSTextTableBlock {
        NSTextTableBlock(table: makeTable(columns: 1), startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1)
    }

    private static func appendInline(_ text: AttributedSubstring, to paragraph: NSMutableAttributedString,
                                     font: NSFont, attributes: [NSAttributedString.Key: Any],
                                     source: String, lines: [ClosedRange<Int>]) {
        var previousLink: URL?
        for run in text.runs {
            var values = attributes
            var runFont = font
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    runFont = .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
                    values[.foregroundColor] = inlineCodeColor
                    values[.backgroundColor] = inlineCodeBackground
                }
                if intent.contains(.stronglyEmphasized) {
                    runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .boldFontMask)
                }
                if intent.contains(.emphasized) {
                    runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .italicFontMask)
                }
                if intent.contains(.strikethrough) {
                    values[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            if let link = run.link {
                let disabled = link.localLinkError != nil
                if disabled {
                    values[.disabledLink] = link
                    values[.foregroundColor] = NSColor.secondaryLabelColor
                    values[.toolTip] = link.path
                } else {
                    values[.link] = link
                }
                if previousLink != link, let indicator = disabled ? "⊘" : link.linkIndicator {
                    values[.font] = NSFont.preferredFont(forTextStyle: .body)
                    paragraph.append(NSAttributedString(string: "\(indicator)\u{00A0}", attributes: values))
                }
            }
            previousLink = run.link
            values[.font] = runFont
            let content = String(text[run.range].characters)
            let start = paragraph.length
            paragraph.append(NSAttributedString(string: content, attributes: values))
            guard let position = run.markdownSourcePosition,
                  lines.contains(where: { $0.overlaps(position.startLine...position.endLine) }) else { continue }
            if case .codeBlock = run.presentationIntent?.components.first?.kind, let range = Range(position, in: source) {
                let fenced = source[range].hasPrefix("```") || source[range].hasPrefix("~~~")
                var line = position.startLine + (fenced ? 1 : 0)
                content.enumerateSubstrings(in: content.startIndex..., options: .byLines) { _, range, _, _ in
                    if lines.contains(where: { $0.contains(line) }) {
                        var target = NSRange(range, in: content)
                        target.location += start
                        paragraph.addAttribute(.previewHighlight, value: true, range: target)
                    }
                    line += 1
                }
            } else {
                let target = NSRange(location: start, length: paragraph.length - start)
                paragraph.addAttribute(.previewHighlight, value: true, range: target)
            }
        }
    }

    private static func headingFont(_ level: Int) -> NSFont {
        let style: NSFont.TextStyle = switch level {
        case 1: .largeTitle
        case 2: .title1
        case 3: .title2
        case 4: .title3
        default: .headline
        }
        return .boldSystemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize)
    }
}

@MainActor
private func copyToClipboard(_ value: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(value, forType: .string)
}

private struct MarkdownContent: NSViewRepresentable {
    let document: NSAttributedString
    @Environment(\.openURL) private var openURL

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var document: NSAttributedString?
        var openURL: OpenURLAction?

        func textView(_ textView: NSTextView, clickedOn cell: NSTextAttachmentCellProtocol,
                      in cellFrame: NSRect, at charIndex: Int) {
            guard let cell = cell as? NSTextAttachmentCell, let document,
                  let layout = textView.layoutManager else { return }
            var range = NSRange()
            let fullRange = NSRange(location: 0, length: document.length)
            guard let task = document.attribute(.taskCheckbox, at: charIndex,
                                                longestEffectiveRange: &range, in: fullRange) as? TaskCheckbox else { return }
            do {
                try task.note.toggleTask(at: task.offset)
                cell.image = task.image
                task.updateColor(in: layout, range: range)
                textView.setNeedsDisplay(cellFrame)
            } catch {
                NSAlert(error: error).runModal()
            }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL, let openURL else { return false }
            openURL(url)
            return true
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard let storage = view.textStorage, charIndex < storage.length else { return menu }
            let attributes = storage.attributes(at: charIndex, effectiveRange: nil)
            guard let url = (attributes[.link] ?? attributes[.disabledLink]) as? URL else { return menu }

            let linkMenu = NSMenu()
            func add(_ title: String, action: Selector, value: Any) {
                let item = linkMenu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = value
            }
            let enabled = attributes[.link] != nil
            if enabled {
                let title = url.isWebLink
                    ? String(localized: "Open in Browser", bundle: .viewer)
                    : String(localized: "Open", bundle: .viewer)
                add(title, action: #selector(openLink), value: url)
            }
            if url.isLocalFileLink {
                add(String(localized: "Copy File Path", bundle: .viewer), action: #selector(copyValue), value: url.path)
                if enabled {
                    add(String(localized: "Reveal in Finder", bundle: .viewer), action: #selector(revealInFinder), value: url)
                }
            } else {
                add(String(localized: "Copy Link", bundle: .viewer), action: #selector(copyValue), value: url.absoluteString)
            }
            return linkMenu
        }

        @objc private func openLink(_ sender: NSMenuItem) {
            guard let url = sender.representedObject as? URL else { return }
            openURL?(url)
        }

        @objc private func revealInFinder(_ sender: NSMenuItem) {
            guard let url = sender.representedObject as? URL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: url.path)])
        }

        @objc private func copyValue(_ sender: NSMenuItem) {
            guard let value = sender.representedObject as? String else { return }
            copyToClipboard(value)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let view = NSTextView(usingTextLayoutManager: false)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.drawsBackground = false
        view.isRichText = true
        view.isEditable = false
        view.isSelectable = true
        view.textContainerInset = NSSize(width: 32, height: 32)
        view.textContainer?.lineFragmentPadding = 0
        view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.openURL = openURL
        guard context.coordinator.document !== document, let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.document = document
        view.textStorage?.setAttributedString(document)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.scrollToBeginningOfDocument(nil)
        guard let layout = view.layoutManager else { return }
        let fullRange = NSRange(location: 0, length: document.length)
        document.enumerateAttribute(.taskCheckbox, in: fullRange) { value, range, _ in
            (value as? TaskCheckbox)?.updateColor(in: layout, range: range)
        }
        var first: Int?
        document.enumerateAttribute(.previewHighlight, in: fullRange) { value, range, _ in
            guard value != nil else { return }
            if first == nil { first = range.location }
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.35),
                                         forCharacterRange: range)
        }
        guard let first else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, let container = view.textContainer else { return }
            layout.ensureLayout(for: container)
            let glyph = layout.glyphIndexForCharacter(at: first)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            view.scroll(NSPoint(x: 0, y: line.minY))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak layout] in
            layout?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: fullRange)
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

private final class NoteFile {
    private let url: URL
    private(set) var data: Data
    let body: String
    let metadata: [MetadataField]
    let lineOffset: Int

    init(path: String) throws {
        url = URL(fileURLWithPath: path)
        data = try Data(contentsOf: url)
        guard let source = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let lines = source.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else {
            body = source
            metadata = []
            lineOffset = 0
            return
        }
        guard let end = lines.dropFirst().firstIndex(where: {
            let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return line == "---" || line == "..."
        }) else {
            throw FrontmatterError.unclosed
        }

        let yaml = lines[1..<end].joined(separator: "\n")
        body = lines.dropFirst(end + 1).joined(separator: "\n")
        metadata = try FrontmatterParser.parse(yaml)
        lineOffset = end + 1
    }

    func toggleTask(at offset: Int) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        guard try file.readToEnd() == data else {
            let message = String(localized: "The file has changed. Reopen it before toggling a task.", bundle: .viewer)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let marker = data[offset] == UInt8(ascii: " ") ? UInt8(ascii: "x") : UInt8(ascii: " ")
        try file.seek(toOffset: UInt64(offset))
        try file.write(contentsOf: [marker])
        data[offset] = marker
    }
}

private struct MarkdownPage: View {
    let url: URL
    var title: String?
    var onMetadata: (([MetadataField]) -> Void)?
    @State private var content: NSAttributedString?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let content {
                MarkdownContent(document: content)
                    .frame(maxWidth: 864)
                    .frame(maxWidth: .infinity)
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: 20) {
                    if let title { Text(title).font(.title2.bold()) }
                    Text(errorMessage).foregroundStyle(.secondary)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            do {
                let note = try NoteFile(path: url.path)
                let pageTitle = title ?? note.metadata.first { $0.key == "title" }?.value
                content = try MarkdownDocument.parse(note, url: url, title: pageTitle)
                onMetadata?(note.metadata)
                errorMessage = nil
            } catch {
                content = nil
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
    @State private var preview: (url: URL, id: UUID)?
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
                FilePreview(url: preview.url) { self.preview = nil }
                    .id(preview.id)
                    .frame(minWidth: 220)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.isLocalFileLink else { return .systemAction }
            if url.relativeString.hasPrefix("#") { return .discarded }
            if url.hasDirectoryPath { return .systemAction }
            preview = (url.isMarkdownFile ? url.absoluteURL : URL(fileURLWithPath: url.path), UUID())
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
    @State private var showsArchive = false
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
                            .contextMenu {
                                let action = showsArchive
                                    ? String(localized: "Unarchive", bundle: .viewer)
                                    : String(localized: "Archive", bundle: .viewer)
                                Button(action, systemImage: showsArchive ? "tray.and.arrow.up" : "archivebox") {
                                    do {
                                        try NoteIndex.setArchived(!showsArchive, path: note.path)
                                        reload()
                                    } catch {
                                        NSAlert(error: error).runModal()
                                    }
                                }
                                Button(String(localized: "Copy File Path", bundle: .viewer), systemImage: "doc.on.doc") {
                                    copyToClipboard(note.path)
                                }
                            }
                        }
                    } header: {
                        Text(group.name)
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Picker("Jots", selection: $showsArchive) {
                        Text("Active", bundle: .viewer).tag(false)
                        Text("Archived", bundle: .viewer).tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .padding([.top, .horizontal], 12)
                    tagFilter
                }
            }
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
            } else if groups.isEmpty && showsArchive {
                ContentUnavailableView(String(localized: "No archived notes", bundle: .viewer), systemImage: "archivebox")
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
        .onChange(of: showsArchive) { reload() }
        .onChange(of: groups) {
            guard let selection else { return }
            let matches = groups.flatMap(\.notes).filter { $0.path == selection.path }
            self.selection = matches.first { $0.tag == selection.tag } ?? matches.first
        }
    }

    private func reload() {
        do {
            index = try NoteIndex.load(archived: showsArchive)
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
