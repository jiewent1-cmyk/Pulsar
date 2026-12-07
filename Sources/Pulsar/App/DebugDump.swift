import Foundation

/// `Pulsar --dump <section>` prints collector output and exits, for checking collectors
/// without the UI. Sections: system cpu memory processes gpu disk network battery sensors soc cleaner all
enum DebugDump {
    static func run(_ section: String) {
        func twice<T>(_ make: () -> T, _ sample: (T) -> Any) {
            let c = make()
            _ = sample(c)
            Thread.sleep(forTimeInterval: 1.0)
            dump(sample(c))
        }
        let all = section == "all"
        if all || section == "system" { dump(SystemInfoProvider.load()) }
        if all || section == "cpu" { twice(CPUCollector.init) { $0.sample() } }
        if all || section == "memory" { twice(MemoryCollector.init) { $0.sample() } }
        if all || section == "processes" {
            let c = ProcessCollector()
            _ = c.sample()
            Thread.sleep(forTimeInterval: 1.0)
            let list = c.sample().sorted { $0.cpu > $1.cpu }
            print("process count: \(list.count)")
            for p in list.prefix(15) { dump(p) }
        }
        if all || section == "gpu" { twice(GPUCollector.init) { $0.sample() } }
        if all || section == "disk" {
            let c = DiskCollector()
            _ = c.sampleIO()
            Thread.sleep(forTimeInterval: 1.0)
            dump(c.sampleIO())
            dump(c.volumes())
        }
        if all || section == "network" { twice(NetworkCollector.init) { $0.sample() } }
        if all || section == "battery" { dump(BatteryCollector().sample()) }
        if all || section == "sensors" { twice(SensorCollector.init) { $0.sample() } }
        if all || section == "soc" { twice(SoCPowerCollector.init) { $0.sample() } }
        if all || section == "cleaner" {
            let sem = DispatchSemaphore(value: 0)
            Task {
                let cats = await CacheCleaner().scan { print("scanning:", $0) }
                for c in cats {
                    print("\(c.id)  \(c.name)  risk=\(c.risk)  items=\(c.items.count)  size=\(ByteCountFormatter.string(fromByteCount: Int64(c.totalSize), countStyle: .file))  denied=\(c.accessDenied)")
                    for i in c.items.prefix(5) { print("    \(i.size)\t\(i.url.path)") }
                }
                sem.signal()
            }
            sem.wait()
        }
    }
}
