import Foundation
import HermsightKit

/// A self-contained tour. It is also what App Review uses, since the real app needs the reviewer's own Hermes.
enum DemoData {
    static func fill(_ app: AppModel) {
        func ago(_ h: Double) -> JSONValue { .number(Date.now.timeIntervalSince1970 - h * 3600) }
        let rows: [JSONValue] = [
            [
                "id": "demo-jobs", "title": "Apply to remote product roles",
                "preview": "I applied to 4 roles and saved 3 for you to review.", "message_count": 18,
                "last_active": ago(0.4), "pinned": true, "model": "hermes",
            ],
            [
                "id": "demo-trip", "title": "Plan a weekend in Lisbon",
                "preview": "Here is a two-day plan with bookings to confirm.", "message_count": 9,
                "last_active": ago(5), "model": "hermes",
            ],
            [
                "id": "demo-code", "title": "Fix the checkout bug",
                "preview": "The total ignored the discount. I added a test.", "message_count": 31,
                "last_active": ago(26), "model": "hermes",
            ],
        ]
        let live: [JSONValue] = [
            [
                "id": "demo-live", "title": "Find the best flight to Tokyo", "preview": "Comparing fares on six sites.",
                "message_count": 2, "last_active": ago(0.01), "is_active": true, "model": "hermes",
            ],
            [
                "id": "demo-ask", "title": "Tidy up the Downloads folder", "preview": "Wants to move 214 files.",
                "message_count": 3, "last_active": ago(0.1), "is_active": true, "model": "hermes",
            ],
            [
                "id": "demo-brief", "title": "Morning brief", "preview": "Two meetings today, and rain after 4 pm.",
                "message_count": 2, "last_active": ago(15), "source": "cron", "model": "hermes",
            ],
            // What Hermes really lists for a scheduled run: a chat that starts with its notes to itself.
            [
                "id": "cron_ab12cd34ef56_20261220_115900", "title": "email-watch · Dec 20 11:59",
                "preview":
                    "[IMPORTANT: You are running as a scheduled cron job. DELIVERY: Your final response will be automatically delivered to the user. SILENT: If there is genuinely nothing new to report, respond with exactly \"[SILENT]\"",
                "message_count": 2, "last_active": ago(5), "source": "cron", "model": "hermes",
            ],
        ]
        var long: [JSONValue] = []
        if longCount > 0 {
            long = [
                [
                    "id": "demo-long", "title": "A long history", "preview": "Months of back and forth.",
                    "message_count": .number(Double(longCount * 2)), "last_active": ago(1), "model": "hermes",
                ]
            ]
        }
        if asksMany || asksOne {
            long.append([
                "id": "demo-questions", "title": "Plan my week", "preview": "Five things to decide first.",
                "message_count": 1, "last_active": ago(1), "model": "hermes",
            ])
        }
        app.chats.set((live + long + rows).compactMap(SessionRow.init))
        app.commands.setDemo(commands)
        app.automations.set(
            [
                [
                    "id": "j1", "name": "Board: Job search", "prompt": "~/.hermes/hermsight/boards/job-search.json",
                    "schedule_display": "every 3h", "enabled": true, "next_run_at": ago(-1.5), "last_run_at": ago(1.5),
                    "last_status": "ok",
                ],
                [
                    "id": "j2", "name": "Morning brief", "prompt": "Summarize my day",
                    "schedule_display": "0 8 * * *", "enabled": true, "next_run_at": ago(-9),
                    "last_run_at": ago(15), "last_status": "ok",
                ],
                [
                    "id": "j3", "name": "Weekly backup check", "prompt": "Check backups",
                    "schedule_display": "Sundays at 20:00", "enabled": false, "state": "paused",
                ],
            ].compactMap { (v: JSONValue) in CronJob(v) })
        app.boards.setDemo(["job-search": jobs, "price-watch": prices])
        app.inbox.setDemo([
            InboxEvent(
                id: "d1", kind: .done, title: "Apply to remote product roles",
                body: "Applied to 4 roles. 3 more are saved for you to review.", sessionID: "demo-jobs",
                date: .now.addingTimeInterval(-1400)),
            InboxEvent(
                id: "d2", kind: .board, title: "Price watch", body: "New best price: $1,149, down $46.",
                boardID: "price-watch", date: .now.addingTimeInterval(-7000)),
            InboxEvent(
                id: "d3", kind: .cron, title: "Morning brief",
                body: "Two meetings today, and rain after 4 pm.\n\n10:00 Design review\n\n14:30 Call with Sam",
                jobID: "morning-brief", date: .now.addingTimeInterval(-54000)),
        ])
        if isRough { rough(app) }
        pro(app)
        for (id, snap) in chats { app.chat(id).demo { $0.load(snap) } }
        app.chat("demo-live").demo { working(&$0) }
        questions(app)
        app.chat("demo-ask").demo {
            $0.load([
                "display_messages": [
                    ["role": "user", "text": "Sort my Downloads folder by type and date.", "row_id": 1]
                ], "running": true, "info": ["title": "Tidy up the Downloads folder", "model": "hermes"],
            ])
            $0.apply(
                GatewayEvent(
                    type: "approval.request", sessionID: "",
                    payload: [
                        "prompt_id": "p1", "command": "mv ~/Downloads/*.pdf ~/Documents/Receipts/",
                        "description": "Move 214 files out of Downloads", "choices": ["once", "session", "deny"],
                    ]))
        }
    }

    /// A test can ask for the sample data as a real, untidy Hermes produces it: jobs named for programs, reports
    /// laid out for a chat app and run together into one line, a script that died with a traceback, results nobody
    /// opened for days, and a helper asking for a code by way of a note. Every screen has to read well with these.
    static let isRough = ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_ROUGH"] != nil

    static let roughReport = """
        📋 Job search — daily brief · Dec 19, 9:00 AM

        ✅ Jobs I've prepared (not yet applied):
        • Biomedical technician at Northwind  · Cleveland OH — I've filled the form and need your go-ahead
        • Service engineer (field) at Contoso · Akron OH — I've filled the form and need your go-ahead
        • Equipment specialist at Fabrikam · Columbus OH — I've filled the form and need your go-ahead
        • Totals: this week (12), all time (48)

        🔴 Needs you (2):
        • Reply with the newest 6-digit code that was texted to you at 8:09 AM
        • Choose a location for the second role: Columbus (about 2h) or wait

        📡 Watching:
        • Three company pages for new openings
        """

    /// The shape a job should write: a sentence that says it all, then sections in markdown.
    static let goodReport = """
        Two things need you today, and everything scheduled ran.

        ## Needs you
        - Reply with the code for the technician application
        - Pick a location for the second role

        ## Done for you
        - Applied to three roles
        - Updated the job search board

        ## Still moving
        - The weekly review, due Sunday
        """

    static let roughStatus =
        "Manager summary, Sat Dec 19 9:05 AM Status: everything scheduled ran, and one report failed on a change in a log file. Money: $412.80 spent this month across two services, under the limit you set. Next: the weekly review runs Sunday at 6 PM."

    static let roughError = """
        Script exited with code 1
        stderr: Traceback (most recent call last):
          File "/home/sam/.hermes/scripts/manager_job_report.py", line 42, in <module>
            main()
          File "/home/sam/.hermes/scripts/manager_job_report.py", line 31, in main
            for entry in data.get("log", []):
        AttributeError: 'list' object has no attribute 'get'
        """

    static func rough(_ app: AppModel) {
        func ago(_ h: Double) -> JSONValue { .number(Date.now.timeIntervalSince1970 - h * 3600) }
        let jobs: [JSONValue] = [
            [
                "id": "r1", "name": "manager-status-relay", "prompt": "Send me the manager summary.",
                "schedule_display": "every 3h", "enabled": true, "next_run_at": ago(-2), "last_run_at": ago(1),
                "last_status": "ok",
            ],
            [
                "id": "r2", "name": "manager-job-report", "prompt": "Run the job report script.",
                "schedule_display": "0 9 * * *", "enabled": true, "next_run_at": ago(-20), "last_run_at": ago(4),
                "last_status": "error", "last_error": .string(roughError), "failure_streak": 2,
            ],
            [
                "id": "r3", "name": "proactive-brief", "prompt": "Tell me what needs me today.",
                "schedule_display": "0 9 * * *", "enabled": true, "next_run_at": ago(-20), "last_run_at": ago(4),
                "last_status": "ok",
            ],
        ]
        app.automations.set(app.automations.jobs + jobs.compactMap { CronJob($0) })
        func at(_ hours: Double) -> Date { .now.addingTimeInterval(-hours * 3600) }
        app.inbox.setDemo([
            InboxEvent(
                id: "r-ask", kind: .note, title: "Dexi needs a 6-digit code",
                body:
                    "I’m applying to the technician job for you. A 6-digit code was texted to your phone. Reply here with the code and I’ll finish the application.",
                sessionID: "demo-jobs", date: at(0.3)),
            InboxEvent(
                id: "r-brief", kind: .cron, title: "proactive-brief", body: roughReport, jobID: "r3", date: at(4)),
            InboxEvent(
                id: "r-good", kind: .cron, title: "manager-status-relay", body: goodReport, jobID: "r1", date: at(0.5)),
            InboxEvent(
                id: "r-status", kind: .cron, title: "manager-status-relay", body: roughStatus, jobID: "r1", date: at(1)),
            InboxEvent(
                id: "r-failed", kind: .failed, title: "manager-job-report failed", body: roughError, jobID: "r2",
                date: at(4)),
            InboxEvent(
                id: "r-helpers", kind: .done, title: "A background fan-out unit you dispatched earlier — 1 subagen",
                body: "All three are reconciled and the board is clean.", sessionID: "demo-trip", date: at(6)),
            InboxEvent(
                id: "r-old1", kind: .cron, title: "manager-status-relay", body: roughStatus, jobID: "r1", date: at(97)),
            InboxEvent(
                id: "r-old2", kind: .cron, title: "manager-status-relay", body: roughStatus, jobID: "r1", date: at(101)),
        ])
    }

    /// A test can ask for a chat with a long history that arrives after the chat is opened, the way a real one does:
    /// first what the phone remembered, then the same from the computer.
    /// A test can ask for a chat that is waiting on five questions at once, in the words a real model used.
    /// Or on one that a tap answers, below a link to a page on the tester's own computer when it is given one.
    static let page = ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_PAGE"].flatMap(URL.init(string:))
    static let asksOne = ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_YES"] != nil
    static let asksMany = ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_ASK"] != nil
    static func questions(_ app: AppModel) {
        if asksOne {
            app.chat("demo-questions").demo {
                $0.load([
                    "display_messages": .array(
                        [["role": "user", "text": "Call the shop and ask when they close.", "row_id": 1]]
                            + (page.map {
                                [["role": "assistant", "text": .string("[Listen to the Call](\($0))"), "row_id": 2]]
                            } ?? [])),
                    "running": true, "info": ["title": "Plan my week", "model": "hermes"],
                ])
                $0.add(
                    PendingPrompt(
                        request: .init(
                            id: "srq-yes", method: "clarify",
                            params: [
                                "questions": [
                                    [
                                        "qid": "q1", "choices": ["Call (Recommended)", "Don't Call"],
                                        "question":
                                            "Call (216) 555-0123?\nMission: Ask what time they close today\nLanguage: English",
                                    ]
                                ]
                            ])))
            }
        }
        guard asksMany else { return }
        let many: JSONValue = [
            [
                "qid": "q1", "question": "What would improve your life MOST right now? (I'll go deep on this)",
                "multi_select": true,
                "choices": [
                    "Job search momentum: follow-ups and new openings nearby",
                    "Game progress: push the next release forward",
                    "Clear my decision pile: store art and company questions",
                    "Life admin and the weekend: passport, holidays, reset",
                ],
            ],
            [
                "qid": "q2",
                "question": "Eight applications have been silent for 15 to 17 days. Want follow-up emails sent?",
                "choices": [
                    "Yes, draft them and I'll review before sending (Recommended)", "Yes, draft and send automatically",
                    "Wait until after the holidays (Jan 2)", "No follow-ups",
                ],
            ],
            [
                "qid": "q3",
                "question": "The 11 store-art sets waiting on your yes or no: how do you want to handle them?",
                "choices": [
                    "You review all 11 and recommend yes or no with reasoning, I just approve (Recommended)",
                    "Show me the list, I'll decide each one", "Park them until January",
                ],
            ],
            ["qid": "q4", "question": "For the company's tax number: what name is printed EXACTLY on your card?"],
            [
                "qid": "q5", "question": "Company tax choice: the default, or something else?",
                "choices": [
                    "Default: explain why it fits me, then confirm (Recommended)", "C-corp",
                    "Show me the tradeoffs first",
                ],
            ],
        ]
        app.chat("demo-questions").demo {
            $0.load([
                "display_messages": [
                    ["role": "user", "text": "Look for ways to improve my week. Ask me anything.", "row_id": 1]
                ],
                "running": true, "info": ["title": "Plan my week", "model": "hermes"],
            ])
            $0.add(PendingPrompt(request: .init(id: "srq-demo", method: "clarify", params: ["questions": many])))
        }
    }

    static let longCount = Int(ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_LONG"] ?? "") ?? 0
    static let longEnd = "That is everything so far."

    static func late(_ store: ChatStore) async {
        guard longCount > 0, store.id == "demo-long", store.rows.isEmpty else { return }
        let parts = [
            "Done. The short version: nothing changed since yesterday.",
            "## What I found\n\n1. The first report was late by a day\n2. The second one had two rows that disagreed\n3. The third was fine\n\nI fixed the second and wrote down why, so the next run doesn’t trip on it again. The totals now match the bank export to the cent, and the difference came from a refund that was counted twice.",
            "```python\nfor row in rows:\n    if row.total != row.parts_sum():\n        fix(row)\n        log(row.id)\n```\n\nThat loop is all it took.",
            "| Week | Orders | Refunds |\n|---|---|---|\n| 1 | 212 | 4 |\n| 2 | 198 | 7 |\n| 3 | 240 | 2 |\n| 4 | 251 | 5 |\n\nWeek 4 was the best so far.",
            "Yes.",
            "Here is the longer answer you asked for. The supplier changed their price list at the start of the month, which moved three of your products below the margin you set. I left those three alone and marked them for you, because repricing them is your call. Everything else was repriced by the usual rule. I also checked the two listings that were suppressed last week: one is back, and the other still needs a new main picture before it can go live again. I can make that picture if you tell me which angle you want.\n\n- Margin floor: unchanged\n- Three products marked for you\n- One listing still suppressed",
        ]
        // Some answers run to many screens, which is what throws a list's guess at its own height.
        let giant = (1...30).map { "Paragraph \($0). " + parts[5] }.joined(separator: "\n\n")
        var messages: [JSONValue] = []
        for n in 0..<longCount {
            messages.append([
                "role": "user", "text": .string("Question \(n + 1): how did the run go?"),
                "row_id": .number(Double(n * 3 + 1)),
            ])
            if n % 3 == 1 {
                messages.append([
                    "role": "tool", "name": "terminal", "context": "python check.py", "content": "ok",
                    "tool_call_id": .string("t\(n)"),
                ])
            }
            let part = n % 7 == 3 ? giant : parts[n % parts.count]
            let text = n == longCount - 1 ? part + "\n\n" + longEnd : part
            messages.append(["role": "assistant", "text": .string(text), "row_id": .number(Double(n * 3 + 2))])
        }
        let snap: JSONValue = [
            "display_messages": .array(messages), "info": ["title": "A long history", "model": "hermes"],
        ]
        try? await Task.sleep(for: .milliseconds(250))
        store.demo { $0.load(snap) }
        try? await Task.sleep(for: .milliseconds(900))
        store.demo { $0.load(snap) }
    }

    /// A task in the middle of being done, so the tour shows what that looks like.
    static func working(_ t: inout Transcript) {
        t.load([
            "display_messages": [
                ["role": "user", "text": "Find the best flight to Tokyo in April, under $900.", "row_id": 1]
            ], "info": ["title": "Find the best flight to Tokyo", "model": "hermes"],
        ])
        func event(_ type: String, _ payload: JSONValue) {
            t.apply(GatewayEvent(type: type, sessionID: "", payload: payload))
        }
        event("message.start", [:])
        event(
            "reasoning.delta",
            ["text": "April is cherry blossom season, so fares move quickly. I’ll check flexible dates first."])
        let steps: [(String, JSONValue, String, Double)] = [
            ("web_search", ["query": "cheap flights to Tokyo April"], "12 results", 1.4),
            ("browser_exec", ["url": "https://flights.example.com/travel/flights"], "ok", 9.2),
            ("browser_exec", ["url": "https://fares.example.com"], "ok", 7.8),
            ("read_file", ["path": "~/Documents/trip-budget.md"], "Flights: up to $900", 0.015),
            ("terminal", ["command": "python compare_fares.py"], "3 fares under $900", 2.3),
            ("terminal", ["command": "sort -n fares.csv | head -3"], "795\n842\n881", 0.088),
            ("write_file", ["path": "~/Documents/tokyo-fares.md"], "{\"bytes_written\": 812}", 0.2),
        ]
        // A test can ask for a long run of steps, to see what the chat does when they all fold into one line.
        let more = Int(ProcessInfo.processInfo.environment["HERMSIGHT_DEMO_STEPS"] ?? "") ?? 0
        for (n, s) in (steps + (0..<max(0, more)).map { steps[$0 % steps.count] }).enumerated() {
            if n == 3 {
                event(
                    "reasoning.delta",
                    ["text": "Two sites agree on the cheapest dates. Now I’ll check them against the budget."])
            }
            event("tool.start", ["tool_id": .string("l\(n)"), "name": .string(s.0), "args": s.1])
            var done: [String: JSONValue] = [
                "tool_id": .string("l\(n)"), "name": .string(s.0), "args": s.1, "result": .string(s.2),
                "duration_s": .number(s.3),
            ]
            if s.0 == "write_file" {
                done["inline_diff"] = "+Direct, $842\n+One stop, $795\n+Direct, $881"
            }
            event("tool.complete", .object(done))
        }
        event(
            "todo.updated",
            [
                "todos": [
                    ["id": "1", "content": "Check flexible dates", "status": "completed"],
                    ["id": "2", "content": "Compare six sites", "status": "in_progress"],
                    ["id": "3", "content": "Pick the best three", "status": "pending"],
                ]
            ])
        event(
            "subagent.start",
            [
                "subagent_id": "h1", "goal": "Check airline sites directly", "task_count": 2, "task_index": 0,
                "tool_count": 3,
            ])
        event("subagent.tool", ["subagent_id": "h1", "tool_name": "browser_exec", "tool_count": 4])
        event(
            "subagent.start",
            [
                "subagent_id": "h2", "goal": "Look for error fares and deals", "task_count": 2, "task_index": 1,
                "tool_count": 1,
            ])
        event("tool.start", ["tool_id": "l9", "name": "browser_exec", "args": ["url": "https://air.example.com"]])
    }

    static let commands: JSONValue = [
        "categories": [
            [
                "name": "Session",
                "pairs": [
                    ["/new", "Start a new chat (usage: /new [name])"], ["/undo", "Take back your last message"],
                    ["/plan", "Write a plan before doing anything (usage: /plan [task])"],
                    ["/goal", "Set a goal Hermes works on until it’s reached (usage: /goal [text])"],
                    ["/bg", "Run something in the background (usage: /bg <prompt>)"],
                    ["/btw", "Ask a side question (usage: /btw <question>)"],
                    ["/compress", "Make room by summarizing earlier messages"],
                ],
            ],
            [
                "name": "Configuration",
                "pairs": [
                    ["/model", "Switch model"], ["/reasoning", "How hard to think"],
                    ["/personality", "Change how Hermes talks"],
                ],
            ],
            ["name": "Info", "pairs": [["/usage", "Tokens used"], ["/status", "Model, context and session"]]],
        ],
        "sub": ["/reasoning": ["low", "medium", "high"]],
        "skills": ["/google-workspace": ["usage": 0], "/youtube-content": ["usage": 0], "/obsidian": ["usage": 0]],
    ]

    static func reply(to text: String) -> String {
        "This is the demo, so nothing was sent anywhere. Connected to your own Hermes, this is where the real answer streams in.\n\n**What you can do from here**\n\n- Start a task and put the phone away\n- Approve or refuse commands\n- Turn results into a dashboard that keeps itself current\n\n```python\n# Every morning at 8\nfor job in new_jobs(since=\"yesterday\"):\n    board.add(job.title, job.company)\n```"
    }

    static let chats: [(String, JSONValue)] = [
        (
            "demo-jobs",
            [
                "display_messages": [
                    [
                        "role": "user",
                        "text": "Find remote product roles that fit my résumé and apply to the best ones.", "row_id": 1,
                    ],
                    [
                        "role": "tool", "name": "web_search", "context": "remote senior product manager fintech",
                        "content": "24 results", "tool_call_id": "a",
                    ],
                    [
                        "role": "tool", "name": "browser_exec", "context": "https://jobs.example.com/product",
                        "content": "ok",
                        "tool_call_id": "b",
                    ],
                    [
                        "role": "assistant",
                        "text":
                            "I applied to **4 roles** and saved **3** for you to review.\n\n| Company | Role | Fit |\n|---|---|---|\n| Northwind | Senior PM | 92% |\n| Contoso | Product Lead | 88% |\n| Fabrikam | PM, Payments | 85% |\n\nEverything is on your **Job search** board, and I’ll check for replies every 3 hours.",
                        "row_id": 2,
                    ],
                ], "info": ["title": "Apply to remote product roles", "model": "hermes"],
            ]
        ),
        (
            "demo-trip",
            [
                "display_messages": [
                    ["role": "user", "text": "Plan a relaxed weekend in Lisbon for two.", "row_id": 1],
                    [
                        "role": "assistant",
                        "text":
                            "## Saturday\n\n1. Breakfast in Príncipe Real\n2. Tram 28 to Alfama\n3. Sunset at Miradouro da Graça\n\n## Sunday\n\n- Belém and the riverside\n- Late lunch at the market\n\n[Tram 28 times and tickets](https://example.com/tram-28)\n\n> Two restaurants need a booking. Want me to make them?",
                        "row_id": 2,
                    ],
                ], "info": ["title": "Plan a weekend in Lisbon", "model": "hermes"],
            ]
        ),
        (
            "demo-code",
            [
                "display_messages": [
                    [
                        "role": "user", "row_id": 1,
                        "text": "The checkout total is wrong when a discount code is used. Find out why.",
                    ],
                    [
                        "role": "tool", "name": "search_files", "context": "discount", "content": "6 matches",
                        "tool_call_id": "c1",
                    ],
                    [
                        "role": "tool", "name": "read_file", "context": "shop/cart.py", "content": "148 lines",
                        "tool_call_id": "c2",
                    ],
                    [
                        "role": "tool", "name": "patch", "context": "shop/cart.py", "content": "ok",
                        "tool_call_id": "c3",
                        "inline_diff":
                            "--- a/shop/cart.py\n+++ b/shop/cart.py\n@@ -41,3 +41,3 @@\n     subtotal = sum(i.price * i.count for i in items)\n-    return subtotal + shipping\n+    return subtotal - discount(subtotal, code) + shipping",
                    ],
                    [
                        "role": "tool", "name": "terminal", "context": "pytest tests/test_cart.py",
                        "content": "12 passed", "tool_call_id": "c4",
                    ],
                    [
                        "role": "assistant",
                        "text":
                            "The total ignored the discount. `cart.py` worked the discount out and then never took it off.\n\n```python\nreturn subtotal - discount(subtotal, code) + shipping\n```\n\nI added a test for a cart with a code, and all 12 tests pass. Nothing is pushed yet. Want me to open a pull request?",
                        "row_id": 2,
                    ],
                ], "info": ["title": "Fix the checkout bug", "model": "hermes"],
            ]
        ),
        (
            "cron_j2_20261220_080000",
            [
                "display_messages": [
                    [
                        "role": "user",
                        "text":
                            "[IMPORTANT: You are running as a scheduled cron job. DELIVERY: Your final response will be automatically delivered to the user. SILENT: If there is genuinely nothing new to report, respond with exactly \"[SILENT]\" (nothing else).]\n\n[CURRENT RUN TIME: Sunday, 2026-12-20 08:00 EST (UTC-05:00)]\n\nSummarize my day",
                        "row_id": 1,
                    ],
                    [
                        "role": "assistant",
                        "text":
                            "Good morning.\n\n- **10:00** Design review, 45 minutes\n- **2:30** Call with the supplier\n\nRain starts around 4 pm, so take a jacket if you are out late.",
                        "row_id": 2,
                    ],
                ], "info": ["title": "Morning brief · Dec 20 08:00", "model": "hermes"],
            ]
        ),
        (
            "demo-brief",
            [
                "display_messages": [
                    ["role": "user", "text": "Summarize my day", "row_id": 1],
                    [
                        "role": "assistant",
                        "text":
                            "Good morning.\n\n- **10:00** Design review, 45 minutes\n- **2:30** Call with the supplier\n\nRain starts around 4 pm, so take a jacket if you are out late. Two emails need an answer today, and both are on your **Loose ends** list.",
                        "row_id": 2,
                    ],
                ], "info": ["title": "Morning brief", "model": "hermes"],
            ]
        ),
    ]

    static func day(_ n: Int) -> String {
        Calendar.current.date(byAdding: .day, value: n, to: .now)!.formatted(
            .iso8601.year()
                .month()
                .day())
    }

    static var soon: String {
        Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now.addingTimeInterval(86400))!.formatted(
            .iso8601)
    }

    static func pro(_ app: AppModel) {
        var s = ProState()
        s.goals = [
            Goal(
                id: "g1", title: "Apply to 30 jobs", board: "job-search", metric: "stat/Applied", target: 30,
                period: .total),
            Goal(
                id: "g2", title: "Land 5 interviews", board: "job-search", metric: "stat/Interviews", target: 5,
                period: .total),
        ]
        s.playbooks = [Playbook.starters[0], Playbook.starters[1]]
        s.rules = [
            WatchRule(
                id: "r1", board: "price-watch", boardTitle: "Price watch", kind: .below, widget: "k",
                item: "Best price", field: "value", number: 1100)
        ]
        for (n, k) in [
            (0, Momentum.Kind.reviewed), (0, .checked), (0, .moved), (1, .closed), (1, .decided), (1, .reviewed),
            (2, .checked), (2, .handedOff), (8, .moved), (8, .closed), (9, .built), (9, .reviewed), (10, .checked),
            (11, .goal), (12, .closed), (13, .decided),
        ] {
            for i in 0..<3 {
                s.ledger.append(
                    .init(
                        id: "\(n)\(k.rawValue)\(i)", kind: k,
                        at: .now.addingTimeInterval(-Double(n) * 86400 - Double(i) * 60)))
            }
        }
        var h: [String: BoardHistory] = [:]
        for (id, json) in ["job-search": jobs, "price-watch": prices] {
            var past: Board?
            var log = BoardHistory()
            let values: [(String, String)] =
                id == "price-watch"
                ? [("$1,260", "$1,149"), ("$1,199", "$1,149"), ("$1,195", "$1,149")]
                : [("11", "27"), ("17", "27"), ("23", "27")]
            for (n, v) in values.enumerated() {
                let old = json.replacingOccurrences(
                    of: iso, with: Date.now.addingTimeInterval(-Double(6 - n * 2) * 86400).formatted(.iso8601)
                )
                .replacingOccurrences(
                    of: id == "price-watch" ? "\"value\":\"\(v.1)\"" : "\"value\":\(v.1)",
                    with: id == "price-watch" ? "\"value\":\"\(v.0)\"" : "\"value\":\(v.0)"
                )
                .replacingOccurrences(
                    of: "\"status\":\"Interview\"", with: n == 0 ? "\"status\":\"Applied\"" : "\"status\":\"Interview\""
                )
                if let b = Board(id: id, json: old) {
                    log.record(from: past, to: b)
                    past = b
                }
            }
            if let b = Board(id: id, json: json) { log.record(from: past, to: b) }
            h[id] = log
        }
        app.pro.setDemo(s, h)
    }

    static let iso = Date.now.addingTimeInterval(-1400).formatted(.iso8601)
    static var jobs: String {
        """
        {"title":"Job search","icon":"briefcase.fill","accent":"blue","summary":"4 new applications today, 1 interview on Thursday.","updated_at":"\(iso)","widgets":[
        {"id":"kpi","type":"stats","items":[{"label":"Applied","value":27,"delta":"+4","trend":"up","tone":"good"},{"label":"Interviews","value":3,"delta":"+1","trend":"up","tone":"good"},{"label":"Offers","value":0},{"label":"Response rate","value":"18%","delta":"+2%","trend":"up","tone":"good"}]},
        {"id":"pipe","type":"kanban","title":"Pipeline","group_by":"status","columns":[{"key":"company","label":"Company"},{"key":"role","label":"Role"},{"key":"status","label":"Status","kind":"status"},{"key":"next","label":"Next step"},{"key":"date","label":"Interview","kind":"date"},{"key":"applied","label":"Applied on","kind":"date"},{"key":"link","label":"Posting","kind":"link"}],"editable":["status"],"options":{"status":["Saved","Applied","Interview","Offer","Rejected"]},"rows":[{"id":"1","company":"Northwind","role":"Senior PM","status":"Interview","next":"Panel, 45 minutes","date":"\(soon)","applied":"\(day(-21))","link":"https://example.com/1"},{"id":"2","company":"Contoso","role":"Product Lead","status":"Applied","next":"Waiting to hear","applied":"\(day(-11))","link":"https://example.com/2"},{"id":"3","company":"Fabrikam","role":"PM, Payments","status":"Applied","next":"Waiting","applied":"\(day(-2))"},{"id":"4","company":"Tailspin","role":"Group PM","status":"Saved","next":"Needs your review"},{"id":"5","company":"Wingtip","role":"PM","status":"Rejected","next":""}]},
        {"id":"wk","type":"chart","title":"Applications per week","style":"bar","series":[{"name":"Applications","points":[{"x":"Nov 3","y":3},{"x":"Nov 10","y":6},{"x":"Nov 17","y":5},{"x":"Nov 24","y":9},{"x":"Dec 1","y":4}]}]},
        {"id":"todo","type":"checklist","title":"For you","items":[{"id":"a","title":"Review the Tailspin posting","done":false},{"id":"b","title":"Prepare a portfolio story for Northwind","done":false},{"id":"c","title":"Update résumé headline","done":true}]},
        {"id":"act","type":"actions","items":[{"label":"Find more","prompt":"Find 5 more roles like the ones I applied to and add them to my job search board.","icon":"magnifyingglass"},{"label":"Prep interview","prompt":"Prepare me for the Northwind interview.","icon":"person.2"}]}]}
        """
    }

    static var prices: String {
        """
        {"title":"Price watch","icon":"tag.fill","accent":"green","summary":"Best price is $1,149, the lowest in 30 days.","updated_at":"\(iso)","widgets":[
        {"id":"k","type":"stats","items":[{"label":"Best price","value":"$1,149","delta":"-$46","trend":"down","tone":"good"},{"label":"Offers","value":7}]},
        {"id":"c","type":"chart","title":"Best price","style":"line","unit":"$","series":[{"name":"Price","points":[{"x":"Nov 26","y":1260},{"x":"Nov 28","y":1199},{"x":"Nov 30","y":1195},{"x":"Dec 1","y":1195},{"x":"Dec 2","y":1149}]}]},
        {"id":"t","type":"table","title":"Offers","columns":[{"key":"seller","label":"Seller"},{"key":"price","label":"Price","kind":"money"},{"key":"link","label":"Link","kind":"link"}],"rows":[{"id":"1","seller":"Shop A","price":1149,"link":"https://example.com/a"},{"id":"2","seller":"Shop B","price":1175,"link":"https://example.com/b"},{"id":"3","seller":"Shop C","price":1199,"link":"https://example.com/c"}]}]}
        """
    }
}

// What the management screens show in sample mode.
extension DemoData {
    static let plugins: ([PluginRow], [PluginOffer]) = (
        [
            ["name": "hermsight-push", "description": "Alerts and phone features", "source": "git", "enabled": true],
            ["name": "browser-browserbase", "description": "Cloud browser for tricky sites", "source": "bundled"],
            ["name": "image-tools", "description": "Make and edit pictures", "source": "bundled", "enabled": true],
        ].compactMap { PluginRow($0) },
        [
            [
                "name": "home-lights", "repo": "https://github.com/example/home-lights",
                "description": "Turn lights on and off", "maintainer": "example", "category": "home",
            ]
        ].compactMap { PluginOffer($0) }
    )
    static let connections: ([ServerRow], [ServerOffer]) = (
        [
            ["name": "calendar", "enabled": true, "tool_count": 8],
            ["name": "notion", "enabled": true, "tool_count": 14],
        ]
        .compactMap { ServerRow($0) },
        [
            ["name": "airtable", "description": "Bases, tables and records", "auth_type": "oauth"],
            ["name": "linear", "description": "Issues and projects", "auth_type": "oauth"],
        ].compactMap { ServerOffer($0) }
    )
    static let abilities: [ToolsetRow] = [
        ["name": "web", "label": "Web search", "description": "Search and read pages", "enabled": true],
        ["name": "browser", "label": "Browser", "description": "Click, type and scroll on sites", "enabled": true],
        ["name": "terminal", "label": "Terminal", "description": "Run commands", "enabled": true],
        ["name": "file", "label": "Files", "description": "Read and change files", "enabled": true],
        ["name": "image_gen", "label": "Pictures", "description": "Make images", "enabled": false],
        ["name": "homeassistant", "label": "Smart home", "description": "Lights, locks, heating", "enabled": false],
    ].compactMap { ToolsetRow($0) }
    static let channels: [ChannelRow] = [
        [
            "id": "telegram", "name": "Telegram", "description": "Message Hermes from Telegram", "enabled": true,
            "configured": true, "state": "connected",
        ],
        [
            "id": "slack", "name": "Slack", "description": "Message Hermes from Slack",
            "docs_url": "https://hermes-agent.nousresearch.com/docs/user-guide/messaging/",
            "env_vars": [
                [
                    "key": "SLACK_BOT_TOKEN", "prompt": "Slack Bot Token (xoxb-...)", "required": true,
                    "is_password": true, "url": "https://slack.example.com",
                    "help":
                        "In your Slack app, add the required bot scopes, install the app to the workspace, then copy OAuth & Permissions > Bot User OAuth Token.",
                ],
                [
                    "key": "SLACK_APP_TOKEN", "prompt": "Slack App Token (xapp-...)", "required": true,
                    "is_password": true, "url": "https://slack.example.com",
                    "help":
                        "In your Slack app, enable Socket Mode, then create Basic Information > App-Level Tokens with the connections:write scope.",
                ],
                [
                    "key": "SLACK_ALLOWED_USERS", "prompt": "Allowed Slack member IDs", "is_password": false,
                    "is_list": true,
                    "help":
                        "In Slack, open your profile, choose More or the three-dot menu, then Copy member ID.",
                ],
                ["key": "SLACK_HOME_CHANNEL", "prompt": "SLACK_HOME_CHANNEL", "is_password": false],
            ],
        ],
        ["id": "discord", "name": "Discord", "description": "Message Hermes from Discord"],
        ["id": "whatsapp", "name": "WhatsApp", "description": "Message Hermes from WhatsApp"],
        ["id": "email", "name": "Email", "description": "Write to Hermes by email"],
    ].compactMap { ChannelRow($0) }
    static let memories: [MemoryNote] = [
        .init(id: "memory:0", text: "Prefers window seats and morning flights.", aboutYou: true),
        .init(id: "memory:1", text: "Looking for a remote product role, not below senior.", aboutYou: true),
        .init(id: "memory:2", text: "The résumé lives in Documents/Career/resume.pdf.", aboutYou: false),
    ]
    /// A believable month, so the usage screen can be looked at without a computer.
    static func usage(days: Int) -> JSONValue {
        let cal = Calendar.current
        var daily: [JSONValue] = []
        var totalIn = 0.0
        var totalOut = 0.0
        var chats = 0
        for n in stride(from: days - 1, through: 0, by: -1) {
            guard let d = cal.date(byAdding: .day, value: -n, to: .now) else { continue }
            // The same every time: a quiet weekend, a busy midweek, one day off.
            let w = cal.component(.weekday, from: d)
            let busy = n % 9 == 4 ? 0.0 : [0.3, 1.0, 1.4, 1.9, 1.2, 0.9, 0.2][w - 1]
            let i = (busy * 310_000).rounded()
            let o = (busy * 42_000).rounded()
            let c = Int((busy * 4).rounded())
            totalIn += i
            totalOut += o
            chats += c
            daily.append([
                "day": .string(d.formatted(.iso8601.year().month().day())), "input_tokens": .number(i),
                "output_tokens": .number(o), "sessions": .number(Double(c)),
            ])
        }
        return [
            "daily": .array(daily),
            "totals": [
                "total_sessions": .number(Double(chats)), "total_input": .number(totalIn),
                "total_output": .number(totalOut), "total_estimated_cost": 0,
            ],
            "tools": [
                ["tool_name": "read_file", "count": 412], ["tool_name": "terminal", "count": 287],
                ["tool_name": "web_search", "count": 143], ["tool_name": "browser_exec", "count": 96],
                ["tool_name": "write_file", "count": 71], ["tool_name": "delegate_task", "count": 18],
            ],
            "skills": [
                "top_skills": [
                    ["skill": "plan", "total_count": 14], ["skill": "github-pr-workflow", "total_count": 6],
                    ["skill": "hermsight-boards", "total_count": 5],
                ]
            ],
            "by_model": [
                [
                    "model": "local/qwen3-coder", "sessions": 61, "input_tokens": .number(totalIn * 0.8),
                    "output_tokens": .number(totalOut * 0.8),
                ],
                [
                    "model": "local/gemma-3", "sessions": 14, "input_tokens": .number(totalIn * 0.2),
                    "output_tokens": .number(totalOut * 0.2),
                ],
            ],
        ]
    }

    static let personality = "Be direct and warm. Short answers for short questions. Say what you checked."
    static let skills: [SkillRow] = [
        ["name": "job-search", "description": "Find roles and prepare applications", "category": "career"],
        ["name": "trip-planner", "description": "Compare flights, hotels and routes", "category": "travel"],
        ["name": "pdf", "description": "Read and fill documents", "category": "documents"],
    ].compactMap { SkillRow($0) }
    static let blueprints: [Blueprint] = [
        [
            "key": "morning-brief", "title": "Morning briefing", "category": "daily",
            "description": "Today’s calendar, weather and anything urgent.", "scheduleHuman": "daily at 08:00",
            "fields": [["name": "time", "type": "time", "label": "What time?", "default": "08:00"]],
        ],
        [
            "key": "price-watch", "title": "Price watch", "category": "shopping",
            "description": "Says when something gets cheaper or is back in stock.", "scheduleHuman": "every 6 hours",
            "fields": [["name": "item", "type": "text", "label": "What should it watch?", "default": ""]],
        ],
    ].compactMap { Blueprint($0) }
}

extension DemoData {
    /// A sample job's recent runs, so its page can be tried without a computer.
    static func runs(for job: String) -> [CronRun] {
        guard job == "j2" else { return [] }
        return [
            CronRun([
                "id": "cron_j2_20261220_080000", "session_id": "cron_j2_20261220_080000", "status": "ok",
                "title": "Morning brief · Dec 20 08:00",
                "started_at": .string(ISO8601DateFormatter().string(from: .now.addingTimeInterval(-3600 * 4))),
            ])
        ].compactMap { $0 }
    }
}
