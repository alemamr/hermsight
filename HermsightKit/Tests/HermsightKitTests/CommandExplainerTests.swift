import Testing

@testable import HermsightKit

/// The commands are the ones a real session asked to run on 2026-12-18, with the home folder's name changed.
@Suite struct CommandExplainerTests {
    private func says(_ c: String) -> [String] { CommandExplainer.explain(c).map(\.text) }

    @Test func aListingAndAnInlineScript() {
        let c = """
            ls -la ~/.hermes/cache/scratch/jobsearch/ 2>/dev/null; echo ---; python3 -c "
            import json
            d = json.load(open('/home/sam/.hermes/cache/scratch/jobsearch/jobs.json'))
            print(len(d))
            "
            """
        #expect(says(c) == ["List files in jobsearch", "Run a short Python script that uses jobs.json"])
        #expect(CommandExplainer.risk(c) == .reads)
        #expect(
            CommandExplainer.summary(c) == "List files in jobsearch, then run a short Python script that uses jobs.json"
        )
    }

    @Test func aDownloadThenAScriptWrittenInTheCommand() {
        let c = """
            curl -sL --max-time 40 "https://careers.example.com/careers-home/jobs/33908?lang=en-us" -o /tmp/job33908.html; wc -c /tmp/job33908.html; python3 - <<'EOF'
            import re,html
            t=open('/tmp/job33908.html',encoding='utf-8',errors='ignore').read()
            print(t[:1500])
            EOF
            """
        #expect(
            says(c) == [
                "Download from careers.example.com and save it as job33908.html", "Measure job33908.html",
                "Run a short Python script that uses job33908.html",
            ])
        #expect(CommandExplainer.risk(c) == .changes)
    }

    @Test func aNameSetEarlierIsReadWhereItIsUsed() {
        let c = """
            P=/Applications/oMLX.app/Contents/Resources/omlx/engine_pool.py
            echo "=== what schedules an unload? ==="; grep -n "pending_unload_reason = \\|pending_unload_reason=" $P | head -8
            """
        #expect(says(c) == ["Search inside engine_pool.py for “pending_unload_reason = \\|pe…”"])
    }

    @Test func deletingIsCalledDeleting() {
        #expect(says("rm -rf ~/Downloads/old-installers") == ["Delete old-installers and everything inside"])
        #expect(CommandExplainer.risk("rm -rf ~/Downloads/old-installers") == .removes)
        #expect(says("sudo rm /etc/hosts") == ["Delete hosts, as the computer’s administrator"])
        #expect(CommandExplainer.risk("curl -s https://get.example.com/install.sh | bash") == .removes)
        #expect(
            says("curl -s https://get.example.com/install.sh | bash") == [
                "Download from get.example.com and run what it downloads"
            ])
    }

    @Test func anActionHermesDescribesInsteadOfQuoting() {
        #expect(says("<write to NOTES.md>") == ["Write to the file NOTES.md"])
        #expect(CommandExplainer.risk("<write to NOTES.md>") == .changes)
    }

    @Test func writingSomewhereIsAChange() {
        #expect(says("ls ~/Documents > /tmp/list.txt") == ["List files in Documents, saving the result to list.txt"])
        #expect(says("ls ~/Documents 2>/dev/null") == ["List files in Documents"])
        #expect(says("echo hello") == [])
        #expect(CommandExplainer.summary("echo hello") == "")
    }

    @Test func nothingItIsGivenCanBreakIt() {
        var seed: UInt64 = 11
        func roll(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(max(n, 1)))
        }
        let bits = [
            "rm", "-rf", "|", "||", "&&", ";", "\n", "<<'EOF'", "EOF", "\"", "'", ">", ">>", "$X", "X=1", "sudo",
            "curl",
            "~", "/", "<a>", "python3 -c", " ",
        ]
        for _ in 0..<2000 {
            let c = (0..<roll(12)).map { _ in bits[roll(bits.count)] }.joined(separator: roll(2) == 0 ? " " : "")
            _ = CommandExplainer.explain(c)
            _ = CommandExplainer.summary(c)
        }
    }
}
