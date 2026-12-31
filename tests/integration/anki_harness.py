#!/usr/bin/env python3
"""Small Anki/AnkiConnect harness for the emacs-anki integration test.

Usage:
  anki_harness.py wait URL [TIMEOUT]
  anki_harness.py prepare BASE PORT
  anki_harness.py seed URL DECK
  anki_harness.py cleanup URL DECK
  anki_harness.py check-deck URL DECK
"""

import json
import shutil
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path


def request(url, action, params=None):
    payload = {"action": action, "version": 6, "params": params or {}}
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=data,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=10) as response:
        result = json.loads(response.read().decode("utf-8"))
    if result.get("error"):
        raise RuntimeError(f"AnkiConnect {action} failed: {result['error']}")
    return result.get("result")


def wait(url, timeout=90.0):
    deadline = time.time() + timeout
    last_error = None
    while time.time() < deadline:
        try:
            if request(url, "version") is not None:
                return True
        except Exception as exc:  # Anki may still be starting.
            last_error = exc
        time.sleep(1)
    raise RuntimeError(f"AnkiConnect did not become ready at {url}: {last_error}")


def prepare(base, port):
    """Prepare an isolated Anki base with a profile and addon port."""
    from aqt.profiles import ProfileManager

    base = Path(base)
    addon_dir = base / "addons21" / "2055492159"
    config_path = addon_dir / "config.json"
    if not config_path.exists():
        raise RuntimeError(f"AnkiConnect is not installed in {addon_dir}")
    config = json.loads(config_path.read_text(encoding="utf-8"))
    config["webBindAddress"] = "127.0.0.1"
    config["webBindPort"] = int(port)
    config["apiKey"] = None
    config_path.write_text(json.dumps(config, indent=4) + "\n", encoding="utf-8")

    # AnkiConnect also stores its settings in meta.json; keep that in sync so
    # older and newer addon builds both listen on the requested port.
    meta_path = addon_dir / "meta.json"
    if meta_path.exists():
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        meta.setdefault("config", {})["webBindPort"] = int(port)
        meta["config"]["webBindAddress"] = "127.0.0.1"
        meta_path.write_text(json.dumps(meta) + "\n", encoding="utf-8")

    pm = ProfileManager(str(base))
    pm.setupMeta()
    pm.meta["defaultLang"] = "en"
    pm.create("Test")
    pm.openProfile("Test")
    pm.profileFolder()
    pm.save()


def seed(url, deck):
    request(url, "createDeck", {"deck": deck})
    notes = [
        ("<p>Integration Question 1</p>", "<p>Integration Answer 1</p>"),
        ("<p>Integration Question 2</p>", "<p>Integration Answer 2</p>"),
        ("<p>Integration Question 3</p>", "<p>Integration Answer 3</p>"),
    ]
    note_ids = []
    for front, back in notes:
        note_id = request(
            url,
            "addNote",
            {
                "note": {
                    "deckName": deck,
                    "modelName": "Basic",
                    "fields": {"Front": front, "Back": back},
                    "options": {"allowDuplicate": True},
                    "tags": ["emacs-anki-integration"],
                }
            },
        )
        note_ids.append(note_id)
    cards = request(url, "findCards", {"query": f'deck:"{deck}"'})
    if len(cards) != len(notes):
        raise RuntimeError(f"expected {len(notes)} cards, got {len(cards)}")
    print(f"seeded deck {deck!r} with note ids {note_ids}")


def cleanup(url, deck):
    try:
        note_ids = request(url, "findNotes", {"query": f'deck:"{deck}"'})
        if note_ids:
            request(url, "deleteNotes", {"notes": note_ids})
    finally:
        try:
            request(url, "deleteDecks", {"decks": [deck], "cardsToo": True})
        except Exception as exc:
            print(f"warning: could not delete deck {deck!r}: {exc}", file=sys.stderr)


def check_deck(url, deck):
    cards = request(
        url,
        "findCards",
        {"query": f'deck:"{deck}" is:new -is:suspended'},
    )
    if cards:
        raise RuntimeError(f"cards still new after review: {cards}")


def main(argv):
    if len(argv) < 2:
        raise SystemExit(__doc__)
    command = argv[1]
    if command == "wait":
        timeout = float(argv[3]) if len(argv) > 3 else 90.0
        wait(argv[2], timeout)
    elif command == "prepare":
        prepare(argv[2], argv[3])
    elif command == "seed":
        seed(argv[2], argv[3])
    elif command == "cleanup":
        cleanup(argv[2], argv[3])
    elif command == "check-deck":
        check_deck(argv[2], argv[3])
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
