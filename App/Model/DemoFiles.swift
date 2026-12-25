import Foundation
import HermsightKit

/// What the demo's Hermes has made, so the list and the page viewer can be tried without a computer.
enum DemoFiles {
    static let page = "/demo/lisbon/index.html"
    static let notes = "/demo/checkout-fix.md"

    static var made: [MadeFile] {
        func ago(_ h: Double) -> JSONValue { .number(Date.now.timeIntervalSince1970 - h * 3600) }
        let rows: [JSONValue] = [
            [
                "path": .string(page), "kind": "page", "title": "Lisbon weekend", "at": ago(5),
                "session_id": "demo-trip",
            ],
            ["path": .string(notes), "kind": "document", "at": ago(200), "session_id": "demo-code"],
        ]
        return rows.compactMap(MadeFile.init)
    }

    static func text(_ path: String) -> String? { [page: lisbon, notes: fix][path] }

    private static let fix = """
        # Checkout fix

        The total ignored the discount when two codes were used together.

        - The discount is now taken off before tax
        - A test covers two codes at once
        """

    private static let lisbon = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Lisbon weekend</title>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        :root{color-scheme:light dark}body{font:17px -apple-system;margin:0;padding:24px 20px 60px;
        background:light-dark(#fbf7f0,#16130f);color:light-dark(#2a2118,#f3ece2)}
        h1{font-size:30px;margin:0 0 4px}p{margin:0 0 20px;opacity:.75}h2{font-size:19px;margin:28px 0 8px}
        .bar{height:10px;border-radius:5px;background:light-dark(#e8dfd0,#332b22);overflow:hidden}
        .bar i{display:block;height:100%;width:0;background:#c2542d;transition:width .3s}
        button.item{display:block;width:100%;text-align:left;font:inherit;color:inherit;border:0;border-radius:12px;
        padding:14px 16px;margin:8px 0;background:light-dark(#fff,#231d17)}
        button.item[aria-pressed=true]{text-decoration:line-through;opacity:.55}
        </style></head><body>
        <h1>Lisbon weekend</h1><p>Two days, mostly on foot. Tap things as you do them.</p>
        <div class="bar"><i id="fill"></i></div><p id="count" style="margin-top:8px"></p>
        <h2>Saturday</h2><div data-day="Tram 28 before 9 am|Lunch at the market|Castle at sunset"></div>
        <h2>Sunday</h2><div data-day="Pastries in Belém|The tile museum|Ferry across the river"></div>
        <script>
        const items = [];
        const show = () => {
          const n = items.filter(b => b.ariaPressed === 'true').length;
          fill.style.width = 100 * n / items.length + '%';
          count.textContent = n + ' of ' + items.length + ' done';
        };
        for (const day of document.querySelectorAll('[data-day]'))
          for (const t of day.dataset.day.split('|')) {
            const b = document.createElement('button');
            b.className = 'item'; b.textContent = t; b.ariaPressed = 'false';
            b.onclick = () => { b.ariaPressed = b.ariaPressed === 'true' ? 'false' : 'true'; show() };
            day.append(b); items.push(b);
          }
        show();
        </script></body></html>
        """
}
