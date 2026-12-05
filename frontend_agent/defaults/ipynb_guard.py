#!/usr/bin/env python3
"""PreToolUse guard: route every .ipynb interaction through the `nb` CLI.

Baked into the gds_agent image at /opt/gds_agent/ and registered as
  * a managed Claude Code hook (frontend_agent/defaults/claude-managed-settings.json)
  * a Copilot CLI plugin hook (frontend_agent/defaults/copilot-plugin/)
Reads the hook payload as JSON on stdin. When the call would touch a notebook
as raw JSON it blocks it, handing the reason back to the model:
  * default (Claude Code): exit 2 with the reason on stderr
  * --format copilot: exit 0 with {"permissionDecision": "deny", ...} on stdout
Anything else, including a malformed payload, exits 0 silently and lets the
call through: a broken guard must never wedge the agent.

Covered:
  * file tools on *.ipynb -- Claude's Read/Edit/MultiEdit/Write/NotebookEdit,
    Copilot's view/edit/create
  * shell commands that run a raw-text tool (cat, sed, jq, ...) on *.ipynb

Deliberately not covered: `nb`, papermill, jupytext, nbconvert, git and any
other notebook-aware or content-agnostic command.
"""
import json
import shlex
import sys

FILE_TOOLS = {"read", "edit", "multiedit", "write", "notebookedit", "view", "create"}
SHELL_TOOLS = {"bash"}
RAW_TEXT_CMDS = {
    "cat", "head", "tail", "less", "more", "sed", "awk", "gawk", "perl",
    "jq", "tee", "cut", "vi", "vim", "nano", "ed",
}
REASON = (
    "Blocked by the gds_agent environment: {what}. Never handle .ipynb files "
    "as raw JSON -- use the `nb` CLI to read, edit, add, delete or execute "
    "notebook cells (run `nb --help`, or load the notebook-cli skill)."
)


def _is_nb(path):
    return isinstance(path, str) and path.lower().rstrip("/").endswith(".ipynb")


def _shell_hits(command):
    """True if any simple command in `command` runs a raw-text tool on a notebook."""
    try:
        lexer = shlex.shlex(command, posix=True, punctuation_chars=";&|()<>")
        lexer.whitespace_split = True
        tokens = list(lexer)
    except ValueError:
        tokens = command.split()
    segment = []
    for tok in tokens + [";"]:
        if tok and set(tok) <= set(";&|()<>"):
            # Redirections (`cat > x.ipynb`) put the notebook after the operator,
            # so only split on real command separators.
            if tok in {"<", ">", ">>"}:
                continue
            words = [w for w in segment if "=" not in w.split("/")[0]] or segment
            if words and words[0].rsplit("/", 1)[-1] in RAW_TEXT_CMDS \
                    and any(_is_nb(w) for w in words[1:]):
                return True
            segment = []
        else:
            segment.append(tok)
    return False


def _verdict(payload):
    """Return a block reason for this tool call, or None to let it through."""
    # Claude Code (and Copilot under Claude event names) send tool_name /
    # tool_input; Copilot's own events send toolName / toolArgs, the latter
    # possibly as a JSON string.
    tool = payload.get("tool_name") or payload.get("toolName") or ""
    args = payload.get("tool_input", payload.get("toolArgs")) or {}
    if isinstance(args, str):
        try:
            args = json.loads(args)
        except ValueError:
            return None
    if not isinstance(tool, str) or not isinstance(args, dict):
        return None
    name = tool.lower()
    if name in FILE_TOOLS:
        path = args.get("file_path") or args.get("notebook_path") or args.get("path")
        if _is_nb(path):
            return REASON.format(what=f"{tool} on {path}")
    elif name in SHELL_TOOLS:
        command = args.get("command")
        if isinstance(command, str) and ".ipynb" in command.lower() \
                and _shell_hits(command):
            return REASON.format(what="raw-text shell access to a notebook")
    return None


def main(argv):
    copilot = "--format" in argv and argv[argv.index("--format") + 1:][:1] == ["copilot"]
    try:
        payload = json.load(sys.stdin)
    except (ValueError, OSError):
        return 0
    reason = _verdict(payload) if isinstance(payload, dict) else None
    if reason is None:
        return 0
    if copilot:
        json.dump({"permissionDecision": "deny", "permissionDecisionReason": reason}, sys.stdout)
        return 0
    sys.stderr.write(reason + "\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
