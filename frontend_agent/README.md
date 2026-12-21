# `gds_agent`

A third surface for `gds_env`. Headless. Agent-shaped. Opinionated about
plumbing so you don't have to be.

> **This describes what is built, not what was planned.** It was `SPEC.md`
> until audit 2.6 and drifted from the code in six places, because a spec is
> written once and a README is expected to keep up. Where this file and the
> code disagree, **the code wins** — the authoritative sources are
> `frontend_agent/opencode.json` (providers, models, LSPs),
> `frontend_agent/Dockerfile` (what is installed), and `utils/gdsa` (mounts,
> env, subcommands). Anything enumerated here that lives in one of those
> files is a summary with a date on it, not a second source of truth.

## What this is

A Docker image (`gds_agent`) that takes the base `gds` image and bolts on
the harnesses people actually use to drive agents — **Claude Code CLI**,
**opencode**, **GitHub Copilot CLI**, **pi** — plus the tools those agents
reach for when nobody gives them any (ripgrep, fd, fzf, jq, gh, jupyter,
`nb`).

And a thin host-side launcher, `gdsa`, that runs the thing without making
you remember a `docker run` command longer than your arm.

## What this is not

- A new IDE. Use `gds_code` if you want code-server.
- A jupyter server. Use the base image if you want lab.
- A research project. The harnesses ship as-is, with their own flags and
  warts. We don't fork them — and we deliberately **don't pin** them either:
  `frontend_agent/Dockerfile` carries a `CACHEBUST` arg precisely so every
  build reinstalls the latest harnesses. That is the repo-wide policy (audit
  4.1), not an oversight. It also means a rebuild can change harness
  behaviour under you; that is the trade.
- An auth manager. Auth happens on your host. We bind-mount the relevant
  config dirs so an ephemeral container doesn't ask you to log in every
  five minutes.

## The image

| | |
|---|---|
| **Name** | `gds_agent` |
| **Tags** | `<DATE>_<ARCH>` and `latest`, matching the rest of the family |
| **Base** | `gds:latest` from `env/`. Not the legacy `gds_py` — that's dead. |
| **Mode** | Headless. No jupyter, no code-server. The container is a CLI runtime; the harness is the UI. |
| **Arch** | `amd64` and `arm64`. Both, day one. |
| **User / workdir** | `jovyan` (UID 1000) / `/home/jovyan/work`. Same as the rest of the family. |

### What's in the box

| Category | Stuff |
|---|---|
| Agent harnesses | Claude Code CLI, opencode, GitHub Copilot CLI, pi (with the pi-lens extension) |
| Search/filter | ripgrep, fd, fzf, jq |
| GitHub | `gh` |
| Notebooks | `nb` (jupyter-ai-contrib/nb-cli), papermill, jupytext, nbconvert |
| Agent defaults | An environment brief, skills and an `.ipynb` guard, wired into all four harnesses (see *Agent defaults*) |
| LSPs | pyright, bash-language-server, yaml-language-server, vscode-langservers-extracted (json + markdown), typescript-language-server, dockerfile-language-server, r-languageserver |
| Linters | ruff, shellcheck, yamllint (for pi-lens) |

LSPs sit on PATH and get auto-wired into opencode via the baked
`opencode.json`, and into pi through the pi-lens extension (see *pi*
below), which also runs the linters. Claude Code and Copilot CLI don't care
about LSPs; that's fine.

### opencode: AI provider wiring

**Two providers, both self-hosted, both via `@ai-sdk/openai-compatible`. No
cloud provider is configured.**

| Provider | Endpoint env | What it is |
|---|---|---|
| `ollama` | `OLLAMA_HOST` | An Ollama server. The original wiring, mirrored from Sancho. |
| `openai` | `OPENAI_HOST` | Any OpenAI-compatible server — vLLM, llama.cpp, and friends. Added in PR #117. Independent of `OLLAMA_HOST`; it may point at a different machine. |

The image ships a default `opencode.json` at
`/home/jovyan/.config/opencode/opencode.json` declaring:

- Both providers, each with its `baseURL` built at runtime from its endpoint
  env var — `http://{env:OLLAMA_HOST}/v1` and `http://{env:OPENAI_HOST}/v1`.
  The env vars stay bare `host:port` (Ollama's own convention); the scheme and
  `/v1` are added in the template, since the OpenAI-compatible SDK needs a
  real, parseable URL
- The models each provider may serve, every one with `tool_call: true`
- The LSP block above

**The model list is not reproduced here.** It churns — three PRs changed it
in the two months to 2026-09 — and a copy in prose is a copy that goes stale.
`opencode.json` is the list; `frontend_agent/skills/opencode-models/SKILL.md`
is the procedure for changing it, including how to resolve a loose name
against what the server actually has. The top-level `model` key sets the
launch default and must name a model declared under one of the providers.

The image also ships the `notebook-cli` skill, **fetched from upstream
`jupyter-ai-contrib/nb-cli` at build time** (not vendored). Every fresh
build pulls whatever's at HEAD of the upstream `skills/notebook-cli/`
tree — SKILL.md plus any `references/*` it picks up — so the agent always
sees the maintainer's current guidance. It lives in `/opt/gds_agent/skills`
with the other skills, and all four harnesses read it from there.

User customization wins: if you bind-mount your own
`~/.config/opencode/` from the host, your config replaces the baked one
wholesale. If you don't, the baked one runs the show. The installer now
bootstraps `~/.config/opencode/` with copies of the baked
`opencode.json` and `tui.json` when they're missing, so persistence can
work out of the box without changing defaults.

### pi: wiring and extras

[pi](https://pi.dev) (`@earendil-works/pi-coding-agent`) is a minimal,
extensible harness. `gdsa pi` sets it up as follows. As with opencode, the
code is the authority: `utils/gdsa` (`_cmd_pi`) and
`frontend_agent/defaults/pi-extension/index.ts`.

- **Models: the same list as opencode.** Nothing pi-specific to maintain. A
  baked extension reads `opencode.json` (the checkout's copy, mounted
  read-only at `/opt/gds_agent/opencode.json`) and registers its `ollama`
  and `openai` providers. The `openai` one replaces pi's built-in OpenAI
  provider, so model refs such as `openai/qwen4-35b-a3b` mean the same thing
  in both harnesses. `gdsa pi` starts on opencode's default `model` and
  scopes model selection to those providers with `--models`.
- **Context windows come from `limit`.** A model's `limit: {context,
  output}` in `opencode.json` is what pi uses; without one, pi assumes a
  conservative 32K / 8K. The `opencode-models` skill covers adding it.
- **Brief, skills, guard: passed as flags.** `--append-system-prompt`,
  `--skill` and `-e` add to your own pi config instead of replacing it,
  which is why nothing is baked under `~/.pi`. The extension runs the same
  `ipynb_guard.py` on every tool call.
- **Keep-alive** for Ollama lives in the extension, which knows the active
  model; there is no host-side loop as there is for opencode.
- **Launch time** can be measured with
  `frontend_agent/tests/time_launch.py <scratch-folder>`, which starts
  `gdsa pi` repeatedly and reports when the UI and pi-lens are up.
- **Codemode** (on; `GDSA_PI_CODEMODE=0` turns it off): pi's built-in tool
  that lets the model write a script calling the other tools and return
  only filtered output, which saves context on large outputs. Tool calls a
  script makes still go through the `.ipynb` guard.
- **pi-lens** (on; `GDSA_PI_LENS=0` turns it off): LSP diagnostics and
  linter findings after each edit, from the LSPs and linters baked in
  above. It also refuses an edit to a file the model has not read. It has
  no R language server, so `.R` files get no diagnostics. It starts in
  `quick` mode (`PI_LENS_STARTUP_MODE`, forwarded by `gdsa pi`): its full
  start scans the project through the bind mount, which made launches
  markedly slower; checks after each edit are the same in both modes.
- **Sessions** persist in the mounted `~/.pi/agent`, one folder per host
  project (`--session-dir`), so `/resume` lists only this project's
  sessions. Without that, every project would share one list, because pi
  always runs in `/home/jovyan/work` here.
- **Thinking blocks**: Ctrl+T folds them; `hideThinkingBlock` in
  `/settings` makes that the default. This needs the server to send
  reasoning separately (`reasoning_content`, llama.cpp's default);
  `<think>` tags left in the reply render as plain text.
- **No startup calls to pi.dev** (`PI_OFFLINE=1`): the version check and
  cloud model catalogue are moot here. Update pi by rebuilding the image.

To test the wiring without a model server,
`frontend_agent/tests/pi_smoke.sh` runs pi against a scripted fake
(`fake_openai.mjs`). It checks:

- the model list and limits
- the guard, both directly and inside codemode
- pi-lens diagnostics
- that a missing guard fails open
- keep-alive

Inside the image:

```bash
bash /opt/gds_agent/tests/pi_smoke.sh
```

### Agent defaults: brief, skills, guard

Every session, whichever harness runs it, starts knowing where it is. The
source is `frontend_agent/defaults/`, baked into `/opt/gds_agent/`:

- **An always-loaded brief** (`defaults/ENVIRONMENT.md`): the container is
  throwaway, `~/work` is the host project and the only thing that persists,
  extra mounts live under `~/mnt`, there is no root or Docker, git push needs
  `--with-git-creds`, and what is installed. It also carries the hard rules,
  starting with *use `nb` for every `.ipynb`*.
- **Skills**, loaded when a task matches: `notebook-cli` (fetched from
  upstream at build time) and the repo's own `frontend_agent/skills/`.
- **A guard** that enforces the notebook rule: raw file or shell access to
  an `.ipynb` is blocked with a message pointing at `nb`. It holds even with
  approval prompts off.

Each harness is wired to these through paths the host mounts below do not
shadow, and they add to your own config instead of replacing it. Nothing
needs setting up. `frontend_agent/defaults/README.md` has the per-harness
locations.

## The launcher (`gdsa`)

POSIX bash. Lives in `utils/gdsa`. `make build_agent` symlinks it to
`~/.local/bin/gdsa` for you — and on macOS, amends `~/.zshrc` or
`~/.bash_profile` if `~/.local/bin` isn't already on PATH. Idempotent;
won't duplicate the PATH stanza on subsequent runs. Override the
install location with `GDSA_BIN=/somewhere/else/gdsa make install_gdsa`.
That install step also creates `~/.local/share/opencode/` and
`~/.config/opencode/` if missing, and seeds the host opencode config
with the repo defaults when those files are absent.

No Python, no Go, no Node on the host. You already have bash and
docker; that's the contract.

### Subcommands

| Command | What it does |
|---|---|
| `gdsa claude [opts] [path]` | Claude Code in `path` (default `$PWD`), permissive |
| `gdsa opencode [opts] [path]` | opencode in `path`, Ollama-wired, with keep-alive |
| `gdsa copilot [opts] [path]` | Copilot CLI in `path`, permissive, with the image's `.ipynb` guard plugin |
| `gdsa pi [opts] [path]` | pi in `path`, on the `opencode.json` models, with codemode and pi-lens (see *pi* above) |
| `gdsa shell [opts] [path]` | Interactive bash in `path`. No harness. |
| `gdsa update` | Replace this launcher with a fresh copy from `master` (preserving a symlinked install) |
| `gdsa help` | Print usage |

**Options**, for the four agent subcommands (and `shell`, where noted):

| Option | Effect |
|---|---|
| `--with-git-creds`, `-git` | Mount git/GitHub credentials — `~/.ssh` (ro), `~/.config/gh` (rw), and `GITHUB_TOKEN`/`GH_TOKEN` if set. **Off by default** (audit 4.4b). No-op for `shell`, which always gets them |
| `--mount`, `-m SRC[:DST][:ro\|rw]` | Also mount host dir/file `SRC`, on top of `path`. Repeatable; works for `shell` too. `DST` defaults to `/home/jovyan/mnt/<basename of SRC>`, mode to `rw`. `SRC` must exist |

For example, to work in the current repo with a data folder alongside it and a
read-only reference folder:

```bash
gdsa claude -m ~/data -m ~/refs:/home/jovyan/refs:ro .
# -> ~/data at /home/jovyan/mnt/data (rw), ~/refs at /home/jovyan/refs (ro)
```

The default `DST` sits outside `~/work` on purpose: mounting inside the
bind-mounted `path` would make Docker create empty mount-point dirs in your
repo. Like `docker -v`, neither `SRC` nor `DST` may contain a `:`.

### Mounts (per invocation)

| Host | Container | Mode | When |
|---|---|---|---|
| `$path` | `/home/jovyan/work` | rw | always |
| each `--mount SRC[:DST][:mode]` | `DST` (default `/home/jovyan/mnt/<basename>`) | rw unless `:ro` | when passed |
| `~/.gitconfig` | same | ro | always (if exists) |
| `~/.ssh/` | same | ro | **`--with-git-creds` only** for the agents; always for `shell` |
| `~/.claude/`, `~/.claude.json` | same | rw | `claude` only |
| `~/.local/share/opencode/`, `~/.config/opencode/` | same | rw | `opencode` only; `make install_gdsa` / `make build_agent` bootstrap them if missing |
| `~/.copilot/` | same | rw | `copilot` only |
| `~/.pi/agent/` | same | rw | `pi` only; created on first run. Settings, logins and sessions (one folder per project) |
| `frontend_agent/opencode.json` (this checkout) | `/opt/gds_agent/opencode.json` | ro | `pi` only: the model list |
| `~/.config/gh/` | same | rw | **`--with-git-creds` only** — `claude`, `opencode`, `copilot`, `pi` |

Per-harness config dirs only mount for the relevant subcommand — running
`gdsa claude` won't expose your opencode tokens.

**Credentials are opt-in for the agents.** The harnesses run with
`--dangerously-skip-permissions` / `--allow-all`, so by default an agent
pointed at an untrusted repo has no push-capable secret to leak: no SSH key,
no `gh` config, no token. Pass `--with-git-creds` (or `-git`) when you want it
to push, open PRs, or use `gh`. `~/.gitconfig` is always mounted — it is
identity, not a credential, and without it commits made in the container carry
the wrong author.

`gdsa shell` keeps the full set, since no harness is running and you are the
one at the keyboard. Note the harness auth dirs themselves (`~/.claude`,
`~/.copilot`, `~/.pi/agent`) are **not** gated: they are what makes the harness work at all,
and are useless for pushing to your repos.

The host config dir still only mounts when it exists. The install step
now creates it and seeds it from the baked defaults, so the mounted
behavior matches the image defaults unless you edit those host files.

### Env passthrough

Explicit allowlist, and it is **per-subcommand** — each harness sees only
what it needs. Forwarded only when set on the host:

| Subcommand | Forwarded from host |
|---|---|
| `gdsa claude` | `ANTHROPIC_API_KEY` — plus `GITHUB_TOKEN`, `GH_TOKEN` with `--with-git-creds` |
| `gdsa copilot` | `COPILOT_*` — plus `GITHUB_TOKEN`, `GH_TOKEN` with `--with-git-creds` |
| `gdsa opencode` | `OLLAMA_HOST` (resolved, see below), `OPENAI_HOST` (if set) — plus the two tokens with `--with-git-creds` |
| `gdsa pi` | Same as `opencode` |
| `gdsa shell` | nothing |

`gdsa opencode` also sets `GLAMOUR_STYLE` and, when a host config is in play,
`OPENCODE_CONFIG_CONTENT` — those are set *by* the launcher, not passed
through from your environment.

Nothing else. Want more, ask for it. No `*_KEY` globbing, no full env
dump. Your secrets stay where you put them.

Note `OPENAI_API_KEY` is **not** forwarded. Both providers are self-hosted
and neither needs it; `frontend_agent/compose.yml` still accepts it, which is
a difference worth knowing if you use compose rather than the launcher.

### Ollama wiring (`gdsa opencode` and `gdsa pi`)

1. **Endpoint**: `$OLLAMA_HOST` wins if set. Otherwise read
   `provider-url.txt` next to the launcher. Otherwise fail loud with a
   sentence telling you what to do. Expected format is bare `host:port`,
   no scheme — same as Ollama's own CLI/server env var convention.
2. **DNS pin**: extract the hostname, resolve it via
   `getent`/`dscacheutil`/`dig`/`host` (Tailscale MagicDNS friendly),
   pass `--add-host hostname:ip` so the container resolves the same IP
   the host does even on a host-only network.
3. **Keep-alive**: every 4 minutes, a keep-alive ping with a 5-minute
   window for the active model. For opencode it is a host-side background
   loop that reads the model from opencode's state file, `trap`-cleaned on
   container exit (lifted from Sancho's `run.sh`). For pi it runs inside
   the baked extension.

Steps 1 and 2 also apply to `OPENAI_HOST`, which is optional
(`openai-provider-url.txt` is its fallback file).

### Preflight diagnostics

Before launching, `gdsa` audits the host for the files it's about to
bind-mount and warns (never blocks) when something's missing:

- `~/.gitconfig` missing → warn with the `git config --global` snippet
- `~/.ssh/` missing → warn that SSH-based git push won't work + `ssh-keygen` snippet
- Harness auth dir missing (`~/.claude.json`, `~/.copilot/`, `~/.pi/agent/`, etc.) → warn that first run will trigger the harness's own login flow, and tell you where it'll persist after
- `gh` auth missing when invoking `copilot` → suggest running `gh auth login` in the environment launching `gdsa`

Warnings are yellow when stdout is a TTY, plain text otherwise. The
launcher always proceeds to `docker run` — the diagnostics are setup
guidance, not gatekeeping.

### Permission posture

Permissive by default. The container *is* the sandbox. The launcher
passes each harness's "skip approval" flag:

- Claude Code: `--dangerously-skip-permissions`
- Copilot CLI: `--allow-all`
- opencode: no flag — opencode runs without per-action prompts by default
- pi: no flag — pi has no per-action prompts. Its one prompt, project trust
  (a repo with a `.pi/` folder can load its own extensions, which run
  arbitrary code), is deliberately kept: it fires only when `.pi/` exists

No `--safe` mode. If you want prompts, run the harness directly inside
`gdsa shell`.

## Repo layout

```
frontend_agent/
  Dockerfile            # ARG base_image, layered on gds:latest
  compose.yml           # reference compose for purists
  opencode.json         # baked default: LSPs + both providers + models
  tui.json              # opencode TUI theme
  claude-settings.json  # baked Claude Code settings
  README.md             # this file
  defaults/             # brief + .ipynb guard for every harness; see defaults/README.md
    pi-extension/       # pi: providers from opencode.json, guard, keep-alive
  skills/               # skills authored here; see skills/README.md
  tests/                # pi_smoke.sh + fake_openai.mjs: pi wiring, no model server
  # notebook-cli skill is fetched from upstream at build time
utils/
  gdsa                  # the launcher
Makefile                # build_agent + install_gdsa targets
```

## Deliberately not included

Each of these is a decision, not a gap:

- Pre-installed MCP servers (install per-project, like a normal person)
- Jupyter/code-server in this image (wrong surface — use the other two)
- CI release workflow (local builds only; `image_build.yml` covers the base
  `gds` image and is manual)
- Auto-detecting the harness from cwd (be explicit)
- Docker socket / nested docker (no)
- Strict permission mode (the container is the sandbox)
- Cloud providers for opencode and pi — both configured providers are
  self-hosted. For pi this is a soft fence: `--models` scopes selection, but
  a cloud login already in the host's `~/.pi/agent/auth.json` can still be
  picked with `/model`

## Loose ends

- **Harness "skip approval" flags** are unpinned by policy, so they can change
  under a rebuild. If a harness starts prompting, check its flag against the
  table under *Permission posture* first.
- **pi-lens is unpinned too**, like the harnesses, and it injects its
  findings into the model's context. If it gets noisy on a small model (for
  example, treating import order as a blocker), its rules can be relaxed,
  or switch it off with `GDSA_PI_LENS=0`.
- **`tests/pi_smoke.sh` is not in CI.** It needs pi and Node on the runner;
  run it inside the image after a rebuild (see *pi* above).
- **`OPENAI_API_KEY`** is accepted by `compose.yml` but forwarded by neither
  `gdsa` nor either provider. Harmless, but it means the two entry points do
  not take exactly the same environment.
