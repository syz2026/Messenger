import Foundation

/// Thermal-awareness for sustained generation (NFR-10, R8). Generation never
/// runs in the background; under thermal pressure we cap output length so a
/// session doesn't push the device into throttling.
public enum ThermalGuard {
    public static var currentState: ProcessInfo.ThermalState {
        ProcessInfo.processInfo.thermalState
    }

    /// Reduce the output-token ceiling when the device is warm. The `state`
    /// parameter exists for tests; callers use the live default.
    public static func cappedMaxTokens(_ requested: Int,
                                       state: ProcessInfo.ThermalState = ThermalGuard.currentState) -> Int {
        switch state {
        case .critical: return min(requested, 96)
        case .serious: return min(requested, 160)
        default: return requested
        }
    }
}
