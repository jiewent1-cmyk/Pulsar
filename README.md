# Pulsar

A native macOS system monitor for Apple Silicon (SwiftUI, no Xcode project). It shows detailed live telemetry, lets you manage processes, and cleans caches in one click.

## Build and run

Requirements: macOS 14 or later, Swift 5.9 or later (Command Line Tools are enough).

```sh
Scripts/build-app.sh            # build/Pulsar.app (release, ad-hoc signed)
Scripts/build-app.sh --open     # build and launch
Scripts/build-app.sh --install  # copy to ~/Applications
```

Check one collector without the UI:

```sh
swift build && .build/debug/Pulsar --dump cpu   # system cpu memory processes gpu disk network battery sensors soc cleaner all
```

## What it shows

| Page | Data | Source |
|-|-|-|
| Overview | CPU / memory / GPU / disk rings, load and network charts, temperatures, SoC power, battery, top processes | all collectors |
| CPU | user / system / nice / idle, per-core load (P/E), load average, processes, threads, context switches, cluster frequency | `host_processor_info`, `getloadavg`, IOReport |
| Memory | app / wired / compressed / cached, pressure, swap, page-in/out, compression rates | `host_statistics64`, `vm.swapusage`, `kern.memorystatus_*` |
| GPU | device, renderer and tiler utilization, memory in use, frequency, power | `IOAccelerator` `PerformanceStatistics`, IOReport |
| Power & battery | CPU / GPU / ANE / DRAM power, system power, SMC power rails, battery health, cycles, capacity, voltage, current, adapter | IOReport `Energy Model`, SMC, `AppleSmartBattery` |
| Sensors | every SMC and IOHID temperature, fans, power rails | AppleSMC user client, IOHIDEventSystem |
| Storage | volumes, read/write throughput and IOPS, per-process disk I/O | `IOBlockStorageDriver`, `proc_pid_rusage` |
| Network | per-interface rates, packets, addresses, Wi-Fi RSSI / noise / SNR / channel / PHY, TCP connections | interface MIB, CoreWLAN, SystemConfiguration |
| Processes | sortable table of all processes: CPU, memory footprint, threads, disk rate, nice | libproc |
| Cache cleaner | app, browser, log, Xcode, dev-tool caches, old temp files, Trash | file system scan |

## Managing resources

From the process table (right-click) or the action bar:

- **End / force end**: SIGTERM (graceful quit for apps), SIGKILL after confirmation.
- **Pause / resume**: SIGSTOP / SIGCONT, freezes a process without killing it.
- **Confine to efficiency cores**: `PRIO_DARWIN_BG`, which runs the process on E-cores with low I/O priority.
- **Scheduling priority**: nice −10…20. Raising priority, or acting on other users' processes, asks for an administrator password.
- **Free inactive memory** (`purge`) and **flush DNS cache**, both with an administrator password.

## Cache cleaning

Scanning only reads sizes. Cleaning deletes the selected items permanently, without moving them to the Trash, after a confirmation. Only items that are regenerated automatically are preselected. Every path is checked again before deletion against a fixed rule table: symlinks are never followed, and the cache roots themselves are never removed. Some locations, such as Safari's container, need Full Disk Access (System Settings → Privacy & Security).

## Notes

- Private APIs are used where no public one exists: IOReport (`libIOReport.dylib`, loaded with `dlopen`), IOHID temperature services, and the AppleSMC user client. If a later macOS removes any of them, its panel shows "—" instead of crashing.
- The app is not sandboxed, so it can read process information and cache folders.
