#!/usr/bin/env bash
# Smoke test for the pi harness wiring: providers come from opencode.json and
# the .ipynb guard blocks raw notebook access. No GPU or model server needed:
# a scripted fake (fake_openai.mjs) stands in for the model.
#
# Runs anywhere pi and python3 are on PATH, so it works in two places:
#   * inside the image:  gdsa shell, then  bash frontend_agent/tests/pi_smoke.sh
#     (uses the baked /opt/gds_agent files)
#   * on a host with pi: bash frontend_agent/tests/pi_smoke.sh
#     (falls back to this checkout's files when /opt/gds_agent is absent)
# Exits 1 if any check fails, 2 if a file it needs is missing.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
# Prefer the image's baked file; fall back to this checkout's copy only when
# that exists (inside the image, $repo is /opt, which has no checkout).
pick() { if [ -e "$1" ] || [ ! -e "$2" ]; then echo "$1"; else echo "$2"; fi; }
ext="${GDS_PI_EXTENSION:-$(pick /opt/gds_agent/pi-extension "$repo/frontend_agent/defaults/pi-extension")}"
export GDS_AGENT_MODELS="${GDS_AGENT_MODELS:-$(pick /opt/gds_agent/opencode.json "$repo/frontend_agent/opencode.json")}"
export GDS_AGENT_GUARD="${GDS_AGENT_GUARD:-$(pick /opt/gds_agent/ipynb_guard.py "$repo/frontend_agent/defaults/ipynb_guard.py")}"
PI="${PI:-pi}"
# pi-lens is optional here: present in the image, maybe not on a host. Set
# GDS_PI_LENS to point at a checkout or install of it, or to "" to skip it.
lens="${GDS_PI_LENS-/opt/gds_agent/pi-lens}"
[ -n "$lens" ] && [ ! -e "$lens" ] && lens=""
# The flags `gdsa pi` launches with, so the guard is tested alongside them.
flags=(-e "$ext" --tools +codemode)
[ -n "$lens" ] && flags+=(-e "$lens")

# Everything the test needs must exist before anything runs: a missing guard
# would otherwise just show up as "not blocked", which reads like a guard bug.
missing=""
for f in "$ext" "$GDS_AGENT_MODELS" "$GDS_AGENT_GUARD"; do
  [ -e "$f" ] || missing="$missing  $f\n"
done
if [ -n "$missing" ]; then
  printf 'pi smoke test: missing files:\n%b' "$missing"
  echo "In the image, this means it predates them: rebuild it (make build_agent_pi_dev,"
  echo "or make build_agent). On a host, run this from a gds_env checkout."
  exit 2
fi

tmp="$(mktemp -d)"
port=$((20000 + RANDOM % 20000))
server=""
trap '[ -n "$server" ] && kill "$server" 2>/dev/null; rm -rf "$tmp"' EXIT
# A throwaway agent dir: never touch the user's ~/.pi/agent.
export PI_CODING_AGENT_DIR="$tmp/agent" PI_OFFLINE=1
export OLLAMA_HOST="127.0.0.1:$port" OPENAI_HOST="127.0.0.1:$port"
unset OPENAI_API_KEY
default_model="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["model"])' "$GDS_AGENT_MODELS")"

fails=0
ok()   { printf '  \033[32mok\033[0m   %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; fails=$((fails + 1)); }

echo "pi smoke test ($("$PI" --version 2>/dev/null || echo 'pi not found'))"
echo "  extension: $ext"
echo "  models:    $GDS_AGENT_MODELS"
echo "  pi-lens:   ${lens:-(not found; its check is skipped)}"

# 1. Providers: every model in opencode.json, under its provider, and nothing
#    else under those provider names (pi's built-in openai list is replaced).
want="$(python3 -c '
import json, sys
c = json.load(open(sys.argv[1]))
for p, v in sorted(c["provider"].items()):
    for m in sorted(v.get("models", {})):
        print(f"{p} {m}")' "$GDS_AGENT_MODELS")"
providers="$(python3 -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["provider"]))' "$GDS_AGENT_MODELS")"
got="$("$PI" -e "$ext" --list-models 2>&1 | awk -v ps=" $providers " 'index(ps, " " $1 " ") {print $1, $2}' | sort)"
if [ "$got" = "$want" ]; then ok "models match opencode.json ($(echo "$want" | wc -l | tr -d ' ') models)"
else fail "models differ from opencode.json" "$(diff <(echo "$want") <(echo "$got"))"; fi

# 1b. Limits: a model with a `limit` block in opencode.json gets that context
#     and output in pi, not the extension's 32K / 8K fallback. Compared in
#     pi's --list-models display format (65536 -> 65.5K).
want="$(python3 -c '
import json, sys
def fmt(n):
    for div, unit in ((1e6, "M"), (1e3, "K")):
        if n >= div:
            return f"{n / div:.1f}".removesuffix(".0") + unit
    return str(n)
c = json.load(open(sys.argv[1]))
for p, v in sorted(c["provider"].items()):
    for m, spec in sorted(v.get("models", {}).items()):
        if "limit" in spec:
            print(p, m, fmt(spec["limit"]["context"]), fmt(spec["limit"]["output"]))' "$GDS_AGENT_MODELS")"
if [ -z "$want" ]; then ok "no model sets a limit (nothing to check)"
else
  got="$("$PI" -e "$ext" --list-models 2>&1 | awk '{print $1, $2, $3, $4}' | grep -Fxf <(echo "$want" | awk '{print $1, $2, $3, $4}') | sort)"
  if [ "$got" = "$want" ]; then ok "limits from opencode.json applied ($(echo "$want" | wc -l | tr -d ' ') models)"
  else fail "limits from opencode.json not applied" "$(printf 'want:\n%s\ngot:\n%s' "$want" "$("$PI" -e "$ext" --list-models 2>&1 | grep -F "$(echo "$want" | awk '{print $2}')")")"; fi
fi

# 2-4. Guard, end to end through a scripted model.
run_turn() {  # run_turn <tool> <json args>: one pi -p turn in which the model calls <tool>
  node "$here/fake_openai.mjs" "$port" "$1" "$2" & server=$!
  sleep 0.5
  (cd "$tmp/work" && "$PI" "${flags[@]}" --model "$default_model" -p "go" </dev/null 2>&1)
  kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; server=""
}
mkdir -p "$tmp/work"
echo '{"cells": []}' > "$tmp/work/a.ipynb"
echo 'hello from a plain file' > "$tmp/work/notes.txt"

out="$(run_turn read '{"path":"a.ipynb"}')"
if grep -q "Blocked by the gds_agent environment" <<<"$out"; then ok "read on a notebook is blocked"
else fail "read on a notebook was not blocked" "$out"; fi

out="$(run_turn bash '{"command":"cat a.ipynb"}')"
if grep -q "Blocked by the gds_agent environment" <<<"$out"; then ok "cat on a notebook is blocked"
else fail "cat on a notebook was not blocked" "$out"; fi

out="$(run_turn read '{"path":"notes.txt"}')"
if grep -q "hello from a plain file" <<<"$out"; then ok "read on a plain file goes through"
else fail "read on a plain file did not go through" "$out"; fi

# 4b. Codemode: a script's own tool calls go through the guard too.
out="$(run_turn codemode '{"code":"return await tools.read({path: \"a.ipynb\"})"}')"
if grep -q "Blocked by the gds_agent environment" <<<"$out"; then ok "codemode cannot read a notebook either"
else fail "codemode read a notebook unblocked" "$out"; fi

# 4c. pi-lens: writing broken Python gets a diagnostic back (pyright or ruff).
if [ -n "$lens" ]; then
  out="$(run_turn write '{"path":"broken.py","content":"def f():\n    return undefined_name\n"}')"
  if grep -q "undefined_name" <<<"$out" && grep -qiE "not defined|undefined name" <<<"$out"; then
    ok "pi-lens reports a diagnostic on broken Python"
  else fail "pi-lens gave no diagnostic on broken Python" "$out"; fi
else
  echo "  skip pi-lens diagnostics (pi-lens not found)"
fi

# 5. Fail open: with the guard script missing, tool calls must still run.
out="$(GDS_AGENT_GUARD=/nonexistent/ipynb_guard.py run_turn read '{"path":"notes.txt"}')"
if grep -q "hello from a plain file" <<<"$out"; then ok "a missing guard fails open"
else fail "a missing guard blocked a plain read (should fail open)" "$out"; fi

# 6. Keep-alive: with an ollama model active, the extension pings Ollama.
#    The interval is shortened, and the fake model "thinks" via a slow tool.
ollama_model="$(python3 -c 'import json,sys; print("ollama/" + sorted(json.load(open(sys.argv[1]))["provider"]["ollama"]["models"])[0])' "$GDS_AGENT_MODELS")"
export FAKE_LOG="$tmp/pings"
node "$here/fake_openai.mjs" "$port" bash '{"command":"sleep 2"}' & server=$!
sleep 0.5
(cd "$tmp/work" && GDS_AGENT_KEEPALIVE_MS=300 "$PI" "${flags[@]}" --model "$ollama_model" -p "go" </dev/null >/dev/null 2>&1)
kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; server=""
unset FAKE_LOG
if grep -q "\"keep_alive\":\"5m\"" "$tmp/pings" 2>/dev/null && grep -q "\"model\":\"${ollama_model#ollama/}\"" "$tmp/pings"; then
  ok "keep-alive pings Ollama for the active model"
else fail "no keep-alive ping for $ollama_model" "$(cat "$tmp/pings" 2>/dev/null || echo '(no pings)')"; fi

if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
