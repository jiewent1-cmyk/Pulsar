import Foundation

// STUB: interface is fixed; the implementation replaces the body.
// Called from one serial background queue owned by MonitorStore; it need not be thread-safe,
// but it must not touch the main thread and must return quickly (< 50 ms typical).
final class BatteryCollector {
    init() {}
    func sample() -> BatterySnapshot { .none }
}
