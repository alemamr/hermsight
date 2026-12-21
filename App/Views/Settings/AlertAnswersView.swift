import SwiftUI
import UIKit

/// What happened to each alert that asked for an answer, read on the phone itself: when it arrived and whether it
/// had its buttons, each button used, and how far the answer got. The same lines go to the computer when it can be
/// reached; this works when it can't.
struct AlertAnswersView: View {
    @State private var notes: [[String: String]] = []

    var body: some View {
        List {
            if notes.isEmpty {
                ContentUnavailableView(
                    "Nothing yet", systemImage: "bell.badge",
                    description: Text("When an alert asks for an answer, what happens to it is listed here."))
            } else {
                Section {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Self.sentence(n)).font(.subheadline)
                            Text(Self.when(n)).font(.caption).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } footer: {
                    Text(
                        "Only times, steps and errors, never what Hermes asked. Kept on this iPhone and sent only to your own computer."
                    )
                }
            }
        }
        .navigationTitle("Alert answers")
        .toolbar {
            if !notes.isEmpty {
                Button("Copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = notes.map { Self.when($0) + "  " + Self.sentence($0) }
                        .joined(separator: "\n")
                }
            }
        }
        .onAppear { notes = ActionNotes.recent() }
        .refreshable { notes = ActionNotes.recent() }
    }

    static func sentence(_ n: [String: String]) -> String {
        var s = n["step"] ?? ""
        if let a = n["action"], !a.isEmpty { s += " (" + (a == "approve" ? "Approve" : a == "deny" ? "Deny" : a) + ")" }
        if let f = n["from"], f != "app" {
            s = (f == "alert" ? "Alert: " : f == "hermes" ? "Hermes: " : f.capitalized + ": ") + s
        }
        if let c = n["category"], c.hasPrefix("none") { s += ", no buttons" }
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    static func when(_ n: [String: String]) -> String {
        let date = n["ts"].flatMap { ISO8601DateFormatter().date(from: $0) }
        let time = date?.formatted(date: .abbreviated, time: .standard) ?? ""
        return [time, n["build"].map { "build " + $0 } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
