# Spec: `pi` as a fourth `gds_agent` harness

Status: **draft for review** (2026-12-21). Once it is built, fold what lands
into `frontend_agent/README.md` and `defaults/README.md`, then delete this
file. The README explains why a standalone spec should not outlive the build
(audit 2.6).

## What pi is

[pi](https://pi.dev) (`@earendil-works/pi-coding-agent`, v1.10.0 at the time
of writing, formerly `@mariozechner/pi-coding-agent`) is a minimal,
extensible terminal agent harness. Things that matter here:

- It has no per-tool approval prompts. Like opencode, it needs no "skip
  approval" flag.
- Its state lives in one agent dir, `~/.pi/agent`: `auth.json`,
  `settings.json`, `models.json`, `sessions/`, `trust.json`, extensions and
  skills.
- CLI flags **add to** the user's config instead of replacing it:
  `--append-system-prompt <file>`, `--skill <path>`, `-e <path>` (all
  repeatable), plus `--models <patterns>` to scope model selection.
- Extensions are TypeScript or JS files. They can register providers
  (`pi.registerProvider`) and block tool calls (`tool_call` →
  `{ block: true, reason }`).
- Built-in tools: `read`, `bash`, `edit`, `write` (`grep`, `find`, `ls` are
  optional). Built-in extensions include `mcp`, which connects only the
  servers you configure.
- It needs Node ≥ 22.19. The conda Node in `gds` is 26.

## Decisions

| | Choice | Why |
|---|---|---|
| Providers | **Self-hosted only**: the same `ollama` / `openai` endpoints as opencode | Matches opencode's posture. No cloud keys are forwarded. |
| Model list | **Read from `opencode.json`** using a baked pi extension | One list for both harnesses. The `opencode-models` skill stays the single procedure for changing it. |
| State | **Mount host `~/.pi/agent` rw**, the way `~/.claude` and `~/.copilot` are mounted | Logins, sessions and settings persist, and are shared with any pi on the host. |
| Project trust | **Keep pi's prompt**: no `--approve` / `--no-approve` | It only fires when a project has `.pi/`. Project extensions are arbitrary code and may run next to git creds. |
| Version | Unpinned, reinstalled on every build through `CACHEBUST` | The repo-wide policy (audit 4.1). |

## Changes

### 1. `frontend_agent/Dockerfile`

- Install pi below `CACHEBUST`, separate from the main `npm install -g` line
  because upstream asks for `--ignore-scripts`:

  ```dockerfile
  RUN npm install -g --ignore-scripts @earendil-works/pi-coding-agent \
   && npm cache clean --force
  ```

  Use npm, not the `pi.dev/install.sh` script. The script's advantage is
  `pi update`, which is useless in a throwaway container.
- `COPY pi-extension /opt/gds_agent/pi-extension`
- `COPY opencode.json /opt/gds_agent/opencode.json`: a model list at a path
  the host mounts never shadow (see §3).
- `ENV PI_OFFLINE=1`: no startup calls to `pi.dev`. Its version check and
  cloud model catalog are both moot here. Updates come from rebuilding the
  image.

### 2. Baked extension: `frontend_agent/defaults/pi-extension/index.ts`

One extension with two jobs. Both must fail open: a broken extension must
never wedge the agent (the same rule the guards follow).

**a. Providers.** At startup, read `$GDS_AGENT_MODELS` (default
`/opt/gds_agent/opencode.json`). For each `provider.<name>` it declares:

- Build `baseUrl` from `options.baseURL`, replacing `{env:X}` with
  `process.env.X`.
- Skip the provider, with one warning, if its env var is unset. Today
  `OPENAI_HOST` is optional.
- `pi.registerProvider(name, { baseUrl, api: "openai-completions", apiKey: "local", models })`,
  where models come from the keys of `provider.<name>.models`, plus
  `contextWindow` / `maxTokens` from `limit` when present.
- Pass opencode's top-level `model` back for gdsa to use as `--model`, or
  set it as the default from inside the extension.

**Name collision:** opencode's `openai` provider has the same name as pi's
built-in OpenAI provider. Proposal: register over it. Because the setup is
self-hosted only, shadowing real OpenAI is what we want, and model refs
(`openai/qwen4-35b-a3b`) stay the same in both harnesses. *Verify while
building*: check that `registerProvider` replaces the built-in model list
instead of merging into it. If it merges, rename the provider to
`openai-compat` and map the default model.

**b. `.ipynb` guard.** On `tool_call`, translate to the payload shape the
existing guard reads, `{tool_name, tool_input: {path, command}}`. pi's
`read`/`edit`/`write` use `path`, which `ipynb_guard.py` already accepts.
Pipe it to `/opt/gds_agent/ipynb_guard.py`. On exit 2, return
`{ block: true, reason: stderr }`. This is the opencode plugin's logic,
ported to pi; the guard script itself does not change.

### 3. `utils/gdsa`: new `gdsa pi [opts] [path]`

Modelled on `_cmd_opencode`.

| | |
|---|---|
| Options | `--with-git-creds`, `--mount`, as for the other harnesses |
| Mounts | `~/.pi/agent` → `/home/jovyan/.pi/agent` rw (`mkdir -p` on the host first). If host `~/.config/opencode/opencode.json` exists, mount it **ro** at `/opt/gds_agent/opencode.json`. `make install_gdsa` already seeds that file, so both harnesses see the same list. |
| Env | `OLLAMA_HOST` (resolved and DNS-pinned with the existing opencode logic), `OPENAI_HOST` if set, git tokens with `--with-git-creds`. Nothing else. |
| Command | `pi --append-system-prompt /opt/gds_agent/instructions/gds_agent.instructions.md --skill /opt/gds_agent/skills -e /opt/gds_agent/pi-extension --models 'ollama/*,openai/*' --model "$default"` |
| Preflight | Warn if `~/.pi/agent` is missing: first run starts fresh, and state persists there afterwards. Fail loud if `OLLAMA_HOST` cannot be resolved, as `opencode` does. |
| Keep-alive | Reuse the opencode loop, reading the active model from the newest session file in `~/.pi/agent/sessions/`. A cleaner later option is an in-extension `setInterval` that pings Ollama when `ctx.model.provider === "ollama"`, which needs no host-side loop. |

`--models` is a soft fence. A cloud login already in host `auth.json` could
still be selected by hand with `/model`. That matches how opencode treats
user config: the user wins. The brief does not mention it.

Also: add `pi` to `help`, the case dispatch and the header comment.

### 4. Docs and defaults

- `ENVIRONMENT.md`: "(Claude Code, opencode, Copilot CLI)" → add pi.
- `defaults/README.md`: add a pi row to the *Where it lands* table: brief
  (`--append-system-prompt`), skills (`--skill`), guard (`-e`).
- `README.md`: harness lists, subcommands, mounts, env passthrough,
  permission posture ("no flag: pi has no approval prompts"), repo layout.
- `skills/opencode-models/SKILL.md`: note that the list also feeds `gdsa pi`.
- `compose.yml`: a commented `~/.pi/agent` mount.

## Validation

1. `make build_agent` succeeds on amd64 and arm64.
2. `docker run --rm gds_agent pi --version`
3. `OLLAMA_HOST=x:1 OPENAI_HOST=y:1 docker run --rm -e OLLAMA_HOST -e OPENAI_HOST gds_agent pi -e /opt/gds_agent/pi-extension --list-models`
   lists exactly the models in `opencode.json`, under `ollama/` and
   `openai/`, and no built-in OpenAI models.
4. Guard: in a live `gdsa pi` session, ask it to `cat` a notebook and to
   `read` one. Both are blocked, with the `nb` message.
5. The brief and skills load: pi's startup resource listing shows
   `notebook-cli`, `opencode-models` and `env-packages`.
6. `gdsa pi` with no `~/.pi/agent` on the host: warns, runs, and the
   directory exists afterwards.

## Out of scope

- Cloud providers, `/login` flows and forwarding API keys.
- pi packages, prompt templates and themes beyond the defaults.
- RPC, JSON or SDK modes. `gdsa pi` is interactive only, like the others,
  although `pi -p` works in `gdsa shell`.
