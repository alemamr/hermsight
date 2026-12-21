"""What Hermes is doing, drawn in the page it is doing it in: its words, and that it can't get in the way."""
import importlib.util
import pathlib
import unittest

P = pathlib.Path(__file__).parents[1] / "hermsight-push" / "overlay.py"
spec = importlib.util.spec_from_file_location("overlay", P)
O = importlib.util.module_from_spec(spec)
spec.loader.exec_module(O)


class T(unittest.TestCase):
    def test_each_step_in_plain_words(self):
        d = O.describe
        self.assertEqual(d("browser_cdp", {"method": "Page.navigate", "params": {
            "url": "https://dashboard.example.com/apps/8123456/monetization/passes"}})["label"],
            "Opening Monetization › Passes")
        self.assertEqual(d("browser_cdp", {"method": "Runtime.evaluate",
                                           "params": {"expression": "document.body.innerText"}})["label"],
                         "Reading the page")
        self.assertEqual(d("browser_cdp", {"method": "Runtime.evaluate", "params": {
            "expression": "[...document.querySelectorAll('button')].map(b=>b.innerText)"}})["label"],
            "Checking the page for buttons and links")
        click = d("browser_cdp", {"method": "Input.dispatchMouseEvent",
                                  "params": {"type": "mousePressed", "x": 120, "y": 340}})
        self.assertEqual((click["label"], click["x"], click["y"], click["click"]), ("Clicking", 120.0, 340.0, True))
        self.assertEqual(d("browser_cdp", {"method": "Input.insertText", "params": {"text": "secret"}})["label"],
                         "Typing")
        self.assertEqual(d("browser_exec", {"code": "goto('x')"})["label"], "Working in the page")

    def test_it_never_names_a_method_or_shows_what_was_typed(self):
        for method, params in (("Runtime.evaluate", {"expression": "document.querySelector('#pw').value='hunter2'"}),
                               ("Input.insertText", {"text": "hunter2"}), ("Some.unknown", {})):
            label = O.describe("browser_cdp", {"method": method, "params": params})["label"]
            self.assertNotIn(".", label)
            self.assertNotIn("hunter2", label)

    def test_it_cannot_be_clicked_and_changes_no_layout(self):
        s = O.SCRIPT
        self.assertIn("pointer-events:none", s.replace(" ", ""))
        self.assertIn("position:fixed", s.replace(" ", ""))
        self.assertIn("attachShadow({mode: 'closed'})", s)
        self.assertIn("document.documentElement", s, "outside the body, so not in the text Hermes reads")
        self.assertIn("2147483647", s)
        self.assertIn("remove()", s)


if __name__ == "__main__":
    unittest.main()
