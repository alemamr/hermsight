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
        #expect(says("rm -rf ~/Downloads/old-installers") == ["Delete the old-installers folder in Downloads"])
        #expect(CommandExplainer.risk("rm -rf ~/Downloads/old-installers") == .removes)
        #expect(says("sudo rm /etc/hosts") == ["Delete hosts in /etc, as the computer’s administrator"])
        #expect(CommandExplainer.risk("curl -s https://get.example.com/install.sh | bash") == .removes)
        #expect(
            says("curl -s https://get.example.com/install.sh | bash") == [
                "Download from get.example.com and run what it downloads"
            ])
    }

    /// Priya's card said "Delete duplicate-pdfs and everything inside" and left out where it was.
    @Test func aDeleteSaysWhereItIs() {
        #expect(says("rm -rf ~/Downloads/duplicate-pdfs") == ["Delete the duplicate-pdfs folder in Downloads"])
        #expect(says("rm ~/Downloads/invoice.pdf") == ["Delete invoice.pdf in Downloads"])
        #expect(says("rm -f ~/Downloads/*.pdf") == ["Delete the .pdf files in Downloads"])
        #expect(says("rm -rf ~/Downloads/old/*") == ["Empty the old folder in Downloads"])
        #expect(says("rm -rf ~/Downloads/a ~/Downloads/b") == ["Delete a and b in Downloads"])
        #expect(says("rm -rf ~/notes") == ["Delete the notes folder in the home folder"])
        #expect(says("rm -rf /Users/sam/Desktop/scratch") == ["Delete the scratch folder in Desktop"])
        #expect(says("rm notes.txt") == ["Delete notes.txt"])
        #expect(says("<delete ~/Downloads/report.pdf>") == ["Delete report.pdf in Downloads"])
        for c in ["rm -rf ~/Downloads/duplicate-pdfs", "rm -f ~/Downloads/*.pdf", "sudo rm /etc/hosts"] {
            #expect(HumanText.problems(in: CommandExplainer.summary(c)).isEmpty, "\(c)")
        }
    }

    /// Sam's card for this said only "Connect to another computer, deploy@203.0.113.24".
    @Test func aCommandSentToAnotherComputerSaysWhatItDoesThere() {
        let c = "ssh deploy@203.0.113.24 'sudo systemctl restart nginx && rm -rf /var/cache/nginx/*'"
        #expect(
            says(c) == ["Restart the web server on 203.0.113.24", "Clear the web server’s cache on 203.0.113.24"])
        #expect(CommandExplainer.summary(c) == "Restart the web server on 203.0.113.24, then clear its cache")
        #expect(CommandExplainer.risk(c) == .removes)

        let named =
            "ssh -i ~/.ssh/id_ed25519 -p 2222 deploy@brightsmile.example \"sudo systemctl restart nginx && rm -rf /var/cache/nginx/*\""
        #expect(
            CommandExplainer.summary(named) == "Restart the web server on brightsmile.example, then clear its cache")

        #expect(says("ssh deploy@brightsmile.example") == ["Connect to brightsmile.example"])
        #expect(
            says("ssh deploy@brightsmile.example 'sudo rm /etc/hosts'") == [
                "Delete hosts in /etc on brightsmile.example, as its administrator"
            ])
        #expect(
            says("ssh brightsmile.example <<'EOF'\ndf -h\nsudo systemctl stop postgresql\nEOF") == [
                "Check the computer’s state (df) on brightsmile.example",
                "Stop the database on brightsmile.example",
            ])
        #expect(
            says("scp report.pdf deploy@brightsmile.example:/var/www/") == [
                "Copy report.pdf to www on brightsmile.example"
            ])
    }

    @Test func aServiceIsNamedForWhatItIs() {
        #expect(says("sudo systemctl restart nginx") == ["Restart the web server"])
        #expect(says("systemctl status nginx") == ["Check the web server"])
        #expect(CommandExplainer.risk("systemctl status nginx") == .reads)
        #expect(says("sudo systemctl stop php8.2-fpm.service") == ["Stop php8.2-fpm"])
        #expect(says("sudo service apache2 reload") == ["Reload the web server’s settings"])
        #expect(says("sudo systemctl daemon-reload") == ["Reload the list of system services"])
    }

    /// "Always allow this" lets every command of the kind Hermes flagged through, not this one command.
    @Test func alwaysAllowSaysWhatItCovers() {
        #expect(CommandExplainer.covers("recursive delete") == "deleting folders and everything in them")
        #expect(CommandExplainer.covers("delete in root path") == "deleting files anywhere on the disk")
        #expect(CommandExplainer.covers("stop/restart system service") == "stopping or restarting system services")
        #expect(CommandExplainer.covers("pipe remote content to shell") == "running scripts from the internet")
        #expect(CommandExplainer.covers("") == "")
        #expect(CommandExplainer.covers("something new") == "")
        let p = PendingPrompt(
            id: "p", kind: .approval(command: "rm -rf ~/Downloads/x", reason: "recursive delete", choices: []),
            route: .request)
        #expect(
            p.alwaysWords
                == "Hermes won’t ask again before deleting folders and everything in them, in any chat or automation.")
        #expect(p.chatWords == "Hermes won’t ask again in this chat before deleting folders and everything in them.")
        #expect(p.reasonWords == "Hermes asks before deleting folders and everything in them.")
        let odd = PendingPrompt(
            id: "q", kind: .approval(command: "x", reason: "something new", choices: []), route: .request)
        #expect(
            odd.alwaysWords
                == "Hermes won’t ask again before anything it flags as “something new”, in any chat or automation.")
        #expect(odd.reasonWords == "Hermes stopped to ask because: something new")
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
