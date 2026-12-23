import SwiftUI
import TorrentiaDomain
import TorrentiaEngine
import UniformTypeIdentifiers

struct CreateTorrentView: View {
    @Environment(AppModel.self) private var app
    @State private var source: URL?
    @State private var request = TorrentCreationRequest(sourcePath: "")
    @State private var trackersText = ""
    @State private var webSeedsText = ""
    @State private var excludesText = TorrentCreationRequest(sourcePath: "").excludePatterns.joined(separator: ", ")
    @State private var progress: TorrentCreator.Progress?
    @State private var task: Task<Void, Never>?
    @State private var result: TorrentCreationResult?
    @State private var error: String?
    @State private var seedAfterSaving = true
    @State private var savedURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 20) {
                sourceColumn
                    .frame(width: 210)
                ScrollView {
                    optionsColumn
                        .padding(.bottom, 4)
                }
                .scrollIndicators(.automatic)
                .disabled(task != nil)
            }
            .padding([.horizontal, .top], 24)
            .frame(maxHeight: .infinity, alignment: .top)

            Rectangle().fill(Pulse.line).frame(height: 1)
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 680, height: 720)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("creator")
        .onAppear {
            // UI tests can't drive the sandbox's out-of-process open panel safely, so in QA
            // mode `--qa-creator-sample` preselects generated content inside the container.
            if source == nil, QAAutomation.isEnabled, ProcessInfo.processInfo.arguments.contains("--qa-creator-sample"),
               let url = try? QAFixtures.creatorSample(in: app.environment.stateDirectory) {
                source = url
                request.sourcePath = url.path
            }
        }
    }

    // MARK: Source and state card

    private var sourceColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            stateCard
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: source.map { $0.hasDirectoryPath ? "folder.fill" : "doc.fill" } ?? "questionmark.folder")
                        .font(.system(size: 11))
                        .foregroundStyle(Pulse.text2)
                        .accessibilityHidden(true)
                    Text(source?.lastPathComponent ?? String(localized: "No file or folder chosen"))
                        .font(Pulse.body)
                        .foregroundStyle(source == nil ? Pulse.text3 : Pulse.text)
                        .lineLimit(2).truncationMode(.middle)
                }
                if let result {
                    Text(String(localized: "\(result.metadata.visibleFiles.count) file(s) · \(TransferFormat.bytes(result.metadata.totalSize))"))
                        .font(Pulse.caption).foregroundStyle(Pulse.text3)
                } else if let source {
                    Text(source.deletingLastPathComponent().path)
                        .font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
                        .lineLimit(1).truncationMode(.head)
                }
            }
            Button(source == nil ? String(localized: "Choose…") : String(localized: "Choose Another…")) {
                if let url = OpenPanels.chooseFileOrFolder(message: String(localized: "Choose what to share")) {
                    source = url
                    request.sourcePath = url.path
                    result = nil
                    error = nil
                    Task { _ = try? await app.bookmarks.remember(url, role: .creationSource) }
                }
            }
            .buttonStyle(PulseButtonStyle(kind: .secondary, compact: true))
            .disabled(task != nil)
            .accessibilityIdentifier("creator.chooseSource")
        }
    }

    private enum Phase { case idle, hashing, done, failed }

    private var phase: Phase {
        if task != nil { return .hashing }
        if result != nil { return .done }
        if error != nil { return .failed }
        return .idle
    }

    private var stateCard: some View {
        let phase = phase
        let tint: Color = switch phase {
        case .idle: Pulse.paused
        case .hashing, .done: Pulse.green
        case .failed: Pulse.red
        }
        let title: String = switch phase {
        case .idle: source == nil ? String(localized: "Choose a source") : String(localized: "Ready")
        case .hashing: String(localized: "Hashing")
        case .done: String(localized: "Created")
        case .failed: String(localized: "Not created")
        }
        let symbol: String = switch phase {
        case .idle: "circle.dashed"
        case .hashing: "number"
        case .done: "checkmark.seal.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
        let fraction: Double = switch phase {
        case .hashing: progress?.fraction ?? 0
        case .done: 1
        default: 0
        }
        let caption: String = switch phase {
        case .idle: source == nil ? String(localized: "Pick a file or folder you own") : String(localized: "Press Create to start hashing")
        case .hashing:
            if let progress, progress.totalPieces > 0 {
                String(localized: "Hashing \(progress.piecesHashed) of \(progress.totalPieces) pieces")
            } else {
                String(localized: "Reading files…")
            }
        case .done: String(localized: "Validated and ready to save")
        case .failed: String(localized: "Nothing was saved")
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(Pulse.font(13.5))
                Spacer()
                Image(systemName: symbol).font(.system(size: 11)).opacity(0.85)
            }
            .foregroundStyle(.white)
            Spacer(minLength: 6)
            VStack(alignment: .leading, spacing: 6) {
                LCDText(text: "\(Int((fraction * 100).rounded(.down)))%", size: 46, color: .white)
                Text(caption).font(Pulse.font(11, .light)).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            PulseDotProgress(value: fraction, tint: .white, count: 22, dot: 4)
                .accessibilityIdentifier(phase == .hashing ? "creator.progress" : "")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 210, height: 200)
        .background(StateCardBackground(tint: tint))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title), \(caption)"))
    }

    // MARK: Options

    private var optionsColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Create torrent")).font(Pulse.title).foregroundStyle(Pulse.text)
                    .accessibilityAddTraits(.isHeader)
                Text(String(localized: "Share a file or folder you own.")).font(Pulse.small).foregroundStyle(Pulse.text2)
            }

            PulseGroup(title: String(localized: "Format")) {
                PulseRow(title: String(localized: "Format"), hint: request.version.title) {
                    PulseSegmented(selection: $request.version,
                                   options: [(.v1, "v1"), (.hybrid, String(localized: "Hybrid")), (.v2, "v2")], compact: true)
                        .accessibilityLabel(Text("Format"))
                }
                PulseRow(title: String(localized: "Piece size")) {
                    PulsePicker(title: String(localized: "Piece size"), selection: $request.pieceSize,
                                options: [(0, String(localized: "Automatic"))]
                                    + TorrentCreationRequest.pieceSizeChoices.map { ($0, TransferFormat.bytes(Int64($0))) },
                                width: 150)
                }
                Toggle(isOn: $request.isPrivate) {
                    Text(String(localized: "Private torrent"))
                    Text(String(localized: "Disables DHT, PEX and local discovery; peers come only from trackers."))
                        .font(Pulse.caption).foregroundStyle(Pulse.text3)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Trackers · one per line")).pulseLabelStyle().padding(.leading, 4)
                CreatorTextBox(text: $trackersText, minHeight: 84, accessibilityLabel: String(localized: "Trackers"))
                Text(String(localized: "A blank line starts a new tier.")).font(Pulse.caption).foregroundStyle(Pulse.text3).padding(.leading, 4)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Web seeds · one per line")).pulseLabelStyle().padding(.leading, 4)
                CreatorTextBox(text: $webSeedsText, minHeight: 44, accessibilityLabel: String(localized: "Web seeds"))
            }

            PulseGroup(title: String(localized: "Files")) {
                Toggle(String(localized: "Include hidden files"), isOn: $request.includeHiddenFiles)
                PulseRow(title: String(localized: "Exclude"), hint: String(localized: "Comma-separated patterns, matched against names and paths.")) {
                    PulseTextField(prompt: ".DS_Store, *.part", text: $excludesText, monospaced: true)
                        .frame(width: 200)
                        .accessibilityLabel(Text("Exclude"))
                }
            }

            PulseGroup(title: String(localized: "Details")) {
                PulseRow(title: String(localized: "Comment")) {
                    PulseTextField(prompt: String(localized: "Optional"), text: $request.comment).frame(width: 220)
                        .accessibilityLabel(Text("Comment"))
                }
                PulseRow(title: String(localized: "Source"), hint: String(localized: "Some private trackers ask for this.")) {
                    PulseTextField(prompt: String(localized: "Optional"), text: $request.source).frame(width: 220)
                        .accessibilityLabel(Text("Source"))
                }
                Toggle(String(localized: "Include creation date"), isOn: $request.includeCreationDate)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(Pulse.small).foregroundStyle(Pulse.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result {
                HStack(spacing: 8) {
                    Label(String(localized: "Created and validated: \(result.metadata.visibleFiles.count) file(s), \(TransferFormat.bytes(result.metadata.totalSize)), \(result.metadata.protocolVersion.displayName)"),
                          systemImage: "checkmark.seal.fill")
                        .font(Pulse.small).foregroundStyle(Pulse.green)
                        .lineLimit(1)
                        .accessibilityIdentifier("creator.result")
                    if let v1 = result.metadata.infoHashes.v1 {
                        Text(v1).font(Pulse.mono(10.5)).foregroundStyle(Pulse.text3)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }
            HStack(spacing: 12) {
                Toggle(String(localized: "Start seeding after saving"), isOn: $seedAfterSaving)
                    .fixedSize()
                Spacer(minLength: 12)
                if task != nil {
                    Button(String(localized: "Cancel")) { task?.cancel() }
                        .accessibilityIdentifier("creator.cancel")
                } else if result == nil {
                    Button(String(localized: "Create")) { create() }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(source == nil)
                        .accessibilityIdentifier("creator.create")
                }
                if task != nil || result != nil {
                    Button(String(localized: "Save .torrent…")) { if let result { save(result) } }
                        .buttonStyle(.pulsePrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(result == nil)
                        .accessibilityIdentifier("creator.save")
                }
            }
        }
    }

    private func create() {
        guard source != nil else { return }
        error = nil
        result = nil
        var r = request
        r.trackers = TorrentCreationRequest.parseTrackerTiers(trackersText)
        r.webSeeds = webSeedsText.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        r.excludePatterns = excludesText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        progress = TorrentCreator.Progress(piecesHashed: 0, totalPieces: 0)
        task = Task {
            do {
                let created = try await TorrentCreator.create(r) { p in
                    Task { @MainActor in progress = p }
                }
                result = created
            } catch EngineError.cancelled {
                error = String(localized: "Cancelled. Nothing was saved.")
            } catch let e {
                error = e.localizedDescription
            }
            task = nil
        }
    }

    private func save(_ result: TorrentCreationResult) {
        let name = (source?.lastPathComponent ?? "Torrent") + ".torrent"
        guard let url = OpenPanels.save(data: result.torrentData, suggestedName: name, type: OpenPanels.torrentType) else { return }
        savedURL = url
        guard seedAfterSaving, let source else { return }
        Task {
            var options = AddTorrentOptions(savePath: source.deletingLastPathComponent().path)
            options.sourceDescription = String(localized: "Created in Torrentia")
            await app.bookmarks.accessCovering(path: source.path)
            _ = try? await app.bookmarks.remember(source.deletingLastPathComponent(), role: .creationSource)
            do {
                let id = try await app.engine.add(.torrentFile(result.torrentData), options: options)
                app.store.selection = [id]
            } catch let e {
                error = e.localizedDescription
            }
        }
    }
}

/// A multi-line Pulse text box for URL lists: mono text in the field look, green ring when focused.
private struct CreatorTextBox: View {
    @Binding var text: String
    var minHeight: CGFloat
    let accessibilityLabel: String
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous)
        TextEditor(text: $text)
            .font(Pulse.mono(11.5))
            .foregroundStyle(Pulse.text)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .writingToolsBehavior(.disabled)
            .autocorrectionDisabled()
            .focused($focused)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(minHeight: minHeight)
            .background(Pulse.field, in: shape)
            .overlay(shape.strokeBorder(focused ? Pulse.green : (hovered ? Pulse.line2.opacity(1.8) : Pulse.fieldLine), lineWidth: focused ? 1.5 : 1))
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: focused)
            .accessibilityLabel(Text(accessibilityLabel))
    }
}
