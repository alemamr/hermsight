import Testing

@testable import HermsightKit

/// The causes a person can do something about get named first, with what to do next. Each error here is the
/// kind a real job prints, with the names changed.
@Suite struct FailureTests {
    private func readable(_ f: Failure) {
        for s in [f.what, f.why, f.next, f.line, f.action] {
            #expect(HumanText.problems(in: s).isEmpty, "\(s)")
            #expect(!s.contains("—") && !s.contains("–"), "\(s)")
        }
    }

    /// Sam's invoice reminders read "The script behind it stopped partway." The traceback said why.
    @Test(arguments: [
        """
        Traceback (most recent call last):
          File "/home/sam/.hermes/scripts/invoice_reminders.py", line 58, in <module>
            server.login(user, password)
        smtplib.SMTPAuthenticationError: (535, b'5.7.8 Username and Password not accepted. Learn more at\\n5.7.8  https://support.google.com/mail/?p=BadCredentials')
        """,
        "Script exited with code 1\nstderr: Username and Password not accepted",
        "SMTP error 535: password not accepted",
        "535 5.7.8 Authentication credentials invalid",
        "imaplib.IMAP4.error: b'[AUTHENTICATIONFAILED] Invalid credentials (Failure)'",
    ]) func aRejectedEmailPasswordSaysSo(_ error: String) {
        let f = Failure(error)
        #expect(f.cause == .emailSignIn)
        #expect(f.what == "Your email password was rejected.")
        #expect(f.line == "Your email password was rejected.")
        #expect(f.next == "Sign in to your email again, and Hermes can save a password that works.")
        #expect(f.action == "Sign in")
        #expect(f.prompt(job: "Invoice reminders").contains("sign-in page in your browser"))
        readable(f)
    }

    @Test func aLineNumberIsNotAMailServerCode() {
        let f = Failure("Traceback (most recent call last):\n  File \"/x/job.py\", line 535, in main\nValueError: bad")
        #expect(f.cause == nil)
        #expect(f.action == "Ask Hermes to fix it")
    }

    /// Alex's backup said "The script behind it stopped partway." It had run out of room.
    @Test(arguments: [
        ("OSError: [Errno 28] No space left on device: '/Volumes/Backup/2026-12-20.tar'", "The disk “Backup” is full."),
        ("rsync: write failed on \"/mnt/data/photos/a.jpg\": No space left on device (28)", "The disk “data” is full."),
        ("Error: ENOSPC: no space left on device, write", "A disk it saves to is full."),
        ("tar: backup.tar: Cannot write: Disk quota exceeded", "A disk it saves to is full."),
    ]) func aFullDiskSaysSo(_ error: String, _ what: String) {
        let f = Failure(error)
        #expect(f.cause == .diskFull)
        #expect(f.what == what)
        #expect(f.why == "It had no room left to save what it was writing.")
        #expect(f.next == "Free up space on that disk, or ask Hermes what is taking it up. Then run it again.")
        #expect(f.prompt(job: "Backup").contains("ask me before deleting anything"))
        readable(f)
    }

    @Test(arguments: [
        "PermissionError: [Errno 13] Permission denied: '/Users/Sam/Documents/clients.csv'",
        "rm: /private/var/db/x: Operation not permitted",
        "Error: EACCES: permission denied, open '/srv/app/config.json'",
        "Script exited with code 126\nstderr: bash: ./run.sh: Permission denied",
        "OSError: [Errno 1] Operation not permitted: '/Users/Sam/Library/Mail'",
    ]) func notBeingAllowedSaysSo(_ error: String) {
        let f = Failure(error)
        #expect(f.cause == .notAllowed)
        #expect(f.what == "The computer didn’t let it open something it needs.")
        #expect(f.next.hasPrefix("Ask Hermes to fix it."))
        readable(f)
    }

    @Test func anotherComputerTurningDownItsSignInIsNotAFileProblem() {
        let f = Failure("deploy@brightsmile.example: Permission denied (publickey).")
        #expect(f.cause == .notAllowed)
        #expect(f.what == "Another computer turned down its sign-in.")
        readable(f)
    }

    @Test(arguments: [
        (
            "ssh: Could not resolve hostname brightsmile.example: nodename nor servname provided, or not known",
            "It couldn’t reach brightsmile.example."
        ),
        ("socket.gaierror: [Errno -2] Name or service not known", "It couldn’t reach a computer or service it needs."),
        (
            "curl: (7) Failed to connect to api.example.com port 443 after 3 ms: Connection refused",
            "It couldn’t reach api.example.com."
        ),
        ("OSError: [Errno 101] Network is unreachable", "It couldn’t reach a computer or service it needs."),
        ("ssh: connect to host 203.0.113.24 port 22: Operation timed out", "It couldn’t reach 203.0.113.24."),
        (
            "requests.exceptions.ConnectTimeout: HTTPSConnectionPool(host='api.example.com', port=443): Max retries exceeded with url: /v1 (Caused by ConnectTimeoutError(<urllib3.connection.HTTPSConnection object at 0x10f>, 'Connection to api.example.com timed out. (connect timeout=10)'))",
            "It couldn’t reach api.example.com."
        ),
    ]) func anUnreachableComputerSaysSo(_ error: String, _ what: String) {
        let f = Failure(error)
        #expect(f.cause == .unreachable)
        #expect(f.what == what)
        #expect(f.next == "Check that it is up and that this computer is online, then run it again.")
        readable(f)
    }

    /// Waiting too long for an answer from a service that was reached is a different thing, and keeps its words.
    @Test func aSlowAnswerIsNotAnUnreachableHost() {
        let f = Failure(
            "requests.exceptions.ReadTimeout: HTTPSConnectionPool(host='api.example.com', port=443): Read timed out.")
        #expect(f.cause == nil)
        #expect(f.why == "It ran out of time waiting for an answer.")
    }

    @Test func aCauseLeadsTheListsAndTheCard() {
        let e = InboxEvent(
            id: "f", kind: .failed, title: "Backup",
            body: "OSError: [Errno 28] No space left on device: '/Volumes/Backup/x'",
            date: .now)
        #expect(e.displaySummary == "The disk “Backup” is full.")
    }
}
