#!/usr/bin/env bash
# Start Abstract Keyboard under Wine.
#   ./run-wine.sh [--llm /path/model.gguf]
# AHK=/path/AutoHotkey64.exe if it is not found automatically.
set -u
cd "$(dirname "$(readlink -f "$0")")" || exit 1

model=""
if [ "${1:-}" = "--llm" ]; then model="$(readlink -f "${2:?--llm needs a .gguf path}")"; fi

command -v wine >/dev/null || { echo "wine is not installed" >&2; exit 1; }
if [ -z "${AHK:-}" ]; then
    for f in ./AutoHotkey64.exe "${WINEPREFIX:-$HOME/.wine}"/drive_c/"Program Files"/AutoHotkey/v2/AutoHotkey64.exe \
             "${WINEPREFIX:-$HOME/.wine}"/drive_c/"Program Files"/AutoHotkey/AutoHotkey64.exe; do
        [ -f "$f" ] && AHK="$f" && break
    done
fi
[ -f "${AHK:-}" ] || { echo "AutoHotkey v2 not found: set AHK=/path/to/AutoHotkey64.exe" >&2; exit 1; }

tmp="$(mktemp -d)"
pids=()
cleanup() { [ ${#pids[@]} -gt 0 ] && kill "${pids[@]}" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT
token() { head -c16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

if command -v xdotool >/dev/null && command -v xprop >/dev/null && command -v python3 >/dev/null && [ -n "${DISPLAY:-}" ]; then
    export ABSTRACT_X11_TOKEN="$(token)"
    python3 wine/x11_bridge.py "$tmp/port" & pids+=($!)
    for _ in $(seq 50); do [ -s "$tmp/port" ] && break; sleep 0.1; done
    export ABSTRACT_X11_PORT="$(cat "$tmp/port" 2>/dev/null)"
else
    echo "Note: install xdotool, xprop and python3 to type into native Linux apps (Wine apps work without)." >&2
fi

if [ -n "$model" ]; then
    export ABSTRACT_LLM_TOKEN="$(token)"
    export ABSTRACT_LLM_PORT=$((49200 + RANDOM % 11000))
    python3 llm/llm_server.py --model "$model" --port "$ABSTRACT_LLM_PORT" --token "$ABSTRACT_LLM_TOKEN" & pids+=($!)
fi

wine "$AHK" AbstractKeyboard.ahk
