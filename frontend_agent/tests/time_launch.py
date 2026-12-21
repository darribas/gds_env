#!/usr/bin/env python3
"""Time how long an interactive `gdsa` harness takes to become usable.

Starts the command in a pseudo-terminal, as your terminal would, timestamps
milestones as they appear on screen, quits the harness with Ctrl+D, and
repeats. Standard library only; runs on macOS and Linux hosts.

  python3 frontend_agent/tests/time_launch.py ~/some/scratch-folder
  python3 frontend_agent/tests/time_launch.py -n 10 ~/some/scratch-folder

Milestones (seconds from launch):
  resolved  `gdsa` printed its last "resolved" line: host-side preparation,
            mostly DNS lookups of the model endpoints, is done
  ui        pi's footer shows the model: the TUI is up and accepting input
  lens      pi-lens's status ("LSP ...") is on screen: pi-lens has loaded

Compare variants by setting environment variables for the whole run, e.g.
  GDSA_PI_LENS=0 python3 frontend_agent/tests/time_launch.py ~/scratch
  PI_LENS_STARTUP_MODE=full python3 frontend_agent/tests/time_launch.py ~/scratch

The first run is reported separately: it pays one-off costs (cold disk
cache, Docker image layers) that later runs do not.
"""
import argparse
import fcntl
import os
import pty
import re
import select
import signal
import statistics
import struct
import sys
import termios
import time

ANSI = re.compile(r"\x1b(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)|[@-Z\\-_])")
HERE = os.path.dirname(os.path.abspath(__file__))
GDSA = os.path.join(HERE, "..", "..", "utils", "gdsa")


def one_run(cmd, ui_marker, timeout, cols, rows):
    """Launch once; return {milestone: seconds} (missing = not seen)."""
    t0 = time.monotonic()
    pid, fd = pty.fork()
    if pid == 0:  # child: become the harness
        os.environ.setdefault("TERM", "xterm-256color")
        os.execvp(cmd[0], cmd)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    seen, buf = {}, ""
    deadline = t0 + timeout
    try:
        while time.monotonic() < deadline:
            r, _, _ = select.select([fd], [], [], 0.05)
            if r:
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    break  # child exited
                if not chunk:
                    break
                now = time.monotonic() - t0
                # Codes become a space: they move the cursor, so text on either side
                # is separate on screen ("a3b" + "LSP" must not read "a3bLSP").
                buf += ANSI.sub(" ", chunk.decode("utf-8", "replace"))
                buf = buf[-20000:]
                if "gdsa: resolved" in buf:
                    seen["resolved"] = now  # keeps the last one
                    buf = buf.replace("gdsa: resolved", "gdsa: RESOLVED")
                if "ui" not in seen and ui_marker in buf:
                    seen["ui"] = now
                if "lens" not in seen and re.search(r"\bLSP\b", buf):
                    seen["lens"] = now
            if "ui" in seen and ("lens" in seen or time.monotonic() - t0 > seen["ui"] + 5):
                break  # usable; pi-lens either showed up or isn't loaded
    finally:
        _quit(pid, fd)
    return seen


def _quit(pid, fd):
    """Exit pi with Ctrl+D (twice: the first may only clear the editor) so
    `docker run --rm` removes the container; escalate only if it hangs."""
    for key, wait in ((b"\x04", 3), (b"\x04", 5), (b"\x03\x03", 5)):
        try:
            os.write(fd, key)
        except OSError:
            break
        end = time.monotonic() + wait
        while time.monotonic() < end:
            try:
                select.select([fd], [], [], 0.1) and os.read(fd, 65536)
            except OSError:
                pass
            done, _ = os.waitpid(pid, os.WNOHANG)
            if done:
                os.close(fd)
                return
    os.kill(pid, signal.SIGTERM)
    os.waitpid(pid, 0)
    os.close(fd)
    print("  warning: harness did not exit cleanly; check `docker ps` for a "
          "leftover gds_agent container", file=sys.stderr)


def fmt(xs):
    if not xs:
        return "not seen"
    if len(xs) == 1:
        return f"{xs[0]:.2f}s"
    return (f"median {statistics.median(xs):.2f}s  "
            f"(min {min(xs):.2f}, max {max(xs):.2f}, n={len(xs)})")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("path", help="project folder to launch in (use a scratch one)")
    ap.add_argument("-n", "--runs", type=int, default=5, help="runs after the first (default 5)")
    ap.add_argument("--harness", default="pi", help="gdsa subcommand (default pi)")
    ap.add_argument("--ui-marker", default=None,
                    help="text that means the UI is up (default: the model id "
                         "from opencode.json's `model`, which pi's footer shows)")
    ap.add_argument("--timeout", type=float, default=120, help="per-run limit in seconds")
    ap.add_argument("--command", default=None,
                    help="time this command instead of `gdsa <harness> <path>` "
                         "(shell-style string; for testing the timer itself)")
    args = ap.parse_args()

    marker = args.ui_marker
    if marker is None:
        import json
        with open(os.path.join(HERE, "..", "opencode.json")) as f:
            marker = json.load(f)["model"].split("/", 1)[-1]

    if args.command:
        import shlex
        cmd = shlex.split(args.command)
    else:
        cmd = [GDSA, args.harness, os.path.abspath(args.path)]
    shown = {k: os.environ[k] for k in sorted(os.environ)
             if k.startswith(("GDSA_", "PI_LENS_")) or k in ("OLLAMA_HOST", "OPENAI_HOST")}
    print(f"timing: {' '.join(cmd)}")
    print(f"env:    {shown or '(none of GDSA_*, PI_LENS_*, *_HOST set)'}")
    print(f"ui marker: {marker!r}\n")

    runs = []
    for i in range(args.runs + 1):
        seen = one_run(cmd, marker, args.timeout, cols=120, rows=40)
        label = "first" if i == 0 else f"run {i}"
        print(f"  {label:>6}: " + "  ".join(
            f"{k} {seen[k]:.2f}s" if k in seen else f"{k} -"
            for k in ("resolved", "ui", "lens")))
        runs.append(seen)
        time.sleep(1)

    print("\nsteady state (excluding the first run):")
    for k in ("resolved", "ui", "lens"):
        print(f"  {k:>8}: {fmt([r[k] for r in runs[1:] if k in r])}")
    if not any("ui" in r for r in runs):
        print("\nThe UI marker never appeared. Run `gdsa` by hand to check it "
              "starts, or pass --ui-marker with text you see once it is up.")
        sys.exit(1)


if __name__ == "__main__":
    main()
