import AppKit

extension DevTools {
    /// `Zing --timings [query]`
    ///
    /// Drives a real panel on screen through the core loop and prints the
    /// measured timings against the targets. Uses a throwaway environment and
    /// a private pasteboard: nothing of the user's is touched.
    static func runTimings(query: String) -> Int32 {
        var samples: [Timings.Sample] = []
        Timings.shared.onSample = { samples.append($0) }
        func values(_ name: String) -> [Double] { samples.filter { $0.name == name }.map(\.milliseconds) }
        func last(_ name: String) -> Timings.Sample? { samples.last { $0.name == name } }

        let provider = TenorProvider()
        let controller = PanelController(provider: provider)
        let pasteboard = privatePasteboard()
        defer { pasteboard.releaseGlobally() }
        controller.pasteboard = pasteboard
        controller.showsHUD = false

        // Same warm-up the app does at launch.
        controller.model.loadTrending()
        _ = try? await_ { await provider.prepare() }
        Net.warmConnections()
        guard wait(timeout: 15, { controller.model.trendingPhase == .loaded }) else {
            print("timings: trending did not load — is the network up?")
            return 1
        }
        controller.prewarm()
        spin(0.5)

        // 1. Summon.
        for _ in 0..<8 {
            controller.show()
            spin(0.3)
            controller.hide()
            spin(0.15)
        }
        let shows = values("hotkey-to-shown")

        // 1b. Summon after a long absence (query reset, grid back to home).
        controller.simulateTyping("ok")
        spin(0.6)
        controller.hide()
        controller.simulateLongAbsence()
        spin(0.1)
        controller.show()
        spin(0.3)
        let coldShow = values("hotkey-to-shown").last
        controller.hide()
        spin(0.15)

        // 2. Type a query: results, then the first moving preview.
        controller.show()
        spin(0.4)
        samples.removeAll { $0.name.hasPrefix("query") }
        controller.simulateTyping(query)
        wait(timeout: 12) { last("query-to-first-preview") != nil }
        let results = last("query-to-results")
        let firstPreview = last("query-to-first-preview")
        wait(timeout: 6) { controller.grid.visiblePreviewsReady }

        // 2b. Animation cost with a full grid of sharp previews on screen.
        wait(timeout: 8) { controller.grid.visibleSharpPreviewsReady }
        let framesBefore = AnimationClock.shared.committedFrames
        let cpuBefore = cpuSeconds()
        spin(2.0)
        let framesPerSecond = Double(AnimationClock.shared.committedFrames - framesBefore) / 2
        let cpuPercent = (cpuSeconds() - cpuBefore) / 2 * 100
        let visibleCells = controller.grid.visibleCellCount
        let footprint = footprintMegabytes()

        // 2c. Keyboard: real key events through the panel's event path.
        let keyboard = keyboardChecks(controller, query: query)

        // 3. The same query again: served from memory.
        controller.simulateTyping("")
        spin(0.25)
        controller.simulateTyping(query)
        spin(0.25)
        let cached = last("query-to-results-cached")

        // 4. Return on the selected GIF after the prefetch has landed.
        var copied: (GIFItem, URL)?
        controller.onCopied = { copied = ($0, $1) }
        wait(timeout: 20) { controller.currentPrefetch.map { !$0.isRunning } ?? false }
        let prefetchedItem = controller.grid.selectedItem
        controller.simulateReturn()
        wait(timeout: 5) { copied != nil }
        let warm = last("return-to-clipboard")
        var contract: [String] = ["no copy happened"]
        if let copied { contract = Clipboard.contractViolations(on: pasteboard, expecting: copied.1) }

        // 5. Return immediately on a GIF that was never prefetched.
        copied = nil
        spin(0.3)
        controller.show()
        controller.simulateTyping(query)
        spin(0.05)
        for _ in 0..<9 { controller.simulateMove(.right) }
        let coldItem = controller.grid.selectedItem
        controller.simulateReturn()
        // While it downloads, stray keys must not cancel it or reach the field.
        var pendingLines: [String] = []
        if controller.isCopyPending, let window = Optional(controller.panel),
           let x = keyEvent(7, "x", window: window),
           let arrow = keyEvent(124, String(UnicodeScalar(NSRightArrowFunctionKey)!), flags: [.numericPad, .function], window: window) {
            let before = controller.grid.selection
            NSApp.sendEvent(x)
            NSApp.sendEvent(arrow)
            let held = controller.fieldText == query && controller.grid.selection == before && controller.isCopyPending
            pendingLines.append("\(held ? "ok  " : "FAIL") typing and arrows are ignored while a copy is downloading")
        } else {
            pendingLines.append("skip download finished before stray keys could be sent")
        }
        wait(timeout: 40) { copied != nil }
        pendingLines.append("\(copied?.0.id == coldItem?.id ? "ok  " : "FAIL") the copy still completes")
        let cold = last("return-to-clipboard-after-download") ?? samples.last { $0.name == "return-to-clipboard" && $0.note == coldItem?.filename }
        controller.hide()
        spin(0.3)

        // 6. Type and hit Return before the results exist.
        copied = nil
        controller.show()
        let typedAt = CACurrentMediaTime()
        controller.simulateTyping("high five")
        if let event = keyEvent(36, "\r", window: controller.panel) { NSApp.sendEvent(event) }
        wait(timeout: 20) { copied != nil }
        let typeReturn: Double? = copied == nil ? nil : (CACurrentMediaTime() - typedAt) * 1000
        let typeReturnItem = copied?.0
        controller.hide()
        spin(0.3)

        // 7. The same GIF in two home sections: both tiles must animate.
        if let first = controller.model.trending.first { Library.shared.addRecent(first) }
        controller.simulateLongAbsence()
        controller.show()
        wait(timeout: 8) { controller.grid.visiblePreviewsReady }
        let duplicatesOK = controller.grid.visiblePreviewsReady
        controller.hide()
        spin(0.2)

        func ms(_ value: Double?) -> String { value.map { String(format: "%.0f ms", $0) } ?? "not measured" }
        func verdict(_ value: Double?, _ target: Double) -> String {
            guard let value else { return "—" }
            return value <= target ? "ok" : "OVER"
        }
        let sortedShows = shows.sorted()
        let median = sortedShows.isEmpty ? nil : sortedShows[sortedShows.count / 2]
        func megabytes(_ item: GIFItem?) -> String {
            guard let size = item?.copyVariant.size, size > 0 else { return "size unknown" }
            return String(format: "%.1f MB", Double(size) / 1_000_000)
        }

        print("timings for “\(query)” (route: \((try? await_ { await provider.lastRoute })??.rawValue ?? "?"))")
        print("  summon after a long absence     \(ms(coldShow))   target < 100 ms   \(verdict(coldShow, 100))")
        print("  summon → panel shown            median \(ms(median)), worst \(ms(sortedShows.last)), first \(ms(shows.first))   target < 100 ms   \(verdict(sortedShows.last, 100))")
        print("  keystroke → results             \(ms(results?.milliseconds)) (includes \(Int(SearchModel.debounce * 1000)) ms debounce)   \(results?.note ?? "")")
        print("  keystroke → first preview       \(ms(firstPreview?.milliseconds))   target < 700 ms   \(verdict(firstPreview?.milliseconds, 700))")
        print("  repeated query → results        \(ms(cached?.milliseconds))   target: instant   \(verdict(cached?.milliseconds, 20))")
        print("  Return → clipboard (prefetched) \(ms(warm?.milliseconds))   target < 300 ms   \(verdict(warm?.milliseconds, 300))   \(prefetchedItem?.filename ?? ""), \(megabytes(prefetchedItem))")
        print("  Return → clipboard (cold)       \(ms(cold?.milliseconds))   progress shown meanwhile   \(coldItem?.filename ?? ""), \(megabytes(coldItem))")
        print("  clipboard contract after copy   \(contract.isEmpty ? "ok" : contract.joined(separator: "; "))")
        print(String(format: "  animation                       %d previews on screen, %.0f frames/s, %.0f%% of one core, app footprint %.0f MB",
                     visibleCells, framesPerSecond, cpuPercent, footprint))
        for line in keyboard.lines + pendingLines { print("  keyboard                        \(line)") }
        print("  type, Return at once → clipboard \(ms(typeReturn))   \(typeReturnItem?.filename ?? "nothing copied"), \(megabytes(typeReturnItem))   \(typeReturn == nil ? "FAIL" : "ok")")
        print("  same GIF in two home sections   \(duplicatesOK ? "ok   every visible tile shows a frame" : "FAIL a tile stayed blank")")

        let ok = (sortedShows.last ?? 1000) <= 100 && (firstPreview?.milliseconds ?? 10_000) <= 700
            && (warm?.milliseconds ?? 10_000) <= 300 && contract.isEmpty && keyboard.ok && typeReturn != nil && duplicatesOK
            && !pendingLines.contains { $0.hasPrefix("FAIL") } && (coldShow ?? 1000) <= 100
        return ok ? 0 : 1
    }

    // MARK: Keyboard

    private static func keyEvent(_ keyCode: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = [],
                                 window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: keyCode)
    }

    /// Sends synthetic key events through `NSApp.sendEvent`, the same route
    /// real keystrokes take, and checks that arrows drive the grid while
    /// typing drives the field.
    private static func keyboardChecks(_ controller: PanelController, query: String) -> (ok: Bool, lines: [String]) {
        var lines: [String] = []
        var ok = true
        func check(_ condition: Bool, _ label: String) {
            lines.append("\(condition ? "ok  " : "FAIL") \(label)")
            if !condition { ok = false }
        }
        func press(_ keyCode: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = []) {
            guard let event = keyEvent(keyCode, characters, flags: flags, window: controller.panel) else { return }
            NSApp.sendEvent(event)
            spin(0.03)
        }
        let grid = controller.grid
        guard controller.panel.isKeyWindow else {
            return (false, ["FAIL panel is not the key window; keyboard not tested"])
        }
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!), left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!), up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let arrowFlags: NSEvent.ModifierFlags = [.numericPad, .function]

        let start = grid.selection
        press(124, right, flags: arrowFlags)
        check(grid.selection == start.map { GridPosition(section: $0.section, item: $0.item + 1) }
                  && controller.fieldText == query, "→ moves the selection, not the caret")
        press(125, down, flags: arrowFlags)
        let afterDown = grid.selection
        check(afterDown.flatMap { grid.geometry.rowIndex(of: $0) } == 1, "↓ moves to the row below")
        press(126, up, flags: arrowFlags)
        press(123, left, flags: arrowFlags)
        check(grid.selection == start, "↑ then ← returns to the first GIF")

        controller.moveCaretToEnd()
        press(0, "a")
        check(controller.fieldText == query + "a", "typing goes to the search field")
        press(51, "\u{7F}")
        check(controller.fieldText == query, "delete edits the query")
        spin(0.3)

        let item = grid.selectedItem
        press(2, "d", flags: .command)
        check(item.map { Library.shared.isFavorite($0.id) } == true, "⌘D favorites the selected GIF")
        press(2, "d", flags: .command)
        check(item.map { Library.shared.isFavorite($0.id) } == false, "⌘D again removes it")

        press(1, "s", flags: .command)
        let saved = wait(timeout: 15) {
            guard let item else { return false }
            return FileManager.default.fileExists(
                atPath: AppEnvironment.current.saveDirectory.appendingPathComponent(item.filename).path)
        }
        check(saved, "⌘S saves the GIF (to a temporary folder in this test)")

        let countBefore = controller.model.results.count
        press(125, down, flags: arrowFlags.union(.command))
        let grew = wait(timeout: 8) { controller.model.results.count > countBefore }
        check(grew, "⌘↓ jumps to the end, and the next page loads (\(countBefore) → \(controller.model.results.count) results)")
        press(126, up, flags: arrowFlags.union(.command))
        check(grid.selection == grid.geometry.first, "⌘↑ jumps back to the first GIF")

        press(53, "\u{1B}")
        check(controller.fieldText.isEmpty && controller.isVisible, "esc clears the query first")
        press(53, "\u{1B}")
        check(!controller.isVisible, "esc again closes the panel")

        // Put things back for the measurements that follow.
        controller.show()
        spin(0.2)
        return (ok, lines)
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    private static func footprintMegabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
