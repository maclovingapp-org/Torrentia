import Foundation
import Observation
import Sparkle
import SwiftUI
import TorrentiaDomain

/// Sparkle's user interface, drawn by Torrentia: every update step appears as a Pulse modal in the
/// main window instead of Sparkle's stock windows. Sparkle still does the checking, signature
/// verification, download and installation.
@MainActor @Observable
final class PulseUpdateDriver: NSObject, SPUUserDriver {
    enum Stage {
        case checking
        case found(version: String, notes: [String], size: Int64?)
        case downloading(received: UInt64, expected: UInt64)
        case extracting(Double)
        case ready
        case installing
        case upToDate
        case failed(String)
    }

    private(set) var stage: Stage?
    @ObservationIgnored private var choiceReply: ((SPUUserUpdateChoice) -> Void)?
    @ObservationIgnored private var cancellation: (() -> Void)?
    @ObservationIgnored private var acknowledgement: (() -> Void)?
    /// Whether automatic checks are on; answers Sparkle's permission request without a dialog.
    @ObservationIgnored var automaticChecks: () -> Bool = { false }
    /// Asks the app to show its main window so the modal is visible.
    @ObservationIgnored var bringForward: () -> Void = {}

    var isPresented: Bool { stage != nil }

    // MARK: User actions

    func install() { reply(.install) }
    func later() { reply(.dismiss) }
    func skip() { reply(.skip) }

    func cancel() {
        cancellation?(); cancellation = nil
        reply(.dismiss)
        stage = nil
    }

    func close() {
        if choiceReply != nil { reply(.dismiss) }
        acknowledgement?(); acknowledgement = nil
        // Closing while checking or downloading stops it, so the result doesn't pop up again.
        cancellation?(); cancellation = nil
        stage = nil
    }

    private func reply(_ choice: SPUUserUpdateChoice) {
        let handler = choiceReply
        choiceReply = nil
        handler?(choice)
        if choice != .install { stage = nil }
    }

    private func show(_ new: Stage) {
        stage = new
        bringForward()
    }

    // MARK: SPUUserDriver

    nonisolated func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        nonisolated(unsafe) let reply = reply
        MainActor.assumeIsolated {
            reply(SUUpdatePermissionResponse(automaticUpdateChecks: automaticChecks(), sendSystemProfile: false))
        }
    }

    nonisolated func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        nonisolated(unsafe) let cancellation = cancellation
        MainActor.assumeIsolated {
            self.cancellation = cancellation
            show(.checking)
        }
    }

    nonisolated func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        nonisolated(unsafe) let reply = reply
        let version = appcastItem.displayVersionString
        let notes = Self.noteLines(appcastItem.itemDescription)
        let size = appcastItem.contentLength > 0 ? Int64(appcastItem.contentLength) : nil
        MainActor.assumeIsolated {
            cancellation = nil
            choiceReply = reply
            show(.found(version: version, notes: notes, size: size))
        }
    }

    nonisolated func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    nonisolated func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    nonisolated func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        nonisolated(unsafe) let acknowledgement = acknowledgement
        MainActor.assumeIsolated {
            cancellation = nil
            self.acknowledgement = acknowledgement
            show(.upToDate)
        }
    }

    nonisolated func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        nonisolated(unsafe) let acknowledgement = acknowledgement
        let message = error.localizedDescription
        MainActor.assumeIsolated {
            cancellation = nil
            self.acknowledgement = acknowledgement
            show(.failed(message))
        }
    }

    nonisolated func showDownloadInitiated(cancellation: @escaping () -> Void) {
        nonisolated(unsafe) let cancellation = cancellation
        MainActor.assumeIsolated {
            self.cancellation = cancellation
            stage = .downloading(received: 0, expected: 0)
        }
    }

    nonisolated func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        MainActor.assumeIsolated { stage = .downloading(received: 0, expected: expectedContentLength) }
    }

    nonisolated func showDownloadDidReceiveData(ofLength length: UInt64) {
        MainActor.assumeIsolated {
            if case .downloading(let received, let expected) = stage { stage = .downloading(received: received + length, expected: expected) }
        }
    }

    nonisolated func showDownloadDidStartExtractingUpdate() {
        MainActor.assumeIsolated { cancellation = nil; stage = .extracting(0) }
    }

    nonisolated func showExtractionReceivedProgress(_ progress: Double) {
        MainActor.assumeIsolated { stage = .extracting(progress) }
    }

    nonisolated func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        nonisolated(unsafe) let reply = reply
        MainActor.assumeIsolated {
            choiceReply = reply
            show(.ready)
        }
    }

    nonisolated func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        MainActor.assumeIsolated { stage = .installing }
    }

    nonisolated func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        nonisolated(unsafe) let acknowledgement = acknowledgement
        MainActor.assumeIsolated {
            acknowledgement()
            stage = nil
        }
    }

    nonisolated func showUpdateInFocus() {
        MainActor.assumeIsolated { bringForward() }
    }

    nonisolated func dismissUpdateInstallation() {
        MainActor.assumeIsolated {
            choiceReply = nil; cancellation = nil; acknowledgement = nil
            stage = nil
        }
    }

    /// The appcast's notes as plain "- " lines (Macloving writes two to six of them).
    nonisolated static func noteLines(_ html: String?) -> [String] {
        guard let html, !html.isEmpty else { return [] }
        var text = html.replacingOccurrences(of: "<li>", with: "\n- ", options: .caseInsensitive)
        text = text.replacingOccurrences(of: "<br\\s*/?>|</p>|</li>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
        return text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("- ") ? String($0.dropFirst(2)) : $0 }
            .prefix(8).map { $0 }
    }
}

/// The update modal (J3 in the design): version, notes, progress and the next step.
struct UpdateSheet: View {
    let driver: PulseUpdateDriver
    @Environment(AppModel.self) private var app

    var body: some View {
        PulseModalCard(width: 500) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                    PulseModalHeader(title: title, subtitle: subtitle)
                }
                content
            }
        }
    }

    private var title: String {
        switch driver.stage {
        case .checking: String(localized: "Checking for updates…")
        case .found(let version, _, _): String(localized: "Torrentia \(version) is ready")
        case .downloading, .extracting: String(localized: "Downloading the update")
        case .ready: String(localized: "Ready to install")
        case .installing: String(localized: "Installing…")
        case .upToDate: String(localized: "Torrentia is up to date")
        case .failed: String(localized: "The update check didn’t work")
        case nil: ""
        }
    }

    private var subtitle: String? {
        switch driver.stage {
        case .found(_, _, let size):
            String(localized: "You have \(app.version.marketing)") + (size.map { " · " + TransferFormat.bytes($0) } ?? "") + " · " + String(localized: "signed by Macloving")
        case .ready: String(localized: "Torrentia will save its state, quit, install and reopen.")
        case .upToDate: String(localized: "You have version \(app.version.marketing), the newest one.")
        case .failed(let message): message
        default: nil
        }
    }

    @ViewBuilder private var content: some View {
        switch driver.stage {
        case .checking:
            PulseDotProgress(value: 0.3, tint: Pulse.green, count: 40)
            PulseModalFooter(hint: nil) { Button(String(localized: "Cancel")) { driver.cancel() } }
        case .found(_, let notes, _):
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "What’s new")).pulseLabelStyle()
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle().fill(Pulse.green).frame(width: 5, height: 5).offset(y: -2)
                            Text(line).font(Pulse.small).foregroundStyle(Pulse.text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Pulse.field, in: RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Pulse.Radius.field, style: .continuous).strokeBorder(Pulse.fieldLine, lineWidth: 1))
            }
            PulseModalFooter(hint: nil) {
                Button(String(localized: "Skip This Version")) { driver.skip() }.buttonStyle(.pulseGhost)
                Spacer()
                Button(String(localized: "Later")) { driver.later() }
                Button(String(localized: "Install Update")) { driver.install() }
                    .buttonStyle(.pulsePrimary)
                    .keyboardShortcut(.defaultAction)
            }
        case .downloading(let received, let expected):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(String(localized: "Downloading…")).font(Pulse.small).foregroundStyle(Pulse.text2)
                    Spacer()
                    Text(expected > 0 ? "\(TransferFormat.bytes(Int64(received))) " + String(localized: "of") + " \(TransferFormat.bytes(Int64(expected)))"
                                      : TransferFormat.bytes(Int64(received)))
                        .font(Pulse.mono(11)).foregroundStyle(Pulse.text2)
                }
                PulseDotProgress(value: expected > 0 ? Double(received) / Double(expected) : 0, tint: Pulse.green, count: 56)
            }
            PulseModalFooter(hint: String(localized: "Transfers keep running while it downloads")) {
                Button(String(localized: "Cancel")) { driver.cancel() }
            }
        case .extracting(let progress):
            PulseDotProgress(value: progress, tint: Pulse.green, count: 56)
        case .ready:
            PulseModalFooter(hint: String(localized: "Transfers pause and resume after relaunch")) {
                Button(String(localized: "Later")) { driver.later() }
                Button(String(localized: "Install and Relaunch")) { driver.install() }
                    .buttonStyle(.pulsePrimary)
                    .keyboardShortcut(.defaultAction)
            }
        case .installing:
            PulseDotProgress(value: 0.8, tint: Pulse.green, count: 56)
        case .upToDate, .failed:
            PulseModalFooter(hint: nil) {
                Button(String(localized: "OK")) { driver.close() }
                    .buttonStyle(.pulsePrimary)
                    .keyboardShortcut(.defaultAction)
            }
        case nil:
            EmptyView()
        }
    }
}
