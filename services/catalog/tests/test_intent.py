import json
import sys
import tempfile
import unittest
from pathlib import Path

CATALOG_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(CATALOG_ROOT))

from pedal_catalog.intent import IntentError, IntentService, MAX_COMMANDS  # noqa: E402
from pedal_catalog.server import handle_request  # noqa: E402


class FakeModel:
    """Answers each question from a table; records what it was sent."""

    def __init__(self, answers=None, fail=None):
        self.answers = answers or {}
        self.fail = fail
        self.sent = []

    def send(self, request):
        body = json.loads(request.data)
        self.sent.append(body)
        if self.fail:
            raise IntentError(self.fail)
        return {"answers": {q: self.answers[q] for q in body["questions"] if q in self.answers}}


def answer(choice, p, route=None):
    out = {"choice": choice, "probabilities": {choice: p}}
    if route:
        out["route"] = route
    return out


COMMANDS = [
    {"id": "go.practice.chords", "title": "Chords"},
    {"id": "menu.Riff Vault", "title": "Riff Vault"},
]
CONTROLS = [
    {"id": "AMP/amp_treble_db", "label": "amp treble", "value": "-2 dB"},
    {"id": "AMP/amp_bass_db", "label": "amp bass", "value": "0 dB"},
    {"id": "CAB/cabinet_high_cut_hz", "label": "cab high cut", "value": "off"},
]


class IntentServiceTest(unittest.TestCase):
    def test_asks_only_about_the_apps_own_options(self):
        model = FakeModel({"command": answer("c1", 0.9, "auto")})
        result = IntentService(transport=model).interpret(
            "open my saved riffs", screen="pedals", commands=COMMANDS
        )
        self.assertEqual(result["command"]["id"], "menu.Riff Vault")
        self.assertTrue(result["command"]["sure"])
        sent = model.sent[0]
        self.assertEqual(sent["state"], {"request": "open my saved riffs", "screen": "pedals"})
        criteria = sent["questions"]["command"]["criteria"]
        self.assertEqual(set(criteria), {"c0", "c1", "none"})
        self.assertEqual(criteria["c0"], "Chords")

    def test_none_or_an_unknown_option_is_no_command(self):
        for choice in ("none", "c9"):
            model = FakeModel({"command": answer(choice, 0.95, "auto")})
            result = IntentService(transport=model).interpret("x", commands=COMMANDS)
            self.assertIsNone(result["command"])

    def test_controls_move_by_steps_and_keep_is_dropped(self):
        model = FakeModel(
            {
                "k0": answer("lower", 0.8, "auto"),
                "k1": answer("keep", 0.9, "auto"),
                "k2": answer("lower_lot", 0.7, "review"),
            }
        )
        result = IntentService(transport=model).interpret("darker", controls=CONTROLS)
        self.assertIsNone(result["command"])
        self.assertEqual(
            [(a["id"], a["step"], a["sure"]) for a in result["adjust"]],
            [("AMP/amp_treble_db", "lower", True), ("CAB/cabinet_high_cut_hz", "lower_lot", False)],
        )
        question = model.sent[0]["questions"]["k0"]
        self.assertIn("amp treble (now -2 dB)", question["instructions"])
        self.assertEqual(len(question["criteria"]), 5)

    def test_without_a_route_confidence_decides(self):
        model = FakeModel({"command": answer("c0", 0.4)})
        service = IntentService(transport=model, min_confidence=0.6)
        self.assertFalse(service.interpret("chords?", commands=COMMANDS)["command"]["sure"])

    def test_an_over_confident_auto_below_the_floor_is_not_sure(self):
        model = FakeModel({"command": answer("c0", 0.3, "auto")})
        self.assertFalse(
            IntentService(transport=model).interpret("c", commands=COMMANDS)["command"]["sure"]
        )

    def test_abstain_means_no_answer(self):
        model = FakeModel({"command": {"choice": "c0", "abstain": True}})
        self.assertIsNone(IntentService(transport=model).interpret("c", commands=COMMANDS)["command"])

    def test_requests_stay_small(self):
        model = FakeModel()
        many = [{"id": f"cmd{i}", "title": "x" * 200} for i in range(30)]
        controls = [{"id": f"k{i}", "label": "y" * 200} for i in range(30)]
        IntentService(transport=model).interpret("z" * 999, commands=many, controls=controls)
        sent = model.sent[0]
        self.assertEqual(len(sent["questions"]["command"]["criteria"]), MAX_COMMANDS + 1)
        self.assertLessEqual(len(sent["questions"]), 1 + 10)
        self.assertEqual(len(sent["state"]["request"]), 200)
        self.assertTrue(all(len(v) <= 60 for v in sent["questions"]["command"]["criteria"].values()))

    def test_nothing_to_do_is_an_error(self):
        service = IntentService(transport=FakeModel())
        with self.assertRaises(IntentError):
            service.interpret("  ", commands=COMMANDS)
        with self.assertRaises(IntentError):
            service.interpret("hello")

    def test_status(self):
        self.assertTrue(IntentService(transport=FakeModel()).status()["available"])
        down = IntentService(transport=FakeModel(fail="The intent model is not running"))
        self.assertEqual(
            down.status(), {"available": False, "reason": "The intent model is not running"}
        )
        self.assertFalse(IntentService(None).status()["available"])


class IntentRequestTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.models = Path(self.folder.name) / "models"
        self.database = Path(self.folder.name) / "catalog.db"

    def tearDown(self):
        self.folder.cleanup()

    def request(self, message_type, payload, intent):
        return handle_request(
            {"api": 1, "id": "r1", "type": message_type, "payload": payload},
            self.models,
            self.database,
            intent=intent,
        )

    def test_interpret_over_the_socket_protocol(self):
        model = FakeModel({"command": answer("c0", 0.9, "auto"), "k0": answer("raise", 0.8, "auto")})
        response = self.request(
            "intent_interpret",
            {"text": "brighter chords", "commands": COMMANDS, "controls": CONTROLS[:1]},
            IntentService(transport=model),
        )
        self.assertEqual(response["type"], "intent", response)
        self.assertEqual(response["payload"]["command"]["id"], "go.practice.chords")
        self.assertEqual(response["payload"]["adjust"][0]["step"], "raise")

    def test_unconfigured_and_bad_payloads(self):
        self.assertFalse(self.request("intent_status", {}, None)["payload"]["available"])
        self.assertEqual(self.request("intent_interpret", {"text": "x"}, None)["type"], "error")
        bad = self.request(
            "intent_interpret", {"text": 3, "commands": []}, IntentService(transport=FakeModel())
        )
        self.assertEqual(bad["payload"]["code"], "invalid_payload")
        down = self.request(
            "intent_interpret",
            {"text": "x", "commands": COMMANDS},
            IntentService(transport=FakeModel(fail="The intent model is not running")),
        )
        self.assertEqual(down["payload"]["code"], "intent_error")


if __name__ == "__main__":
    unittest.main()
