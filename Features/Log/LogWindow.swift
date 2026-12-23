import AppKit
import SwiftUI
import TorrentiaDomain

/// Torrentia's own log (engine, policy, errors), newest first, with a category filter, search,
/// Save and Clear. Addresses are already redacted when lines are written.
struct LogWindow: View {
    @Environment(AppModel.self) private var app
    @State private var lines: [LogLine] = []
    @State private var category: String? = nil
    @State private var query = ""
    @State private var confirmingClear = false

    var body: some View {
        let shown = LogLine.filter(lines, category: category, query: query)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(String(localized: "Log")).font(Pulse.title).foregroundStyle(Pulse.text).accessibilityAddTraits(.isHeader)
                Spacer()
                PulsePicker(title: String(localized: "Category"), selection: $category,
                            options: [(value: String?.none, title: String(localized: "All categories"))]
                                + LogLine.categories(in: lines).map { (value: String?.some($0), title: $0.capitalized) },
                            width: 170)
                PulseTextField(prompt: String(localized: "Search"), text: $query).frame(width: 200)
                    .accessibilityLabel(Text("Search the log"))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(line.time).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3).frame(width: 64, alignment: .leading)
                            Text(line.category).font(Pulse.mono(10.5)).foregroundStyle(tint(line.category)).frame(width: 86, alignment: .leading)
                            Text(line.message).font(Pulse.mono(11.5)).foregroundStyle(Pulse.text2).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .overlay {
                if shown.isEmpty {
                    PulseEmptyState(title: String(localized: "Nothing Logged"), message: lines.isEmpty
                                    ? String(localized: "Errors, policy actions and engine notes appear here.")
                                    : String(localized: "No lines match."), symbol: "text.alignleft") { EmptyView() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .pulseCard()
            HStack(spacing: 8) {
                Text(String(localized: "\(shown.count) lines")).font(Pulse.small).foregroundStyle(Pulse.text3)
                Spacer()
                if confirmingClear {
                    Text(String(localized: "Clear the whole log?")).font(Pulse.small).foregroundStyle(Pulse.text2)
                    Button(String(localized: "Cancel")) { confirmingClear = false }
                    Button(String(localized: "Clear")) {
                        Task { await app.log.clear(); lines = []; confirmingClear = false }
                    }
                    .buttonStyle(PulseButtonStyle(kind: .destructive, compact: true))
                } else {
                    Button(String(localized: "Clear…")) { confirmingClear = true }
                    Button(String(localized: "Save…")) { save(shown) }
                }
            }
            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 480)
        .task {
            while !Task.isCancelled {
                await app.log.flush()
                let text = await app.log.contents()
                let parsed = LogLine.parse(text)
                if parsed != lines { lines = parsed }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .accessibilityIdentifier("logWindow")
    }

    private func tint(_ category: String) -> Color {
        switch category {
        case "error": Pulse.red
        case "policy", "performance": Pulse.amber
        default: Pulse.text3
        }
    }

    private func save(_ shown: [LogLine]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Torrentia Log.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = shown.reversed().map(\.raw).joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// One line of the log file: "<ISO date> [category] message".
struct LogLine: Identifiable, Equatable {
    let id: Int
    let date: Date?
    let category: String
    let message: String
    let raw: String

    var time: String { date?.formatted(date: .omitted, time: .standard) ?? "" }

    /// Parses the log, newest first.
    static func parse(_ text: String) -> [LogLine] {
        let iso = ISO8601DateFormatter()
        var result: [LogLine] = []
        for (i, raw) in text.split(whereSeparator: \.isNewline).enumerated() {
            let line = String(raw)
            guard let open = line.firstIndex(of: "["), let close = line[open...].firstIndex(of: "]") else {
                result.append(LogLine(id: i, date: nil, category: "", message: line, raw: line)); continue
            }
            let date = iso.date(from: line[..<open].trimmingCharacters(in: .whitespaces))
            let category = String(line[line.index(after: open)..<close])
            let message = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            result.append(LogLine(id: i, date: date, category: category, message: message, raw: line))
        }
        return result.reversed()
    }

    static func categories(in lines: [LogLine]) -> [String] {
        Array(Set(lines.map(\.category).filter { !$0.isEmpty })).sorted()
    }

    static func filter(_ lines: [LogLine], category: String?, query: String) -> [LogLine] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return lines.filter { ($0.category == category || category == nil) && (q.isEmpty || $0.message.localizedCaseInsensitiveContains(q)) }
    }
}
