import Foundation
import Testing

@testable import HermsightKit

/// Approvals said "Run a short Python script", which nobody can decide on.
struct ScriptReaderTests {
    private func says(_ c: String) -> [String] { CommandExplainer.explain(c).map(\.text) }

    /// The shape Hermes sends for a script of its own.
    @Test func aScriptHermesWroteSaysWhatItTouches() {
        let c = """
            execute_code <<'PY'
            # Collect the monthly fee of each bank and save a table
            import csv, requests
            OUT = "/home/sam/Documents/banks.csv"
            r = requests.get("https://www.bluevine.com/business-checking", timeout=20)
            old = open("/home/sam/Documents/notes.txt").read()
            with open(OUT, "w") as f:
                csv.writer(f).writerow(["Bluevine", 0])
            PY
            """
        #expect(says(c) == ["Get pages from bluevine.com", "Read notes.txt", "Write to banks.csv"])
        #expect(CommandExplainer.risk(c) == .changes)
        #expect(CommandExplainer.purpose(c) == "Collect the monthly fee of each bank and save a table")
        #expect(
            CommandExplainer.summary(c) == "Get pages from bluevine.com, then read notes.txt, then write to banks.csv")
    }

    @Test func deletingInsideAScriptIsCalledDeleting() {
        let c = """
            python3 - <<'EOF'
            import shutil, os
            from pathlib import Path
            shutil.rmtree("/home/sam/Downloads/old-installers")
            os.remove(path)
            Path("/tmp/a.txt").unlink()
            EOF
            """
        #expect(CommandExplainer.risk(c) == .removes)
        #expect(says(c).joined().contains("the folder old-installers and everything in it"))
        #expect(
            says(c).joined().contains("files it picks while it runs"),
            "a name built while it runs is said to be unknown")
    }

    @Test func aProgramStartedByAScriptIsExplainedToo() {
        let c = "python3 -c \"import subprocess; subprocess.run(['git', 'push', 'origin', 'main'])\""
        #expect(says(c) == ["Send the project’s changes to its Git server"])
        #expect(says("python3 -c 'import os; os.system(\"rm -rf /tmp/build\")'").first?.contains("Delete") == true)
    }

    @Test func sendingIsNotCalledReading() {
        let c = "execute_code <<'PY'\nimport requests\nrequests.post('https://api.example.com/v1/orders', json=d)\nPY"
        #expect(says(c) == ["Send information to api.example.com"])
        #expect(CommandExplainer.risk(c) == .changes)
    }

    @Test func addressesGoneThroughInALoopAreNamed() {
        let c = """
            execute_code <<'PY'
            import requests
            for u in ["https://www.novo.co/pricing", "https://relayfi.com/pricing"]:
                print(requests.get(u).text[:200])
            PY
            """
        #expect(says(c) == ["Get pages from novo.co and relayfi.com"])
        #expect(CommandExplainer.risk(c) == .reads)
    }

    @Test func aSumIsSaidToBeASum() {
        #expect(
            says("python3 -c 'print(12 * 14.99)'") == [
                "Run a short Python script that only works something out and prints it"
            ])
    }

    @Test func hiddenCodeIsNeverCalledHarmless() {
        let c = "execute_code <<'PY'\nimport base64\nexec(base64.b64decode('cHJpbnQoMSk='))\nPY"
        #expect(says(c) == ["Run code that is hidden inside the script, so what it does can’t be told"])
        #expect(CommandExplainer.risk(c) == .removes)
    }

    @Test func hermessOwnToolsInAScript() {
        let c = """
            execute_code <<'PY'
            from hermes_tools import web_search, web_extract, write_file
            hits = web_search("free business checking Ohio LLC")
            page = web_extract(["https://www.lendio.com/banks"])
            write_file("/home/sam/banks.md", page)
            PY
            """
        #expect(
            says(c) == [
                "Get pages from lendio.com", "Search the web for “free business checking Ohio LLC”",
                "Write to banks.md",
            ])
    }

    @Test func theCardSaysWhy() {
        var t = Transcript()
        t.addLocal(id: "u", text: "Clean up my downloads", attachments: [], date: .now)
        #expect(t.why("rm -rf ~/Downloads/x") == "You asked: Clean up my downloads")
        t.apply(.init(type: "message.start", sessionID: "s", payload: [:]))
        t.apply(.init(type: "message.delta", sessionID: "s", payload: ["text": "The old installers can go."]))
        #expect(t.why("rm -rf ~/Downloads/x") == "Why: The old installers can go.")
        #expect(
            t.why("python3 - <<'EOF'\n# Count the files left over\nprint(1)\nEOF") == "Why: Count the files left over")
    }

    @Test func theAlertSaysWhatItIsFor() throws {
        let e = try #require(
            InboxEvent([
                "id": "a", "kind": "approval", "title": "Approval needed", "body": "rm -rf ~/Downloads/x",
                "ts": "2026-12-23T21:00:00Z", "about": "Clean up my downloads",
            ]))
        #expect(e.about == "Clean up my downloads")
    }

    @Test func aRetryThatWentThroughStopsCountingDown() {
        let w = "Waiting for the model, retrying in 5 s (try 2 of 3)"
        #expect(HermesStatus.afterWait(w, waited: 4) == w)
        #expect(HermesStatus.afterWait(w, waited: 14) == "Asked the model again, waiting for it to begin (try 2 of 3)")
    }

    @Test func nothingItIsGivenCanBreakIt() {
        var g = SystemRandomNumberGenerator()
        let bits = [
            "open(", ")", "\"", "'", "[", "requests.get(", "https://", "\n", "x", ",", "Path(", ".unlink(", "{", "=",
            "é", "exec(",
        ]
        for _ in 0..<1500 {
            let s = (0..<20).map { _ in bits.randomElement(using: &g)! }.joined()
            _ = CommandExplainer.explain("execute_code <<'PY'\n\(s)\nPY")
            _ = CommandExplainer.purpose("python3 -c \"\(s)\"")
        }
    }
}
