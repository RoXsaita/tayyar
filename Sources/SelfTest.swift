import Foundation

/// Offline tests: no API key, no screen capture, no clicks or keys posted.
@MainActor enum SelfTest {
    static var fails = 0
    static func check(_ ok: Bool, _ what: String) {
        print(ok ? "PASS" : "FAIL", what)
        if !ok { fails += 1 }
    }

    static func stream(_ events: [[String: Any]]) -> AsyncStream<String> {
        AsyncStream { c in
            for e in events {
                let d = try! JSONSerialization.data(withJSONObject: e)
                c.yield("event: \(e["type"]!)")
                c.yield("data: " + String(decoding: d, as: UTF8.self))
            }
            c.finish()
        }
    }

    static func toolStart(_ i: Int, _ id: String, _ name: String, computer: Bool = true) -> [String: Any] {
        var cb: [String: Any] = ["type": "tool_use", "id": id, "name": name, "input": [String: Any]()]
        if computer { cb["toolset_name"] = "computer" }
        return ["type": "content_block_start", "index": i, "content_block": cb]
    }
    static func json(_ i: Int, _ s: String) -> [String: Any] {
        ["type": "content_block_delta", "index": i, "delta": ["type": "input_json_delta", "partial_json": s]]
    }
    static func stop(_ i: Int) -> [String: Any] { ["type": "content_block_stop", "index": i] }

    static func makeAgent(countdown: Double = 0) -> Agent {
        var cfg = Config(); cfg.model = "claude-opus-5-5"
        cfg.dryRun = true; cfg.glideMs = 0; cfg.countdownSeconds = countdown
        let ex = Executor(cfg: cfg); ex.fakeShots = true
        let a = Agent(cfg: cfg, exec: ex, hud: HUD(headless: true))
        a.heardFinal = true
        return a
    }

    static func run() async -> Bool {
        Log.echo = false

        // 1. Key combos
        check(parseCombo("cmd+t")?.code == 17 && parseCombo("cmd+t")?.flags == .maskCommand, "parse cmd+t")
        check(parseCombo("Return")?.code == 36, "parse Return")
        check(usKey(for: "*").map { $0 == 28 && $1 } == true, "type * = shift+8")
        check(usKey(for: "A").map { $0 == 0 && $1 } == true, "type A = shift+a")
        check(usKey(for: "1").map { $0 == 18 && !$1 } == true, "type 1 = key 18")
        check(usKey(for: "=").map { $0 == 24 && !$1 } == true, "type = = key 24")
        check(usKey(for: "ش") == nil, "Arabic letter has no US key")
        check(parseCombo("ctrl+shift+Tab")?.flags == [.maskControl, .maskShift], "parse ctrl+shift+Tab")
        check(parseCombo("super+space")?.flags == .maskCommand, "super means cmd")
        check(parseCombo("T")?.flags == .maskShift, "upper-case letter adds shift")
        check(parseCombo("cmd+bogus") == nil, "unknown key refused")
        check(parseCombo("ج")?.char == "ج", "non-Latin char typed as text")
        check(isRiskyCombo(parseCombo("cmd+return")!) && isRiskyCombo(parseCombo("cmd+shift+d")!) && !isRiskyCombo(parseCombo("cmd+t")!), "risky shortcut list")

        // 1b. Key sequences, same-words check, app names in speech
        check(parseKeySequence("up left down right")?.map { $0.code } == [126, 123, 125, 124], "key sequence parsed in order")
        check(parseKeySequence("up bogus") == nil && parseKeySequence("up") == nil, "bad or single sequence refused")
        check((parseKeySequence("a cmd+return") ?? []).contains(where: isRiskyCombo), "risky key inside a sequence is seen")
        check(Agent.sameWords("Open the calculator and work out 12 times 37.", "open the calculator and work out 12 times 37"), "final text with a full stop is the same words")
        check(!Agent.sameWords("send it", "send it no wait"), "more words are not the same words")
        let ix = Executor(cfg: Config()); ix.fakeShots = true
        ix.appIndex = ["calculator": URL(fileURLWithPath: "/System/Applications/Calculator.app"), "chrome": URL(fileURLWithPath: "/Applications/Google Chrome.app"),
                       "google chrome": URL(fileURLWithPath: "/Applications/Google Chrome.app"), "notes": URL(fileURLWithPath: "/System/Applications/Notes.app")]
        check(ix.appNamed(in: "Open the calculator and work out 12 times")?.0 == "calculator", "app named in partial speech")
        check(ix.appNamed(in: "Switch to Google Chrome.")?.0 == "google chrome", "longest app name wins")
        check(ix.appNamed(in: "Open my Gmail and write a draft") == nil && ix.appNamed(in: "take notes about the calculator") == nil, "no app without an open verb")

        check(Agent.doneReply(text: "DONE: Notes is open. [open_app Notes]", lastTool: "open_app") == "Notes is open.", "DONE line ends the task, bracket note removed")
        check(Agent.doneReply(text: "DONE: all good", lastTool: "screenshot") == nil, "DONE with a final look does not end the task")
        check(Agent.doneReply(text: "NEXT: find the button.", lastTool: "left_click") == nil, "NEXT line does not end the task")
        check(Agent.clean("DONE: The pan costs 107,91 zł.") == "The pan costs 107,91 zł.", "protocol word removed from the reply")

        // 2. Executor: all 17 members, dry run
        let a0 = makeAgent()
        let ex = a0.exec
        let cases: [(String, [String: Any])] = [
            ("screenshot", [:]), ("zoom", ["region": [0, 0, 200, 100]]),
            ("left_click", ["coordinate": [10, 10]]), ("right_click", ["coordinate": [10, 10]]),
            ("middle_click", [:]), ("double_click", ["coordinate": [20, 20], "text": "shift"]),
            ("triple_click", ["coordinate": [20, 20]]),
            ("left_click_drag", ["start_coordinate": [5, 5], "coordinate": [50, 50]]),
            ("mouse_move", ["coordinate": [30, 30]]), ("left_mouse_down", [:]), ("left_mouse_up", [:]),
            ("cursor_position", [:]), ("scroll", ["scroll_direction": "down", "scroll_amount": 3]),
            ("type", ["text": "Hello\nمرحبا"]), ("key", ["text": "cmd+a", "repeat": 2]),
            ("hold_key", ["text": "shift", "duration": 0.1]), ("wait", ["duration": 0.1]),
        ]
        for (name, input) in cases {
            do {
                let out = try await ex.run(name, input)
                if name == "screenshot" || name == "zoom" {
                    if case .image = out { check(true, "member \(name) returns an image") } else { check(false, "member \(name) returns an image") }
                } else { check(true, "member \(name) runs") }
            } catch { check(false, "member \(name): \((error as? ToolFail)?.msg ?? "\(error)")") }
        }
        do { _ = try await ex.run("left_click", ["coordinate": [99999, 1]]); check(false, "out-of-screen click refused") }
        catch { check(true, "out-of-screen click refused") }
        check(ex.trace.contains("type Hello\nمرحبا") && ex.trace.contains("key cmd+a"), "dry-run trace records actions")
        _ = try? await ex.run("key", ["text": "up left down"])
        check(ex.trace.filter { $0.hasPrefix("key ") }.suffix(3) == ["key up", "key left", "key down"], "key sequence runs in order")
        check((try? await ex.openURL("https://mail.google.com/mail/?view=cm&fs=1&su=Hi")) != nil && ex.trace.last?.hasPrefix("url https://mail.google.com") == true, "open_url accepts https")
        for bad in ["file:///etc/passwd", "mailto:a@b.c", "javascript:alert(1)", "tel:123", "notaurl"] {
            if (try? await ex.openURL(bad)) != nil { check(false, "open_url must refuse \(bad)") }
        }
        check(true, "open_url refuses other schemes")

        // 3. SSE stream: thinking, batch of tools, confirm, failure, halt
        let a = makeAgent()
        var ev: [[String: Any]] = [
            ["type": "message_start", "message": ["usage": ["input_tokens": 1200, "cache_read_input_tokens": 3000]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "Opening TextEdit"]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig123"]],
            stop(0),
            toolStart(1, "t1", "key"), json(1, "{\"text\":"), json(1, "\"cmd+space\"}"), stop(1),
            toolStart(2, "t2", "type"), json(2, "{\"text\":\"TextEdit\"}"), stop(2),
            toolStart(3, "t3", "confirm_risky_action", computer: false), json(3, "{\"action\":\"Send the email\"}"), stop(3),
            toolStart(4, "t4", "key"), json(4, "{\"text\":\"cmd+return\"}"), stop(4),
            toolStart(5, "t5", "left_click"), json(5, "{\"coordinate\":[99999,5]}"), stop(5),
            toolStart(6, "t6", "screenshot"), stop(6),
        ]
        ev.append(["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 90]])
        ev.append(["type": "message_stop"])
        do {
            let r = try await a.consume(stream(ev), t0: Date())
            check(r.stop == "tool_use", "stop reason read")
            check(r.echo.count == 7, "all 7 blocks echoed")
            check(r.echo[0]["signature"] as? String == "sig123" && r.echo[0]["thinking"] as? String == "Opening TextEdit", "thinking block kept with signature")
            check((r.echo[1]["input"] as? [String: Any])?["text"] as? String == "cmd+space", "split tool JSON joined")
            check(r.echo[1]["toolset_name"] as? String == "computer", "toolset_name kept on echo")
            check(r.results.count == 6, "one result per tool call")
            check(r.results.allSatisfy { ($0["tool_use_id"] as? String) != nil }, "results carry tool_use_id")
            check(r.results[0]["toolset_name"] as? String == "computer" && r.results[0]["is_error"] == nil, "computer result has toolset_name")
            check(r.results[2]["toolset_name"] == nil && r.results[2]["is_error"] == nil, "confirm result: no toolset_name, not an error")
            check(r.results[3]["is_error"] == nil, "cmd+return after confirm runs without a second countdown")
            check(r.results[4]["is_error"] as? Bool == true && "\(r.results[4]["content"]!)".contains("outside"), "bad click reports error")
            check(r.results[5]["content"] as? String == HALT && r.results[5]["is_error"] as? Bool == true, "later call gets the exact halt text")
            check(r.usage["input_tokens"] == 1200 && r.usage["output_tokens"] == 90, "usage merged")
            check(a.exec.trace.contains("key cmd+space") && a.exec.trace.contains("type TextEdit") && a.exec.trace.contains("key cmd+return"), "actions ran in order")
        } catch { check(false, "stream parse threw \(error)") }

        // 4. Countdown stopped by the user (Esc) blocks the action
        let b = makeAgent(countdown: 1)
        Task { @MainActor in try? await Task.sleep(nanoseconds: 250_000_000); b.countdownStopped = true }
        let ev2: [[String: Any]] = [
            toolStart(0, "c1", "confirm_risky_action", computer: false), json(0, "{\"action\":\"Delete file\"}"), stop(0),
            toolStart(1, "c2", "key"), json(1, "{\"text\":\"cmd+delete\"}"), stop(1),
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"]],
        ]
        do {
            let r = try await b.consume(stream(ev2), t0: Date())
            check(r.results[0]["is_error"] as? Bool == true, "stopped countdown returns an error")
            check(r.results[1]["content"] as? String == HALT, "action after a stopped countdown is not run")
            check(!b.exec.trace.contains("key cmd+delete"), "cmd+delete never sent")
        } catch { check(false, "countdown test threw \(error)") }

        // 4b. New words after the request block the risky action
        let n = makeAgent()
        n.heard = "send it no wait"; n.heardFinal = true; n.sent = "send it"; n.sentFinal = true
        let ev5: [[String: Any]] = [
            toolStart(0, "n1", "confirm_risky_action", computer: false), json(0, "{\"action\":\"Send\"}"), stop(0),
            toolStart(1, "n2", "key"), json(1, "{\"text\":\"cmd+return\"}"), stop(1),
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"]],
        ]
        if let r = try? await n.consume(stream(ev5), t0: Date()) {
            check(r.results[0]["is_error"] as? Bool == true && "\(r.results[0]["content"]!)".contains("said more"), "new words after the request stop the confirm")
            check(r.results[1]["content"] as? String == HALT && !n.exec.trace.contains("key cmd+return"), "send not run after new words")
            check(n.pendingSpeech() != nil, "the new words go out with the results")
        } else { check(false, "new-words test") }

        // 4c. hold_key with a risky combo also gets the countdown (stopped here)
        let h = makeAgent(countdown: 1)
        Task { @MainActor in try? await Task.sleep(nanoseconds: 200_000_000); h.countdownStopped = true }
        let ev6: [[String: Any]] = [toolStart(0, "h1", "hold_key"), json(0, "{\"text\":\"cmd+return\",\"duration\":0.1}"), stop(0),
                                    ["type": "message_delta", "delta": ["stop_reason": "tool_use"]]]
        if let r = try? await h.consume(stream(ev6), t0: Date()) {
            check(r.results[0]["is_error"] as? Bool == true && !h.exec.trace.contains("key cmd+return"), "risky hold_key needs the countdown too")
        } else { check(false, "hold_key test") }

        // 5. Risky shortcut without confirm gets the countdown (passes at 0 s)
        let c = makeAgent()
        let ev3: [[String: Any]] = [toolStart(0, "k1", "key"), json(0, "{\"text\":\"cmd+return\"}"), stop(0),
                                    ["type": "message_delta", "delta": ["stop_reason": "tool_use"]]]
        _ = try? await c.consume(stream(ev3), t0: Date())
        check(c.exec.trace.contains("key cmd+return"), "backstop countdown then shortcut")

        // 6. Server-side fallback boundary
        let f = makeAgent()
        let ev4: [[String: Any]] = [
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": "s"]], stop(0),
            toolStart(1, "x1", "wait"), json(1, "{\"duration\":0}"), stop(1),
            ["type": "content_block_start", "index": 2, "content_block": ["type": "fallback", "model": "other"]], stop(2),
            toolStart(3, "x2", "screenshot"), stop(3),
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"]],
        ]
        if let r = try? await f.consume(stream(ev4), t0: Date()) {
            check(r.echo.count == 2 && r.echo[0]["type"] as? String == "fallback", "blocks before the fallback are not echoed")
            check(r.results.count == 1 && r.results[0]["tool_use_id"] as? String == "x2", "only calls after the fallback are answered")
        } else { check(false, "fallback parse") }

        check(Executor.calcFix("12*37", frontBundle: "com.apple.calculator") == "12*37=", "Calculator sum gets its =")
        check(Executor.calcFix("12*37=", frontBundle: "com.apple.calculator") == "12*37=" && Executor.calcFix("12*37", frontBundle: "com.google.Chrome") == "12*37"
              && Executor.calcFix("444", frontBundle: "com.apple.calculator") == "444", "no = where it does not belong")

        check(Agent.mayFinish(anyError: false, heardFinal: true, same: true) && !Agent.mayFinish(anyError: true, heardFinal: true, same: true)
              && !Agent.mayFinish(anyError: false, heardFinal: false, same: true) && !Agent.mayFinish(anyError: false, heardFinal: true, same: false),
              "DONE counts only with no failed action and unchanged final words")

        check(Executor.loadingTitle("mail.google.com/mail/u/0/?fs=1 - Google Chrome", host: "mail.google.com") && Executor.loadingTitle("Untitled - Google Chrome", host: "x.com")
              && Executor.loadingTitle("New Tab - Google Chrome", host: "x.com") && !Executor.loadingTitle("Compose Mail - me - Gmail - Google Chrome", host: "mail.google.com"),
              "browser tab title: placeholder or real page")

        check(Executor.gmailCompose(URL(string: "https://mail.google.com/mail/?view=cm&fs=1&su=Hi&body=Hello")!) && Executor.gmailCompose(URL(string: "https://mail.google.com/mail/u/0/?fs=1&su=Hi&tf=cm")!)
              && !Executor.gmailCompose(URL(string: "https://mail.google.com/mail/u/0/#inbox")!) && !Executor.gmailCompose(URL(string: "https://example.com/?view=cm")!),
              "Gmail compose link is recognised")

        check(Agent.firstClause("Open my Gmail and write a draft") == "Open my Gmail" && Agent.firstClause("Open my Gmail and") == nil
              && Agent.firstClause("Open Gmail") == nil && Agent.firstClause("and then open Notes please") == nil
              && Agent.firstClause("Go to YouTube, search for cats") == "Go to YouTube,", "first clause of a sentence")
        check(Agent.safeEarly(name: "open_app", input: ["name": "Notes"]) && Agent.safeEarly(name: "open_url", input: ["url": "https://play2048.co"])
              && !Agent.safeEarly(name: "open_url", input: ["url": "https://mail.google.com/mail/?view=cm&fs=1&su=Hi"])
              && !Agent.safeEarly(name: "open_url", input: ["url": "  https://MAIL.google.com./mail/u/0/?fs=1&tf=cm\n"])
              && !Agent.safeEarly(name: "open_url", input: ["url": "https://mail.google.com/mail/u/0/#inbox?compose=new"])
              && !Agent.safeEarly(name: "open_url", input: ["url": "javascript:alert(1)"]) && !Agent.safeEarly(name: "open_url", input: ["url": "not a url"])
              && Agent.safeEarly(name: "open_url", input: ["url": "https://mail.google.com/mail/u/0/"])
              && !Agent.safeEarly(name: "type", input: ["text": "hi"]) && !Agent.safeEarly(name: "left_click", input: [:]) && !Agent.safeEarly(name: "key", input: ["text": "cmd+w"]),
              "half a sentence: only opening and looking")
        do {
            let g = makeAgent()
            g.exec.appIndex = ["calculator": URL(fileURLWithPath: "/System/Applications/Calculator.app"), "calendar": URL(fileURLWithPath: "/System/Applications/Calendar.app")]
            check(g.earlyCandidate("open the calc", final: false) == nil && g.earlyCandidate("open the calendar", final: false) == nil
                  && g.earlyCandidate("open the calendar and", final: false) == "calendar" && g.earlyCandidate("open the calculator", final: true) == "calculator",
                  "early open waits for the complete app name")
            check(!g.wantsEarlyKick("open the calculator and work out") && g.wantsEarlyKick("open my Gmail and write a"), "early start: not when the app did the clause itself")
            // Half a sentence: a typing call is held and fails when the words changed; an opening call runs.
            g.newUtterance(); g.update("type hello and", final: false); _ = g.pendingSpeech()
            g.update("type hello and then delete it", final: true)
            var failed = false
            let held = await g.runTool(["type": "tool_use", "id": "h1", "name": "type", "toolset_name": "computer"], input: ["text": "hello"], badJSON: false, failed: &failed)
            check(held["is_error"] as? Bool == true && failed, "typing planned on half a sentence is held when more words came")
            _ = g.pendingSpeech(); failed = false
            let ran = await g.runTool(["type": "tool_use", "id": "h2", "name": "type", "toolset_name": "computer"], input: ["text": "hello"], badJSON: false, failed: &failed)
            check(ran["is_error"] == nil && !failed, "typing runs when the words are complete and unchanged")
        }

        do {
            let m = makeAgent()
            m.setModel("claude-sonnet-5-5")
            let th = m.requestBody()["thinking"] as? [String: Any]
            check(th?["type"] as? String == "between_tools" && th?.count == 1 && !m.betas().contains("thinking-display-updates-2026-08-18"), "Sonnet 5.5: thinking off is between_tools, nothing else in it")
            m.setModel("claude-haiku-5-5")
            check((m.requestBody()["thinking"] as? [String: Any])?["type"] as? String == "disabled" && m.requestBody()["fallbacks"] == nil, "Haiku: thinking disabled, no fallbacks")
            m.setModel("claude-opus-5-5")
            check((m.requestBody()["thinking"] as? [String: Any])?["type"] as? String == "adaptive", "Opus: adaptive thinking")
        }

        do {
            let f = Executor.gmailFields(URL(string: "https://mail.google.com/mail/u/1/?view=cm&fs=1&to=dana%40example.com&su=Test+from%20Tayyar&body=1%2B1%0AHello")!)
            check(f.to == "dana@example.com" && f.subject == "Test from Tayyar" && f.body == "1+1\nHello" && f.account == "1" && !f.hasCopies, "Gmail link fields are read")
            let g = Executor.gmailFields(URL(string: "https://mail.google.com/mail/?view=cm&cc=a%40b.com&su=Hi")!)
            check(g.account == "0" && g.hasCopies && g.to.isEmpty, "Gmail link: default account, Cc seen")
        }

        do {
            let ag = makeAgent()
            ag.gateSpeech = false
            var failed = false
            let r = await ag.runToolInner(["id": "t1", "name": "screenshot"], input: [:], badJSON: false, failed: &failed)
            check(!failed && (r["is_error"] as? Bool) != true, "a computer action without the toolset name still runs")
            ag.heard = "Open the calculator"
            check(ag.factLine().contains("The user speaks English now."), "facts line names English")
            ag.heard = "افتح الحاسبة"
            check(ag.factLine().contains("The user speaks Arabic now."), "facts line names Arabic")
        }

        do {
            let pt = try? makeAgent().exec.point(["coordinate": "[640, 400]"], "coordinate")
            check(pt?.x == 640 && pt?.y == 400, "a point sent as text is read")
        }

        // 7. Speech labels
        let s = makeAgent()
        s.newUtterance(); s.update("open text", final: false)
        let s1 = s.pendingSpeech()?["text"] as? String ?? ""
        s.update("open textedit and write hello", final: true)
        let s2 = s.pendingSpeech()?["text"] as? String ?? ""
        check(s1.hasPrefix("[User speech (still talking)]"), "first speech label")
        check(s2.hasPrefix("[Speech update, full words so far (finished talking)]"), "update label")
        check(s.pendingSpeech() == nil, "no repeat when nothing new")

        // 8. Request body
        s.messages = [["role": "user", "content": [["type": "text", "text": "hi"]]]]
        let body = s.requestBody()
        let data = try? JSONSerialization.data(withJSONObject: body)
        check(data != nil, "request body is valid JSON")
        let tools = body["tools"] as! [[String: Any]]
        check(tools[0].count == 1 && tools[0]["type"] as? String == "computer_toolset_20260801", "toolset entry has no name or size")
        check(tools.allSatisfy { $0["strict"] == nil }, "no strict schemas (they add a slow first reply)")
        check(tools.contains { $0["name"] as? String == "open_url" }, "open_url tool declared")
        check((body["output_config"] as? [String: Any])?["effort"] as? String == "low", "effort set explicitly")
        check(body["temperature"] == nil, "no sampling params")
        check(s.betas().contains("thinking-display-updates-2026-08-18"), "updates beta header")

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        return fails == 0
    }
}
