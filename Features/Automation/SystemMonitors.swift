import AppKit
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import Network

/// Holds the narrowest power assertion (prevent *idle* system sleep, display may sleep)
/// only while downloads are active, and releases it immediately afterwards.
@MainActor
final class SleepAssertion {
    private var assertionID: IOPMAssertionID = 0
    private(set) var isHeld = false

    func set(_ hold: Bool, reason: String) {
        if hold == isHeld { return }
        if hold {
            let status = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &assertionID)
            isHeld = status == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            isHeld = false
        }
    }

    deinit {
        if isHeld { IOPMAssertionRelease(assertionID) }
    }
}

/// Observes Low Power Mode, thermal state and the power source.
@MainActor
final class PowerMonitor {
    private(set) var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    private(set) var thermalState = ProcessInfo.processInfo.thermalState
    private(set) var isOnBattery = PowerMonitor.readOnBattery()
    var onChange: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var runLoopSource: CFRunLoopSource?

    func start() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode) }
        runLoopSource = nil
    }

    private func refresh() {
        let low = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermal = ProcessInfo.processInfo.thermalState
        let battery = Self.readOnBattery()
        guard low != isLowPowerMode || thermal != thermalState || battery != isOnBattery else { return }
        isLowPowerMode = low; thermalState = thermal; isOnBattery = battery
        onChange?()
    }

    static func readOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }

    var isUnderThermalPressure: Bool { thermalState == .serious || thermalState == .critical }
}

/// Watches volumes mounting/unmounting and network interfaces (for VPN-only mode).
@MainActor
final class SystemEventsMonitor {
    var onVolumeUnmounted: ((URL) -> Void)?
    var onVolumeMounted: ((URL) -> Void)?
    var onInterfacesChanged: (() -> Void)?
    var onWake: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var pathMonitor: NWPathMonitor?

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { if let url { self?.onVolumeUnmounted?(url) } }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { if let url { self?.onVolumeMounted?(url) } }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onWake?() }
        })
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.onInterfacesChanged?() }
        }
        monitor.start(queue: DispatchQueue(label: "com.macloving.torrentia.path-monitor"))
        pathMonitor = monitor
    }

    func stop() {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        pathMonitor?.cancel()
        pathMonitor = nil
    }
}
