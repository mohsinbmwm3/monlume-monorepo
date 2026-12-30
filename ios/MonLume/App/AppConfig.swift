import Foundation

/// Build-time and launch-time switches. No secrets here.
enum AppConfig {
    /// Real financial data entry stays OFF until the owner approves the vault recovery policy and migration rollout
    /// (see docs/SECURITY.md, "Release gates"). Debug builds can opt in for testing with fictional data by launching
    /// with `-MonLumeVaultTesting`. Release builds ignore the argument, so there is no local bypass.
    static var realDataEntryEnabled: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-MonLumeVaultTesting")
        #else
        return false
        #endif
    }
    static let vaultID = "primary"
}
