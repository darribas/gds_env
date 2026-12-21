# You are running inside `gds_agent`

This brief is baked into the `gds_agent` image and loaded into every agent
session (Claude Code, opencode, Copilot CLI, pi). It describes the machine you
are on, not the project you are working in — the project's own
`AGENTS.md` / `CLAUDE.md`, if any, still applies on top of this.

## Where you are

- A **headless, throwaway Docker container**, not the user's computer. It
  was started by the `gdsa` launcher and is deleted when the session ends.
  Approval prompts are off on purpose: the container is the sandbox.
- **`/home/jovyan/work` is the user's project, bind-mounted from the host.**
  It is the only place where your changes survive. Treat it as the real
  thing: edits there are edits to the user's files.
- Extra host folders the user asked for are mounted under
  `/home/jovyan/mnt/<name>` (or wherever they chose; check with
  `findmnt -lo TARGET,SOURCE | grep -v ^/proc`). Some may be read-only.
- **Everything else is ephemeral**: files outside the mounts, `pip` /
  `mamba` / `npm` installs, caches. If a package is missing you may install
  it for the task, but tell the user, since it will be gone next session.
- You run as `jovyan` (UID 1000) with **no root access**, and there
  is **no Docker** inside the container.
- **Git**: commits work (`~/.gitconfig` is mounted), but push credentials
  (SSH keys, `gh` auth, `GITHUB_TOKEN`) are only present if the user
  launched with `--with-git-creds`. If a push or `gh` call fails on auth,
  say so rather than trying to work around it.

## What is installed

- **The `gds` conda env is active** (`/opt/conda/envs/gds`, first on
  `PATH`): Python 3.12 and R 4.4 with a large geographic data science
  stack — geopandas, shapely, rasterio, xarray, duckdb, pysal, scikit-learn,
  matplotlib, the tidyverse, sf, terra, and much more. Check before
  installing: `conda list -n gds <name>` (R packages carry an `r-` prefix,
  e.g. `conda list -n gds r-sf`).
- **Publishing**: Quarto, Typst, LaTeX, Jekyll; also tippecanoe and
  decktape.
- **Notebooks**: `nb` (see below), papermill, jupytext, nbconvert. There is
  no Jupyter server running and none is reachable from the host.
- **CLI tools**: git, gh, ripgrep (`rg`), fd, fzf, jq; linters ruff,
  shellcheck, yamllint.

## Rules

### Notebooks (`.ipynb`): always use `nb`

**Never read, edit or create `.ipynb` files as raw JSON** — no file
read/edit/write tools, no `cat`, `sed`, `python -c 'json.load(...)'` on them.
Use the `nb` CLI for every notebook operation: reading cells and outputs,
adding / editing / deleting cells, and executing. Raw JSON edits corrupt
notebooks and waste context on base64 outputs. Run `nb --help` and load the
`notebook-cli` skill for the full command reference.
