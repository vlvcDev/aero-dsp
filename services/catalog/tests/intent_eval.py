"""Scores a running intent model on intent_phrasings.json.

    python3 tests/intent_eval.py [--url http://127.0.0.1:8765/v1/systemone]

Not a unit test: it needs the model running (laya-serve). For each case it
asks with every command and only the controls the case is about plus three
others, as the app does (the model sees at most ten), and reports command
accuracy, move accuracy (right direction), and how often "sure" answers
were right, the number to calibrate on.
"""

import argparse
import json
import random
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pedal_catalog.intent import DEFAULT_URL, IntentError, IntentService  # noqa: E402


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", default=DEFAULT_URL)
    args = parser.parse_args()
    data = json.loads((Path(__file__).parent / "intent_phrasings.json").read_text())
    service = IntentService(args.url)
    rng = random.Random(7)
    commands_ok = commands_n = moves_ok = moves_n = sure_ok = sure_n = 0
    started = time.monotonic()
    for case in data["cases"]:
        wanted = case.get("adjust", {})
        others = [c for c in data["controls"] if c["id"] not in wanted]
        controls = [c for c in data["controls"] if c["id"] in wanted] + rng.sample(others, 3)
        rng.shuffle(controls)
        commands = list(data["commands"])
        rng.shuffle(commands)
        try:
            result = service.interpret(case["text"], commands=commands[:8] if "command" not in case
                                       else _with(commands, case["command"]), controls=controls)
        except IntentError as error:
            print(f"error: {case['text']!r}: {error}")
            continue
        if "command" in case:
            commands_n += 1
            got = result["command"]
            right = bool(got) and got["id"] == case["command"]
            commands_ok += right
            if got and got["sure"]:
                sure_n += 1
                sure_ok += right
            print(f"{'ok ' if right else 'BAD'} {case['text']!r} -> {got and got['id']}")
        moves = {a["id"]: a for a in result["adjust"]}
        for control, direction in wanted.items():
            moves_n += 1
            got = moves.get(control)
            right = bool(got) and got["step"].startswith(direction.split("_")[0])
            moves_ok += right
            if got and got["sure"]:
                sure_n += 1
                sure_ok += right
            print(f"{'ok ' if right else 'BAD'} {case['text']!r}: {control} -> {got and got['step']}")
        for control, got in moves.items():
            if control not in wanted:
                print(f"    extra move {control} {got['step']} ({'sure' if got['sure'] else 'unsure'})")
    seconds = time.monotonic() - started
    print(f"\ncommands {commands_ok}/{commands_n}, moves {moves_ok}/{moves_n}, "
          f"sure answers right {sure_ok}/{sure_n}, {seconds / len(data['cases']):.2f} s per request")


def _with(commands, wanted):
    """Eight commands including the wanted one, in a random place."""
    pick = [c for c in commands if c["id"] != wanted][:7]
    pick.insert(random.Random(wanted).randrange(8), next(c for c in commands if c["id"] == wanted))
    return pick


if __name__ == "__main__":
    main()
