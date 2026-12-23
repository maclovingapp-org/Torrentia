import SwiftUI
import TorrentiaDomain

/// A node in a torrent's file hierarchy. Folders aggregate their descendants.
struct FileTreeNode: Identifiable, Hashable {
    let id: String          // relative path
    let name: String
    let depth: Int
    let isFolder: Bool
    let fileIndexes: [Int]
    let size: Int64
    let parentID: String?
}

/// Builds and flattens a file hierarchy for a virtualized list. The tree is built once;
/// expanding, collapsing and searching only re-filter the flat node array.
@MainActor @Observable
final class FileTreeModel {
    private(set) var nodes: [FileTreeNode] = []
    private(set) var visible: [FileTreeNode] = []
    var expanded = Set<String>() { didSet { updateVisible() } }
    var search = "" { didSet { updateVisible() } }
    private var childrenOf: [String: [String]] = [:]
    private var nodeByID: [String: FileTreeNode] = [:]

    struct Entry { var index: Int; var path: String; var size: Int64 }

    init(entries: [Entry]) {
        build(entries)
    }

    private func build(_ entries: [Entry]) {
        // Strip the shared top-level folder of multi-file torrents; it's the torrent's name.
        let split = entries.map { ($0, $0.path.split(separator: "/").map(String.init)) }
        let firstComponents = Set(split.compactMap { $0.1.count > 1 ? $0.1.first : nil })
        let stripRoot = entries.count > 1 && firstComponents.count == 1 && split.allSatisfy { $0.1.count > 1 }

        final class Folder {
            var name: String; var path: String; var children: [String: Folder] = [:]; var files: [(Entry, String)] = []
            init(name: String, path: String) { self.name = name; self.path = path }
        }
        let root = Folder(name: "", path: "")
        for (entry, components) in split {
            let parts = stripRoot ? Array(components.dropFirst()) : components
            var folder = root
            for (i, part) in parts.dropLast().enumerated() {
                let path = parts[0...i].joined(separator: "/")
                if folder.children[part] == nil { folder.children[part] = Folder(name: part, path: path) }
                folder = folder.children[part]!
            }
            folder.files.append((entry, parts.last ?? entry.path))
        }

        var result: [FileTreeNode] = []
        var children: [String: [String]] = [:]
        func emit(_ folder: Folder, depth: Int, parent: String?) -> (indexes: [Int], size: Int64) {
            var indexes: [Int] = []
            var size: Int64 = 0
            for name in folder.children.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let child = folder.children[name]!
                let position = result.count
                result.append(FileTreeNode(id: "d:" + child.path, name: name, depth: depth, isFolder: true, fileIndexes: [], size: 0, parentID: parent))
                children[parent ?? "", default: []].append("d:" + child.path)
                let sub = emit(child, depth: depth + 1, parent: "d:" + child.path)
                result[position] = FileTreeNode(id: "d:" + child.path, name: name, depth: depth, isFolder: true,
                                                fileIndexes: sub.indexes, size: sub.size, parentID: parent)
                indexes += sub.indexes; size += sub.size
            }
            for (entry, name) in folder.files.sorted(by: { $0.1.localizedStandardCompare($1.1) == .orderedAscending }) {
                result.append(FileTreeNode(id: "f:\(entry.index)", name: name, depth: depth, isFolder: false,
                                           fileIndexes: [entry.index], size: entry.size, parentID: parent))
                children[parent ?? "", default: []].append("f:\(entry.index)")
                indexes.append(entry.index); size += entry.size
            }
            return (indexes, size)
        }
        _ = emit(root, depth: 0, parent: nil)
        nodes = result
        childrenOf = children
        nodeByID = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
        // Expand the first level by default when the tree is small.
        expanded = Set(result.filter { $0.isFolder && ($0.depth == 0 || result.count < 200) }.map(\.id))
    }

    private func updateVisible() {
        let query = search.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            visible = nodes.filter { !$0.isFolder && $0.name.localizedCaseInsensitiveContains(query) }
            return
        }
        var result: [FileTreeNode] = []
        result.reserveCapacity(nodes.count)
        var collapsedDepth: Int?
        for node in nodes {
            if let d = collapsedDepth {
                if node.depth > d { continue }
                collapsedDepth = nil
            }
            result.append(node)
            if node.isFolder && !expanded.contains(node.id) { collapsedDepth = node.depth }
        }
        visible = result
    }

    /// The visible rows with siblings ordered by `less`; folders keep their place in the hierarchy.
    /// While searching, the flat list of matches is sorted instead.
    func visibleNodes(sortedBy less: ((FileTreeNode, FileTreeNode) -> Bool)?) -> [FileTreeNode] {
        guard let less else { return visible }
        if !search.trimmingCharacters(in: .whitespaces).isEmpty { return visible.sorted(by: less) }
        var result: [FileTreeNode] = []
        result.reserveCapacity(visible.count)
        func walk(_ parent: String) {
            let children = (childrenOf[parent] ?? []).compactMap { nodeByID[$0] }.sorted(by: less)
            for child in children {
                result.append(child)
                if child.isFolder && expanded.contains(child.id) { walk(child.id) }
            }
        }
        walk("")
        return result
    }

    func toggle(_ node: FileTreeNode) {
        if expanded.contains(node.id) { expanded.remove(node.id) } else { expanded.insert(node.id) }
    }

    func expandAll() { expanded = Set(nodes.filter(\.isFolder).map(\.id)) }
    func collapseAll() { expanded = [] }
    var hasFolders: Bool { nodes.contains(where: \.isFolder) }
}

/// Checkbox state for a folder that may be partially selected.
enum SelectionState { case on, off, mixed }

/// One row of the file browser: indent, disclosure chevron, Pulse checkbox, icon and name, then
/// the caller's trailing columns. Runs edge to edge with a hover wash and a hairline above it.
struct FileTreeRow<Trailing: View>: View {
    let node: FileTreeNode
    let isExpanded: Bool
    let selection: SelectionState
    let showsDisclosure: Bool
    let isSelected: Bool
    let onToggleExpand: () -> Void
    let onToggleSelection: (Bool) -> Void
    let trailing: Trailing
    @State private var hovered = false

    init(node: FileTreeNode, isExpanded: Bool, selection: SelectionState, showsDisclosure: Bool,
         isSelected: Bool = false, onToggleExpand: @escaping () -> Void,
         onToggleSelection: @escaping (Bool) -> Void, @ViewBuilder trailing: () -> Trailing) {
        self.node = node; self.isExpanded = isExpanded; self.selection = selection
        self.showsDisclosure = showsDisclosure; self.isSelected = isSelected
        self.onToggleExpand = onToggleExpand; self.onToggleSelection = onToggleSelection
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                Color.clear.frame(width: showsDisclosure ? CGFloat(node.depth) * 16 : 0)
                if node.isFolder && showsDisclosure {
                    Button(action: onToggleExpand) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(hovered ? Pulse.text : Pulse.text3)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 14, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .animation(.easeOut(duration: 0.15), value: isExpanded)
                    .accessibilityLabel(isExpanded ? Text("Collapse \(node.name)") : Text("Expand \(node.name)"))
                } else {
                    Color.clear.frame(width: 14)
                }
            }
            FileTreeCheckbox(selection: selection, name: node.name, onToggle: onToggleSelection)
            Image(systemName: node.isFolder ? "folder.fill" : FileIcon.symbol(for: node.name))
                .font(.system(size: 12))
                .foregroundStyle(node.isFolder ? Pulse.text2 : Pulse.text3)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(node.name)
                .font(Pulse.small)
                .foregroundStyle(selection == .off ? Pulse.text3 : Pulse.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .pulseHelp(node.name)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .frame(minHeight: 32)
        .background(isSelected ? Pulse.pressed : (hovered ? Pulse.hover : .clear))
        .overlay(alignment: .top) { Rectangle().fill(Pulse.line).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The Pulse checkbox for a file or folder, with a mixed state for partly selected folders.
struct FileTreeCheckbox: View {
    let selection: SelectionState
    let name: String
    let onToggle: (Bool) -> Void
    @State private var hovered = false

    var body: some View {
        Button { onToggle(selection != .on) } label: {
            PulseCheckboxMark(state: mark, hovered: hovered)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text("Download \(name)"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(selection == .mixed ? Text("Partially selected") : (selection == .on ? Text("Selected") : Text("Not selected")))
    }

    private var mark: PulseCheckboxMark.State {
        switch selection {
        case .on: .on
        case .off: .off
        case .mixed: .mixed
        }
    }
}

/// A small capsule showing a file's priority; clicking opens a Pulse menu of the four levels.
/// `priority` is nil for a folder whose files have different priorities.
struct FilePriorityChip: View {
    let priority: FilePriority?
    let onChange: (FilePriority) -> Void
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(hovered || open ? 1 : 0.6)
            }
            .font(Pulse.font(11, priority == .high ? .medium : .regular))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(hovered || open ? Pulse.hover : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(priority == .high ? Pulse.green.opacity(0.55) : Pulse.line2, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovered = $0 }
        .pulseMenu(isPresented: $open) {
            FilePriority.allCases.reversed().map { p in
                PulseMenuItem(title: p.displayName, symbol: p.symbolName, isChecked: p == priority, action: { onChange(p) })
            }
        }
        .accessibilityLabel(Text("Priority"))
        .accessibilityValue(Text(priority?.displayName ?? String(localized: "Mixed")))
        .accessibilityHint(Text("Opens a list of priorities"))
    }

    private var title: String {
        switch priority {
        case .high: String(localized: "High")
        case .normal: String(localized: "Normal")
        case .low: String(localized: "Low")
        case .skip: String(localized: "Skip")
        case nil: String(localized: "Mixed")
        }
    }

    private var tint: Color {
        switch priority {
        case .high: Pulse.green
        case .normal: Pulse.text2
        case .low, .skip, nil: Pulse.text3
        }
    }
}

enum FileIcon {
    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "mp4", "mkv", "mov", "avi", "m4v", "webm", "wmv": "film"
        case "mp3", "flac", "m4a", "wav", "aac", "ogg", "aiff": "music.note"
        case "jpg", "jpeg", "png", "gif", "heic", "tiff", "webp": "photo"
        case "pdf", "epub", "txt", "rtf", "md", "doc", "docx": "doc.text"
        case "zip", "rar", "7z", "gz", "tar", "xz", "bz2": "doc.zipper"
        case "iso", "dmg", "img": "externaldrive"
        case "app", "exe", "pkg", "sh", "command", "msi": "exclamationmark.triangle"
        case "srt", "ass", "vtt", "sub": "captions.bubble"
        default: "doc"
        }
    }
}
