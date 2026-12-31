#!/usr/bin/env bash
# Run the integration test against a real Anki + AnkiConnect instance.
#
# By default this creates an isolated temporary Anki base, installs
# AnkiConnect, launches Anki (under xvfb-run when available), seeds a
# temporary deck with two cards, runs tests/emacs-anki-integration.el,
# and removes the deck and base again.
#
# To test an already running Anki/AnkiConnect instead, set:
#   EMACS_ANKI_TEST_URL=http://127.0.0.1:8765
# The script will still create and delete a temporary deck in that collection.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

EMACS="${EMACS:-emacs}"
PYTHON="${PYTHON:-python3}"
PORT="${EMACS_ANKI_TEST_PORT:-8765}"
URL="${EMACS_ANKI_TEST_URL:-http://127.0.0.1:$PORT}"
DECK="emacs-anki-integration-$$"
ANKICONNECT_VERSION="${ANKICONNECT_VERSION:-26.12.28.0}"
ANKICONNECT_SOURCE="${ANKICONNECT_SOURCE:-}"

TEMP_BASE=""
ANKI_PID=""
SEEDED=0

cleanup() {
  local status=$?
  trap - EXIT
  if [ "$SEEDED" -eq 1 ]; then
    "$PYTHON" tests/integration/anki_harness.py cleanup "$URL" "$DECK" || true
  fi
  if [ -n "$ANKI_PID" ]; then
    kill "$ANKI_PID" 2>/dev/null || true
    wait "$ANKI_PID" 2>/dev/null || true
  fi
  if [ -n "$TEMP_BASE" ] && [ -d "$TEMP_BASE" ]; then
    rm -rf -- "$TEMP_BASE"
  fi
  exit "$status"
}
trap cleanup EXIT

if [ -z "${EMACS_ANKI_TEST_URL:-}" ]; then
  if ! command -v anki >/dev/null 2>&1; then
    echo "integration test: 'anki' command not found" >&2
    exit 1
  fi

  TEMP_BASE="$(mktemp -d "${TMPDIR:-/tmp}/emacs-anki-integration.XXXXXX")"
  mkdir -p "$TEMP_BASE/addons21/2055492159"

  if [ -n "$ANKICONNECT_SOURCE" ]; then
    cp -R "$ANKICONNECT_SOURCE"/. "$TEMP_BASE/addons21/2055492159/"
  else
    TARBALL="$TEMP_BASE/anki-connect.tar.gz"
    EXTRACT="$TEMP_BASE/anki-connect-src"
    echo "integration test: downloading AnkiConnect $ANKICONNECT_VERSION"
    curl -fsSL --retry 3 \
      "https://github.com/FooSoft/anki-connect/archive/refs/tags/${ANKICONNECT_VERSION}.tar.gz" \
      -o "$TARBALL"
    mkdir -p "$EXTRACT"
    tar -xzf "$TARBALL" -C "$EXTRACT" --strip-components=1
    cp -R "$EXTRACT/plugin"/. "$TEMP_BASE/addons21/2055492159/"
  fi

  "$PYTHON" tests/integration/anki_harness.py prepare "$TEMP_BASE" "$PORT"

  RUNNER=()
  if command -v xvfb-run >/dev/null 2>&1; then
    RUNNER=(xvfb-run -a)
  elif [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
    export QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-offscreen}"
  fi

  echo "integration test: starting isolated Anki on port $PORT"
  env \
    ANKI_SOFTWAREOPENGL=1 \
    LIBGL_ALWAYS_SOFTWARE=1 \
    QTWEBENGINE_DISABLE_SANDBOX=1 \
    QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-xcb}" \
    "${RUNNER[@]}" anki -b "$TEMP_BASE" -p Test \
    >"$TEMP_BASE/anki.log" 2>&1 &
  ANKI_PID=$!

  if ! "$PYTHON" tests/integration/anki_harness.py wait "$URL" 120; then
    echo "integration test: AnkiConnect did not start; Anki log:" >&2
    cat "$TEMP_BASE/anki.log" >&2 || true
    exit 1
  fi
else
  echo "integration test: using existing AnkiConnect at $URL"
fi

"$PYTHON" tests/integration/anki_harness.py seed "$URL" "$DECK"
SEEDED=1

EMACS_ANKI_TEST_URL="$URL" \
EMACS_ANKI_TEST_DECK="$DECK" \
  "$EMACS" --batch -L "$ROOT" -l tests/emacs-anki-integration.el

"$PYTHON" tests/integration/anki_harness.py check-deck "$URL" "$DECK"
echo "emacs-anki integration checks passed"
