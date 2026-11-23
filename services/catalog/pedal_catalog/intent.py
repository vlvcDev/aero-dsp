"""The command bar's intent model (docs/command-bar-plan.md, layer 3).

A local decision model, Laya (Apache-2.0, served by ``laya-serve``), reads a
request the bar's own search couldn't settle ("make it darker", "the echo
thing, quieter") and answers typed questions about it:

* which of a few candidate commands it means (a ``choice``), and
* for each candidate control, which way and how far to move it (a
  ``choice`` among five steps).

Laya never invents an action: the options are the bar's own commands and
the rig's own controls, sent by the app. The model's context is small
(about 320 tokens of state), so the app sends at most a handful of
candidates and controls, and every label is cut short.

The endpoint speaks TypeSafe's SystemOne protocol, which ``laya-serve``
implements; it runs on this machine and nothing leaves it unless the URL is
pointed elsewhere on purpose.
"""

from __future__ import annotations

import json
import urllib.error
import urllib.request
from dataclasses import dataclass
from typing import Any, Mapping, Protocol, Sequence

DEFAULT_URL = "http://127.0.0.1:8765/v1/systemone"

#: Steps a control can move, smallest first. The app turns a step into a
#: value in the control's own range.
STEPS = ("lower_lot", "lower", "keep", "raise", "raise_lot")
_STEP_CRITERIA = {
    "lower_lot": "turn it down a lot",
    "lower": "turn it down a little",
    "keep": "leave it as it is; the request is not about this",
    "raise": "turn it up a little",
    "raise_lot": "turn it up a lot",
}

#: At most this many commands and controls go to the model per request.
MAX_COMMANDS = 8
MAX_CONTROLS = 10
_NONE = "none"


class IntentError(RuntimeError):
    """A safe error from the intent model."""


class IntentTransport(Protocol):
    def send(self, request: urllib.request.Request) -> dict[str, Any]: ...


class UrllibIntentTransport:
    def send(self, request: urllib.request.Request) -> dict[str, Any]:
        try:
            with urllib.request.urlopen(request, timeout=8) as response:
                payload = json.loads(response.read())
        except urllib.error.HTTPError as error:
            raise IntentError(f"The intent model refused the request ({error.code})") from error
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            raise IntentError("The intent model is not running") from error
        if not isinstance(payload, dict):
            raise IntentError("The intent model returned an invalid response")
        return payload


@dataclass(frozen=True)
class Pick:
    """An answer and how sure the model is. ``sure`` follows the model's own
    ``route`` ("auto" vs "review") when it gives one, since its raw
    probabilities run over-confident."""

    value: str
    confidence: float
    sure: bool


class IntentService:
    def __init__(
        self,
        url: str | None = DEFAULT_URL,
        *,
        api_key: str | None = None,
        model: str = "laya",
        transport: IntentTransport | None = None,
        min_confidence: float = 0.6,
    ) -> None:
        self.url = url
        self.api_key = api_key
        self.model = model
        self.transport = transport or UrllibIntentTransport()
        self.min_confidence = min_confidence

    @property
    def configured(self) -> bool:
        return bool(self.url)

    def status(self) -> dict[str, Any]:
        """Whether the model answers right now (a tiny question)."""
        if not self.configured:
            return {"available": False, "reason": "not configured"}
        try:
            self._request(
                {"request": "ping"},
                {"ok": {"type": "choice", "instructions": "Reply yes.", "criteria": {"yes": "yes", "no": "no"}}},
            )
        except IntentError as error:
            return {"available": False, "reason": str(error)}
        return {"available": True, "model": self.model}

    def interpret(
        self,
        text: str,
        *,
        screen: str = "",
        commands: Sequence[Mapping[str, Any]] = (),
        controls: Sequence[Mapping[str, Any]] = (),
    ) -> dict[str, Any]:
        """What ``text`` asks for, as answers over the app's own options.

        ``commands``: ``[{"id", "title"}]``, best first (the bar's search).
        ``controls``: ``[{"id", "label", "value"}]`` on the current rig.

        Returns ``{"command": Pick|None, "adjust": [{"id", "step",
        "confidence", "sure"}]}``; commands and steps the model isn't sure
        of are left for the bar to show as suggestions.
        """
        text = " ".join(str(text).split())[:200]
        if not text:
            raise IntentError("Nothing to interpret")
        commands = [c for c in commands if c.get("id")][:MAX_COMMANDS]
        controls = [c for c in controls if c.get("id")][:MAX_CONTROLS]
        if not commands and not controls:
            raise IntentError("Nothing to choose from")

        state: dict[str, Any] = {"request": text}
        if screen:
            state["screen"] = str(screen)[:40]
        questions: dict[str, Any] = {}
        command_keys: dict[str, str] = {}
        if commands:
            criteria = {}
            for index, command in enumerate(commands):
                key = f"c{index}"
                command_keys[key] = str(command["id"])
                criteria[key] = str(command.get("title", command["id"]))[:48]
            criteria[_NONE] = "none of these; the request is about something else"
            questions["command"] = {
                "type": "choice",
                "instructions": "Which of these does the guitarist's request ask for?",
                "criteria": criteria,
            }
        for index, control in enumerate(controls):
            label = str(control.get("label", control["id"]))[:40]
            value = control.get("value")
            now = f" (now {value})" if isinstance(value, (str, int, float)) else ""
            questions[f"k{index}"] = {
                "type": "choice",
                "instructions": f"To do what the guitarist asks, how should {label}{now} change?",
                "criteria": dict(_STEP_CRITERIA),
            }

        response = self._request(state, questions)
        answers = response.get("answers")
        if not isinstance(answers, dict):
            raise IntentError("The intent model returned no answers")

        command = None
        if commands:
            pick = self._pick(answers.get("command"))
            if pick is not None and pick.value in command_keys:
                command = {
                    "id": command_keys[pick.value],
                    "confidence": pick.confidence,
                    "sure": pick.sure,
                }
        adjust = []
        for index, control in enumerate(controls):
            pick = self._pick(answers.get(f"k{index}"))
            if pick is None or pick.value not in STEPS or pick.value == "keep":
                continue
            adjust.append(
                {
                    "id": str(control["id"]),
                    "step": pick.value,
                    "confidence": pick.confidence,
                    "sure": pick.sure,
                }
            )
        adjust.sort(key=lambda a: a["confidence"], reverse=True)
        return {"command": command, "adjust": adjust}

    def _pick(self, answer: Any) -> Pick | None:
        if not isinstance(answer, dict) or answer.get("abstain") is True:
            return None
        choice = answer.get("choice")
        if not isinstance(choice, str):
            return None
        confidence = answer.get("answer_confidence")
        probabilities = answer.get("probabilities")
        if not isinstance(confidence, (int, float)) and isinstance(probabilities, dict):
            confidence = probabilities.get(choice)
        if not isinstance(confidence, (int, float)) or isinstance(confidence, bool):
            confidence = 0.0
        confidence = max(0.0, min(1.0, float(confidence)))
        route = answer.get("route")
        sure = route == "auto" if isinstance(route, str) else confidence >= self.min_confidence
        return Pick(choice, confidence, sure and confidence >= self.min_confidence)

    def _request(self, state: dict[str, Any], questions: dict[str, Any]) -> dict[str, Any]:
        if not self.url:
            raise IntentError("The intent model is not configured")
        headers = {"Content-Type": "application/json"}
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"
        request = urllib.request.Request(
            self.url,
            data=json.dumps(
                {"model": self.model, "state": state, "questions": questions},
                separators=(",", ":"),
            ).encode(),
            headers=headers,
            method="POST",
        )
        return self.transport.send(request)
