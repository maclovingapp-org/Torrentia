import AppKit
import Foundation
import QuartzCore
import os
import TorrentiaDomain

/// Launch-argument hooks that put the real app into a given state for visual QA and
/// screenshots. Only active with `--qa-mode`; they drive the same code paths as the UI.
///
///   --qa-window-size 1100x700      resize the main window
///   --qa-add-url <url>             add a torrent from a URL without the review sheet (repeatable)
///   --qa-add-magnet <magnet>       add a magnet without the review sheet (repeatable)
///   --qa-select <name substring>   select the matching torrent (repeatable → multi-selection)
///   --qa-inspector <tab>           overview|activity|files|peers|trackers|pieces|options
///   --qa-hide-inspector
///   --qa-present <what>            add-url:<url> | magnet | remove | remove-data | onboarding[:step] | folder
///   --qa-window <id>               activity | rss | creator | network-health | help
///   --qa-settings <section>        open Settings at a section
///   --qa-play <file substring>     start a preview of a file in the selected torrent
///   --qa-sidebar <filter>          select a status filter
///   --qa-search <text>
///   --qa-rss-feed <url>            add an RSS feed and a sample rule
@MainActor
enum QAAutomation {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--qa-mode") }
    static var requestedSettingsSection: SettingsSection? {
        settingsSectionOverride ?? value("--qa-settings").flatMap(SettingsSection.init(rawValue:))
    }
    static var onboardingStep: Int? {
        if let o = onboardingStepOverride { return o }
        guard let p = value("--qa-present"), p.hasPrefix("onboarding") else { return nil }
        return Int(p.split(separator: ":").last ?? "") ?? 0
    }

    static func values(_ flag: String) -> [String] {
        let args = ProcessInfo.processInfo.arguments
        return args.indices.filter { args[$0] == flag && $0 + 1 < args.count }.map { args[$0 + 1] }
    }
    static func value(_ flag: String) -> String? { values(flag).first }

    /// Live commands for visual QA (`script/tools/qa.swift "<command>"`). Only in QA mode.
    static func listen(_ app: AppModel) {
        guard isEnabled else { return }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.macloving.torrentia.QA"), object: nil, queue: .main) { note in
            guard let command = note.object as? String else { return }
            MainActor.assumeIsolated { perform(command, app: app) }
        }
    }

    static func perform(_ command: String, app: AppModel) {
        NSApp.activate()
        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first ?? "", arg = parts.count > 1 ? parts[1] : ""
        switch verb {
        case "inspector":
            if let tab = InspectorTab(rawValue: arg) { app.inspectorTab = tab; app.isInspectorPresented = true }
        case "hide-inspector": app.isInspectorPresented = false
        case "select":
            let ids = arg.split(separator: "|").flatMap { s in app.store.rows.values.filter { $0.name.localizedCaseInsensitiveContains(String(s)) }.map(\.id) }
            app.store.selection = Set(ids)
        case "select-none": app.store.selection = []
        case "sidebar": if let f = StatusFilter(rawValue: arg) { app.store.sidebar = .status(f) }
        case "search": app.store.searchText = arg
        case "density": app.settings.rowDensity = arg == "compact" ? .compact : .comfortable
        case "dismiss":
            app.presentedSheet = nil; app.removalRequest = nil; app.showOnboarding = false
            for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        case "present":
            switch arg {
            case "magnet": app.presentedSheet = .addMagnet
            case "folder": app.presentedSheet = .chooseFolder
            case "remove", "remove-data":
                let rows = app.store.selectedRows
                app.removalRequest = RemovalRequest(torrentIDs: rows.map(\.id), deleteData: arg == "remove-data", names: rows.map(\.name),
                                                    destinations: Array(Set(rows.map(\.snapshot.savePath))), totalBytes: rows.reduce(0) { $0 + $1.snapshot.doneBytes })
            case let a where a.hasPrefix("add-url:"):
                if let url = URL(string: String(a.dropFirst("add-url:".count))) { app.add.fetch(url, origin: .user) }
            case let a where a.hasPrefix("onboarding"):
                onboardingStepOverride = Int(a.split(separator: ":").last ?? "") ?? 0
                app.showOnboarding = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { app.showOnboarding = true }
            default: break
            }
        case "window": app.openWindowAction?(arg)
        case "close-windows":
            for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(WindowID.main) != true && window.isVisible && window.level == .normal {
                window.close()
            }
        case "settings":
            settingsSectionOverride = SettingsSection(rawValue: arg)
            NotificationCenter.default.post(name: .qaSettingsSection, object: arg)
            app.openSettingsAction?()
        case "play":
            if let id = app.store.selection.first {
                Task {
                    if let file = await app.engine.files(id)?.first(where: { $0.path.localizedCaseInsensitiveContains(arg) }) {
                        await app.player.play(torrent: id, file: file)
                    }
                }
            }
        case "stop-player": app.player.stop()
        case "limit":
            app.settings.engine.downloadLimit = (Int(arg) ?? 0) * 1000
        case "alt-speed": app.settings.engine.alternativeSpeedsEnabled = arg == "on"
        case "banner":
            app.showBanner(Banner(id: "qa-banner", kind: .error, title: String(localized: "Torrentia can’t write to the download folder"),
                                  message: String(localized: "Access to the folder for “Sample Collection” was denied. Choose the folder again to grant access."),
                                  actions: [Banner.Action(title: String(localized: "Choose Folder…"), id: "choose-folder")]))
        case "rss-feed":
            if let url = URL(string: arg), (try? app.rss.addFeed(url: url, name: "Fixture Feed")) != nil {
                app.rss.saveRule(AutomationRule(name: "Weekly Show 1080p", isEnabled: false, matchKind: .glob,
                                                pattern: "Weekly Show*", qualities: ["1080p", "2160p"]))
            }
        case "rss-rule": rssShowRule = true
        case "dump-header":
            ScrollBenchmark.dumpHeader()
        case "confirm-removal":
            if let request = app.removalRequest { app.performRemoval(request) }
        case "scroll-bench": ScrollBenchmark.run(output: app.environment.stateDirectory.appendingPathComponent("qa-scroll-bench.json"))
        case "remote":
            app.settings.remote.isEnabled = arg == "on"
        default: break
        }
    }

    nonisolated(unsafe) static var onboardingStepOverride: Int?
    nonisolated(unsafe) static var rssShowRule = false
    nonisolated(unsafe) static var settingsSectionOverride: SettingsSection?

    static func run(_ app: AppModel) async {
        guard isEnabled else { return }
        listen(app)
        if let filter = value("--qa-sidebar").flatMap(StatusFilter.init(rawValue:)) { app.store.sidebar = .status(filter) }
        for url in values("--qa-add-url").compactMap(URL.init(string:)) { app.add.fetch(url, origin: .watchedFolder) }
        for magnet in values("--qa-add-magnet") {
            if let link = try? MagnetLink(parsing: magnet) { app.add.addMagnet(link, origin: .watchedFolder) }
        }
        if let feed = value("--qa-rss-feed"), let url = URL(string: feed) {
            if app.rss.feeds.isEmpty, (try? app.rss.addFeed(url: url, name: "Fixture Feed")) != nil {
                app.rss.saveRule(AutomationRule(name: "Weekly Show 1080p", isEnabled: false, matchKind: .glob,
                                                pattern: "Weekly Show*", qualities: ["1080p", "2160p"]))
            }
        }
        // Give additions a moment to land before selecting.
        let selections = values("--qa-select")
        if !selections.isEmpty || value("--qa-play") != nil {
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                app.refreshNow()
                if selections.allSatisfy({ s in app.store.rows.values.contains { $0.name.localizedCaseInsensitiveContains(s) } }) { break }
            }
            let ids = selections.flatMap { s in app.store.rows.values.filter { $0.name.localizedCaseInsensitiveContains(s) }.map(\.id) }
            app.store.selection = Set(ids)
        }
        if let tab = value("--qa-inspector").flatMap(InspectorTab.init(rawValue:)) {
            app.inspectorTab = tab
            app.isInspectorPresented = true
        }
        if ProcessInfo.processInfo.arguments.contains("--qa-hide-inspector") { app.isInspectorPresented = false }
        if let search = value("--qa-search") { app.store.searchText = search }
        if let name = value("--qa-play"), let id = app.store.selection.first {
            for _ in 0..<40 {
                if let file = await app.engine.files(id)?.first(where: { $0.path.localizedCaseInsensitiveContains(name) }) {
                    await app.player.play(torrent: id, file: file)
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        if let present = value("--qa-present") {
            switch present {
            case "magnet": app.presentedSheet = .addMagnet
            case "folder": app.presentedSheet = .chooseFolder
            case "remove", "remove-data":
                app.requestRemoval(deleteData: present == "remove-data")
                if app.removalRequest == nil, !app.store.selection.isEmpty {
                    let rows = app.store.selectedRows
                    app.removalRequest = RemovalRequest(torrentIDs: rows.map(\.id), deleteData: false, names: rows.map(\.name),
                                                        destinations: rows.map(\.snapshot.savePath), totalBytes: 0)
                }
            case let p where p.hasPrefix("add-url:"):
                if let url = URL(string: String(p.dropFirst("add-url:".count))) { app.add.fetch(url, origin: .user) }
            case let p where p.hasPrefix("onboarding"):
                app.showOnboarding = true
            default: break
            }
        }
        if let window = value("--qa-window") { app.openWindowAction?(window) }
        if requestedSettingsSection != nil { app.openSettingsAction?() }
    }
}


/// Measures frame pacing while scrolling the transfer list from top to bottom and back
/// (`qa "scroll-bench"`). A display link drives the scroll one step per frame; when the main
/// thread is too busy to render, callbacks are missed and the gap shows up as a long frame.
/// Results go to `qa-scroll-bench.json` in the state directory.
@MainActor
final class ScrollBenchmark: NSObject {
    private static var current: ScrollBenchmark?
    private let scrollView: NSScrollView
    private let output: URL
    private let duration: CFTimeInterval = 8
    private var link: CADisplayLink?
    private var timestamps: [CFTimeInterval] = []
    private var nominal: CFTimeInterval = 1.0 / 60
    private var start: CFTimeInterval = 0
    private var startOrigin = NSPoint.zero
    /// Holds off App Nap for the run. The scripts launch the app in the background, where
    /// after about a minute macOS throttles it; a user scrolling has it frontmost, unthrottled.
    private var activity: NSObjectProtocol?

    private init(scrollView: NSScrollView, output: URL) {
        self.scrollView = scrollView
        self.output = output
    }

    static func run(output: URL) {
        guard current == nil else { return }
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true }
        guard let table = window?.contentView.flatMap({ firstTable(in: $0) }), let scroll = table.enclosingScrollView else {
            try? Data(#"{"error":"no table"}"#.utf8).write(to: output)
            return
        }
        let bench = ScrollBenchmark(scrollView: scroll, output: output)
        bench.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "QA scroll benchmark")
        current = bench
        // Start from the top while keeping the horizontal position (content insets make the
        // resting origin negative).
        bench.startOrigin = NSPoint(x: scroll.contentView.bounds.origin.x, y: -scroll.contentInsets.top)
        scroll.contentView.scroll(to: bench.startOrigin)
        let link = scroll.displayLink(target: bench, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        bench.link = link
    }

    static func dumpHeader() {
        let log = Logger(subsystem: "com.macloving.torrentia", category: "qa")
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(WindowID.main) == true }
        guard let table = window?.contentView.flatMap({ firstTable(in: $0) }) else { log.notice("DUMP no table"); return }
        var chain: [String] = []
        var v: NSView? = table.headerView
        while let view = v, chain.count < 8 { chain.append("\(type(of: view)) \(NSStringFromRect(view.frame)) layer=\(view.wantsLayer)"); v = view.superview }
        log.notice("DUMP header chain: \(chain.joined(separator: " <- "), privacy: .public)")
        log.notice("DUMP style=\(table.style.rawValue) intercell=\(NSStringFromSize(table.intercellSpacing)) grid=\(table.gridStyleMask.rawValue) corner=\(String(describing: table.cornerView.map { type(of: $0) }), privacy: .public)")
        if table.numberOfRows > 0, let rowView = table.rowView(atRow: 0, makeIfNecessary: false) {
            var cls: [String] = []; var c: AnyClass? = type(of: rowView)
            while let k = c, cls.count < 6 { cls.append(NSStringFromClass(k)); c = class_getSuperclass(k) }
            log.notice("DUMP3 row class chain \(cls.joined(separator: " : "), privacy: .public) frame \(NSStringFromRect(rowView.frame), privacy: .public) rowHeight \(table.rowHeight) intercell \(NSStringFromSize(table.intercellSpacing), privacy: .public) usesAutoHeights \(table.usesAutomaticRowHeights)")
            func describe(_ v: NSView, _ depth: Int) -> [String] {
                var out = [String(repeating: "  ", count: depth) + "\(type(of: v)) \(NSStringFromRect(v.frame)) hidden=\(v.isHidden)"]
                if depth < 3 { for s in v.subviews { out += describe(s, depth + 1) } }
                return out
            }
            for line in describe(rowView, 0) { log.notice("DUMP3 \(line, privacy: .public)") }
        }
        if let header = table.headerView {
            log.notice("DUMP header subviews: \(header.subviews.map { "\(type(of: $0)) \(NSStringFromRect($0.frame))" }.joined(separator: ", "), privacy: .public) sublayers=\(header.layer?.sublayers?.count ?? -1)")
            if let scroll = table.enclosingScrollView {
                func describe(_ v: NSView, _ depth: Int) -> [String] {
                    let layers = (v.layer?.sublayers ?? []).map { "\(type(of: $0)) \(NSStringFromRect($0.frame)) bg=\($0.backgroundColor != nil) h=\($0.isHidden)" }
                    var out = [String(repeating: "  ", count: depth) + "\(type(of: v)) \(NSStringFromRect(v.frame)) hidden=\(v.isHidden) layers=[\(layers.joined(separator: "; "))]"]
                    if depth < 4 { for s in v.subviews { out += describe(s, depth + 1) } }
                    return out
                }
                for sub in scroll.subviews where !(sub is NSClipView && sub.frame.height > 100) {
                    for line in describe(sub, 0) { log.notice("DUMP2 \(line, privacy: .public)") }
                }
                log.notice("DUMP scroll subviews: \(scroll.subviews.map { "\(type(of: $0)) \(NSStringFromRect($0.frame))" }.joined(separator: ", "), privacy: .public) insets=\(String(describing: scroll.contentInsets), privacy: .public)")
            }
        }
    }

    private static func firstTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for sub in view.subviews { if let found = firstTable(in: sub) { return found } }
        return nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        if start == 0 {
            start = link.timestamp
            nominal = max(1.0 / 240, link.targetTimestamp - link.timestamp)
        }
        timestamps.append(link.timestamp)
        let phase = (link.timestamp - start) / duration
        let travel = max(0, (scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.height
                             + scrollView.contentInsets.top + scrollView.contentInsets.bottom)
        let y = startOrigin.y + travel * (phase < 0.5 ? phase * 2 : max(0, (1 - phase) * 2))
        scrollView.contentView.scroll(to: NSPoint(x: startOrigin.x, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        if phase >= 1 { finish(travel: travel) }
    }

    private func finish(travel: CGFloat) {
        link?.invalidate()
        link = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        let intervals = zip(timestamps.dropFirst(), timestamps).map { $0 - $1 }.sorted()
        func percentile(_ p: Double) -> Double {
            intervals.isEmpty ? 0 : intervals[min(intervals.count - 1, Int(Double(intervals.count - 1) * p))] * 1000
        }
        let long = intervals.filter { $0 > nominal * 1.5 }
        let result: [String: Any] = [
            "frames": timestamps.count,
            "durationSeconds": (timestamps.last ?? 0) - (timestamps.first ?? 0),
            "nominalFrameMs": nominal * 1000,
            "p50FrameMs": percentile(0.5),
            "p95FrameMs": percentile(0.95),
            "p99FrameMs": percentile(0.99),
            "maxFrameMs": (intervals.last ?? 0) * 1000,
            "longFrames": long.count,
            "missedFrames": long.reduce(0) { $0 + Int(($1 / nominal).rounded()) - 1 },
            "scrollDistancePoints": Double(travel) * 2,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
            try? data.write(to: output)
            Logger(subsystem: "com.macloving.torrentia", category: "qa")
                .notice("scroll-bench \(String(decoding: data, as: UTF8.self), privacy: .public)")
        }
        Self.current = nil
    }
}
