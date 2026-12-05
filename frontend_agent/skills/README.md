# `frontend_agent/skills/`

Single source of truth for skills authored in this repo (as opposed to
`notebook-cli`, which `frontend_agent/Dockerfile` fetches from upstream
`jupyter-ai-contrib/nb-cli` at build time — that one isn't vendored here).

Each subdirectory is a normal `SKILL.md` skill (YAML frontmatter with
`name`/`description`, then the instructions body) — the same format both
Claude Code and opencode read, confirmed by the baked `notebook-cli`
skill at `~/.config/opencode/skills/notebook-cli/SKILL.md` in the image.

## Why one copy

Content here should never be duplicated by hand elsewhere. Instead:

- **In this dev repo**, Claude Code discovers project skills via
  `.claude/skills/<name>/`. Those paths are symlinks into this directory
  (e.g. `.claude/skills/opencode-models -> ../../frontend_agent/skills/opencode-models`),
  so there's exactly one file on disk to edit.
- **In the built `gds_agent` image**, `frontend_agent/Dockerfile` `COPY`s
  each shipped subdirectory into `/opt/gds_agent/skills/<name>/`, which every
  harness reads (see `../defaults/README.md` for how each one is pointed
  there).

Not every skill here ships in the image. `env-packages` documents a
*maintainer* workflow on this checkout — it needs `env/gds.yml`, `mamba`
and conda-forge access, none of which mean anything inside the built
`gds_agent` image — so it is wired to the `.claude/skills` symlink only,
with no Dockerfile `COPY`. That is the per-skill choice described below,
not an oversight.

Editing the `SKILL.md` in this directory is enough to update it
everywhere it's wired — but wiring a *new* skill into each consumer is a
separate, explicit step (next section).

## Wiring is per-skill, not automatic

Adding a directory here does not by itself ship it. Someone has to wire it:

- **Claude Code, in this dev repo**: add the `.claude/skills/<name>`
  symlink described above. `.claude/` is gitignored in this repo, so the
  symlink is local-only; it exists purely so the skill is usable while
  working in this checkout.
- **Inside the built image (all harnesses)**: add a
  `COPY skills/<name> /opt/gds_agent/skills/<name>` line to the
  "Agent defaults" block of the Dockerfile. Claude Code, Copilot CLI and
  opencode all read that directory, and each loads a skill only when its
  `description` matches the task, so shipping a skill costs little context.

Rules that must apply in every session belong in the always-loaded brief
(`../defaults/ENVIRONMENT.md`) instead, not in a skill.

## Adding a new skill

1. `mkdir -p frontend_agent/skills/<name>` and write `SKILL.md`.
2. `ln -s ../../frontend_agent/skills/<name> .claude/skills/<name>` for
   local Claude Code use in this repo.
3. Add the Dockerfile `COPY` line above if it should ship in the image.
