import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#endif

private var observers: [NSObjectProtocol] = []

func currentDeviceInfo() -> DeviceInfo {
    var info = DeviceInfo()
    #if os(iOS)
    info.platform = "ios"
    #elseif os(tvOS)
    info.platform = "tvos"
    #elseif os(macOS)
    info.platform = "macos"
    #endif
    let v = ProcessInfo.processInfo.operatingSystemVersion
    info.osVersion = v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)" : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    info.appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    info.locale = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
    if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
        info.deviceModel = "Simulator \(sim)"
    } else {
        info.deviceModel = hardwareModel()
    }
    return info
}

private func hardwareModel() -> String? {
    #if os(macOS)
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return nil }
    return String(cString: buf)
    #else
    var u = utsname(); uname(&u)
    return withUnsafePointer(to: &u.machine) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
    }
    #endif
}

func bindLifecycle(_ engine: Engine) {
    let nc = NotificationCenter.default
    #if os(iOS) || os(tvOS)
    observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
        engine.appDidBecomeActive()
    })
    observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
        // Ask for a little background time so the last batch can finish sending.
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "smallharbor.flush") {
            UIApplication.shared.endBackgroundTask(task)
        }
        engine.appDidEnterBackground {
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    })
    #elseif os(macOS)
    observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
        engine.appDidBecomeActive()
    })
    observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { _ in
        engine.appDidEnterBackground()
    })
    #endif
}
