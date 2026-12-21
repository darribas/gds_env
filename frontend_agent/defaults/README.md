# `frontend_agent/defaults/`

What every agent session in `gds_agent` starts with, whichever harness runs it.
Three layers, each for one job:

| Layer | File | Job |
|---|---|---|
| **Brief** (always loaded) | `ENVIRONMENT.md` | What the container is, what is mounted and what persists, what is installed, plus short always/never rules. Kept short: it costs context in every session. |
| **Skills** (loaded on demand) | `../skills/<name>/`, plus `notebook-cli` fetched from upstream at build time | Longer procedures; a skill's `description` decides when it loads. |
| **Guard** (enforced) | `ipynb_guard.py` | Blocks raw-JSON access to `.ipynb` (file tools, and `cat`/`sed`/`jq`/... in the shell) and tells the model to use `nb`. A rule in the brief is a request; the guard holds regardless. |

## Where it lands

Everything is baked into one tree, `/opt/gds_agent/`, and each harness is
pointed at it through a path that `gdsa`'s host mounts never shadow. That
matters: `gdsa` mounts the whole of the host's `~/.claude`, `~/.copilot` and
`~/.pi/agent`, so anything baked under those directories would be invisible.

| | Brief | Skills | Guard |
|---|---|---|---|
| **Claude Code** | `/etc/claude-code/CLAUDE.md` (symlink) | `/etc/claude-code/.claude/skills` (symlink) | `/etc/claude-code/managed-settings.d/50-gds-agent.json` ← `claude-managed-settings.json` |
| **Copilot CLI** | `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` | `COPILOT_SKILLS_DIRS` | `copilot-plugin/`, loaded by `gdsa copilot` with `--plugin-dir` |
| **opencode** | `instructions` in `../opencode.json` | `~/.config/opencode/skills` (symlink) | `~/.config/opencode/plugin/` ← `opencode-ipynb-guard.js` |
| **pi** | `--append-system-prompt` (passed by `gdsa pi`) | `--skill /opt/gds_agent/skills` | `-e /opt/gds_agent/pi-extension` ← `pi-extension/` (which also registers the models and runs the Ollama keep-alive) |

Claude Code's `/etc/claude-code` paths are its admin ("managed") locations:
they load in every session and **add to** the user's own `~/.claude` config
(their `CLAUDE.md`, skills and hooks still apply) rather than replacing it.

Tested against Claude Code 2.1.337, Copilot CLI 1.0.121, opencode 1.19.6 and
pi 1.10.0.
The harnesses are unpinned (see `../README.md`), so if a rebuild changes
behaviour, these locations are the first thing to check.

## Changing things

- **Brief**: edit `ENVIRONMENT.md` and rebuild. Every harness picks it up.
- **New rule that must hold**: add it to the brief; if it is mechanical
  enough to check from a tool call, extend `ipynb_guard.py` (or add a sibling
  guard and register it in the same four places).
- **New skill**: see `../skills/README.md`.

Test the guard by piping a hook payload into it:

```bash
echo '{"tool_name":"Read","tool_input":{"file_path":"a.ipynb"}}' \
  | python3 frontend_agent/defaults/ipynb_guard.py; echo "exit $?"   # exit 2: blocked
```
