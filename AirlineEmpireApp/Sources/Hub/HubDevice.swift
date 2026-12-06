import Foundation

/// What this device can afford for the hub (docs/GAME_AUDIT_2026-10-18.md
/// §4): the memory class, read once, and whether the device is asking to
/// rest. Both are cheap, so the scene may ask about once a second.
enum HubDevice {
    /// How much of the hub a device gets.
    enum Tier: Equatable {
        /// Bloom, every stand's crew and queues walking, the full hall.
        case full
        /// No bloom, a quality step down from the start, only the focused
        /// stand's people walking and a smaller hall.
        case reduced
    }

    /// The tier for a device's physical memory, in bytes. Memory is the
    /// device-class signal iOS gives without a model table, and it follows
    /// the GPU closely enough here: the iPhone XR and SE 2 have 3 GB (about
    /// 3.0 billion bytes reported); the XS, XS Max, 11, 11 Pro and 11 Pro Max
    /// (A12, A13) have 4 GB (about 3.9 billion) — the A12/A13 GPUs the full
    /// hub's bloom and crowds are too much for (docs/HUB_HANDOFF.md, "Gate it
    /// on device class (A15+)"). Every 6 GB device reports about 5.9
    /// billion, so the line sits between 4 and 6 GB. It also takes in the
    /// 4 GB A14 and A15 phones (12, 13 mini), which lose only the extras.
    static func tier(physicalMemory: UInt64) -> Tier {
        physicalMemory < 5_000_000_000 ? .reduced : .full
    }

    /// Under 4 GB (the 3 GB devices): the scene builder also leaves out the
    /// small decor there. `-AEHubLowMemory` forces it, to see the
    /// small-device hub anywhere.
    static let isLowMemory: Bool = ProcessInfo.processInfo.physicalMemory < 3_500_000_000
        || ProcessInfo.processInfo.arguments.contains("-AEHubLowMemory")

    /// The reduced tier (`tier(physicalMemory:)`): every 3 and 4 GB device,
    /// and anything `isLowMemory` covers. Such a device skips the bloom,
    /// starts a quality step down and animates fewer people.
    static let isReduced: Bool = isLowMemory
        || tier(physicalMemory: ProcessInfo.processInfo.physicalMemory) == .reduced

    /// Hot, or saving power: nothing moves that does not have to (the idle
    /// turntable stays still).
    static var shouldRest: Bool {
        let info = ProcessInfo.processInfo
        switch info.thermalState {
        case .serious, .critical: return true
        default: return info.isLowPowerModeEnabled
        }
    }
}
