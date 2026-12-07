import Foundation

// STUB: interface is fixed; the implementation replaces the body.
// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class SoCPowerCollector {
    init() {}
    /// Apple Silicon power (CPU/GPU/ANE/DRAM) and cluster frequencies via IOReport,
    /// averaged over the interval since the previous call. Returns .empty on Intel.
    func sample() -> SoCPowerSnapshot { .empty }
}
