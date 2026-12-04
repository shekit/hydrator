import Foundation
import ServiceManagement

public enum LaunchAtLoginService {
    public static var isPackagedApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public static var isCurrentlyEnabled: Bool {
        guard isPackagedApp else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public static func setEnabled(_ enabled: Bool) -> Bool {
        guard isPackagedApp else { return false }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            return true
        } catch {
            NSLog("Hydrator launch-at-login update failed: \(error.localizedDescription)")
            return false
        }
    }
}
