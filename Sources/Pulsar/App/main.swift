import Foundation

if let i = CommandLine.arguments.firstIndex(of: "--dump") {
    let section = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : "all"
    DebugDump.run(section)
    exit(0)
}
PulsarApp.main()
