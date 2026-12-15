import Foundation

/// Public places. Written by tools/links.py from Config/public.json; empty until the project is published.
nonisolated enum Links {
    static let repo: String? = "alemamr/hermsight"
    static let site: String? = "https://alemamr.github.io/hermsight"
    static let contact: String? = "handheldhermes@gmail.com"
    static var source: URL? { repo.flatMap { URL(string: "https://github.com/\($0)") } }
    static var privacy: URL? { site.flatMap { URL(string: $0 + "/privacy.html") } }
    static var support: URL? { site.flatMap { URL(string: $0 + "/support.html") } }
}
