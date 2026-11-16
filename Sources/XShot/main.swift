import AppKit

if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
    let out = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : NSTemporaryDirectory()
    exit(SelfTest.run(outputDir: URL(fileURLWithPath: out)) ? 0 : 1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
