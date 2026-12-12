import AppKit

let arguments = CommandLine.arguments

func argument(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1),
          !arguments[index + 1].hasPrefix("--") else { return nil }
    return arguments[index + 1]
}

// Hidden developer flags, used by CI, the build tooling and anyone who wants
// to check the app without a keyboard. All of them except --toggle run in a
// throwaway environment and never touch the user's settings, recents,
// favorites, cache, clipboard or Desktop.
if arguments.contains("--toggle") {
    exit(DevTools.sendToggle())
}

let devFlags = ["--smoke-test", "--dump-icons", "--snapshot"]
if arguments.contains(where: { devFlags.contains($0) }) || (arguments.contains("--timings") && !arguments.contains("--app")) {
    AppEnvironment.current = .isolated()
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    var status: Int32 = 2
    if arguments.contains("--smoke-test") {
        status = DevTools.runSmokeTest(live: arguments.contains("--live"))
    } else if let directory = argument(after: "--dump-icons") {
        status = DevTools.dumpIcons(to: directory)
    } else if let directory = argument(after: "--snapshot") {
        let query = arguments.drop(while: { $0 != "--snapshot" }).dropFirst(2).first { !$0.hasPrefix("--") }
        status = DevTools.snapshot(to: directory, query: query ?? "thumbs up", dark: arguments.contains("--dark"))
    } else if arguments.contains("--timings") {
        status = DevTools.runTimings(query: argument(after: "--timings") ?? "thumbs up")
    } else {
        print("usage: Zing [--smoke-test [--live]] [--toggle] [--timings [query]] [--dump-icons <dir>] [--snapshot <dir> [query] [--dark]]")
    }
    AppEnvironment.current.destroy()
    exit(status)
}

// `Zing --timings --app` runs the real app and logs timings as you use it.
Timings.shared.isLoggingEnabled = arguments.contains("--timings")

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
