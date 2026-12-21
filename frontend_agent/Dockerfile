ARG base_image
FROM ${base_image}

USER root

#--- System tools agents reach for ---#
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        ripgrep \
        fd-find \
        fzf \
        jq \
        shellcheck \
        yamllint \
 && ln -s "$(command -v fdfind)" /usr/local/bin/fd \
 && rm -rf /var/lib/apt/lists/*

# None of gh/npm/curl-installer below pin a version, so an unchanged
# Dockerfile is a cache hit even when upstream has shipped a newer release.
# Bust the cache for everything below on every build (Makefile passes
# --build-arg CACHEBUST=$(date +%s)) so harnesses always install latest.
ARG CACHEBUST=1
RUN echo "cachebust=${CACHEBUST}" > /dev/null

# Three of the installs below are `curl ... | bash`. Without pipefail the
# pipeline reports bash's status, so a failed download yields a successful
# layer and a missing tool (hadolint DL4006).
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

#--- GitHub CLI (official apt repo) ---#
# `mkdir -p -m` only applies the mode to the deepest directory (SC2174),
# so set it explicitly.
RUN mkdir -p /etc/apt/keyrings \
 && chmod 755 /etc/apt/keyrings \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

# No Node is installed here. The base gds image already carries one in the
# conda env, and it is what actually resolves: PATH puts
# /opt/conda/envs/gds/bin ahead of /usr/bin, so the `npm install -g` below
# runs the conda npm (Node 26 at the time of writing) with global prefix
# /opt/conda/envs/gds. A NodeSource Node 20 used to be installed here and was
# never reached -- 31 MB of deb, shadowed on PATH, and older than the Node it
# was shadowed by (audit 1.5).

#--- Agent harnesses + LSPs (system-wide via npm) ---#
RUN npm install -g \
        @anthropic-ai/claude-code \
        @github/copilot \
        bash-language-server \
        dockerfile-language-server-nodejs \
        markdown-language-server \
        pyright \
        typescript \
        typescript-language-server \
        vscode-langservers-extracted \
        yaml-language-server \
 && npm cache clean --force

#--- pi (separate line: upstream asks for --ignore-scripts, which the LSPs
# above may rely on not being set). Not the pi.dev installer: its advantage is
# `pi update`, which is pointless in a throwaway container -- rebuild instead.
RUN npm install -g --ignore-scripts @earendil-works/pi-coding-agent \
 && npm cache clean --force

#--- pi-lens: LSP + linter feedback for pi after every edit. Loaded by
# `gdsa pi` from /opt/gds_agent/pi-lens (symlink below). Install scripts are
# left on: its ast-grep dependency may need them. pi maps its own modules
# for extensions, so this does not pull in a second copy of pi. The linters
# it drives are baked here rather than left to its auto-install, which would
# re-download them into the throwaway ~/.pi-lens every session: pyright
# (npm, above), ruff (below), shellcheck and yamllint (apt, top).
RUN npm install -g pi-lens \
 && npm cache clean --force
RUN /opt/conda/envs/gds/bin/python -m pip install --no-cache-dir ruff

#--- R language server (into the existing gds R env) ---#
RUN /opt/conda/envs/gds/bin/Rscript -e 'install.packages("languageserver", repos="https://cloud.r-project.org")'

#--- Agent defaults: one canonical tree, wired into every harness ---#
# /opt/gds_agent holds the environment brief, the skills and the .ipynb guard.
# Each harness is pointed at it through a path the gdsa host mounts never
# shadow (gdsa mounts the whole of ~/.claude and ~/.copilot from the host, so
# nothing baked under those would be seen). See frontend_agent/defaults/README.md.
#   * Claude Code -- its admin ("managed") locations under /etc/claude-code:
#     CLAUDE.md (always loaded), managed-settings.d/ (the PreToolUse hook) and
#     .claude/skills/. These merge with, and cannot be removed by, the user's
#     own ~/.claude config.
#   * Copilot CLI -- COPILOT_CUSTOM_INSTRUCTIONS_DIRS / COPILOT_SKILLS_DIRS
#     (ENV below), plus the hook as a plugin gdsa loads with --plugin-dir.
#   * opencode -- `instructions` in opencode.json, skills and plugin under
#     ~/.config/opencode (gdsa mounts single files there, not the directory).
COPY defaults/ENVIRONMENT.md /opt/gds_agent/instructions/gds_agent.instructions.md
COPY defaults/ipynb_guard.py /opt/gds_agent/ipynb_guard.py
COPY defaults/copilot-plugin /opt/gds_agent/copilot-plugin
COPY skills/opencode-models /opt/gds_agent/skills/opencode-models
COPY defaults/claude-managed-settings.json /etc/claude-code/managed-settings.d/50-gds-agent.json
#   * pi -- nothing is baked under ~/.pi (gdsa mounts the host's ~/.pi/agent);
#     `gdsa pi` passes --append-system-prompt, --skill and -e pointing here.
#     The extension registers the opencode.json providers, runs the guard and
#     keeps the Ollama model warm. tests/ holds its smoke test.
COPY defaults/pi-extension /opt/gds_agent/pi-extension
COPY opencode.json /opt/gds_agent/opencode.json
COPY tests /opt/gds_agent/tests
RUN ln -s "$(npm root -g)/pi-lens" /opt/gds_agent/pi-lens
# notebook-cli skill: fetched from upstream so it tracks latest.
RUN git clone --depth 1 https://github.com/jupyter-ai-contrib/nb-cli /tmp/nbcli \
 && cp -r /tmp/nbcli/skills/notebook-cli /opt/gds_agent/skills/ \
 && rm -rf /tmp/nbcli \
 && mkdir -p /etc/claude-code/.claude \
 && ln -s /opt/gds_agent/instructions/gds_agent.instructions.md /etc/claude-code/CLAUDE.md \
 && ln -s /opt/gds_agent/skills /etc/claude-code/.claude/skills \
 && chmod -R a+rX /opt/gds_agent /etc/claude-code \
 && chmod a+x /opt/gds_agent/ipynb_guard.py

ENV COPILOT_CUSTOM_INSTRUCTIONS_DIRS=/opt/gds_agent/instructions \
    COPILOT_SKILLS_DIRS=/opt/gds_agent/skills \
    PI_OFFLINE=1
# PI_OFFLINE: no startup calls to pi.dev. Its version check and cloud model
# catalog are both moot here: providers are self-hosted, updates are rebuilds.

#--- Baked opencode config (user mount overrides) ---#
COPY opencode.json /home/${NB_USER}/.config/opencode/opencode.json
COPY tui.json /home/${NB_USER}/.config/opencode/tui.json
COPY defaults/opencode-ipynb-guard.js /home/${NB_USER}/.config/opencode/plugin/gds-ipynb-guard.js
RUN ln -s /opt/gds_agent/skills /home/${NB_USER}/.config/opencode/skills \
 && chown -R ${NB_UID}:${NB_GID} /home/${NB_USER}/.config

#--- Baked Claude Code settings (user mount overrides) ---#
# No PATH override here: nb-cli's bin dir is already on PATH via the ENV line
# below, and a host-only PATH override (e.g. for bare-metal Claude) would not
# resolve inside the container.
RUN mkdir -p /home/${NB_USER}/.claude
COPY claude-settings.json /home/${NB_USER}/.claude/settings.json
RUN chown -R ${NB_UID}:${NB_GID} /home/${NB_USER}/.claude

USER ${NB_UID}
WORKDIR /home/${NB_USER}

# Put per-user bin dirs on PATH before running the install scripts so
# they don't warn about "not in PATH".
ENV PATH=/home/${NB_USER}/.opencode/bin:/home/${NB_USER}/.nb-cli/bin:${PATH}

#--- opencode (vendor install script, into user HOME) ---#
RUN curl -fsSL https://opencode.ai/install | bash

#--- nb-cli (jupyter-ai-contrib, into user HOME) ---#
RUN curl -fsSL https://raw.githubusercontent.com/jupyter-ai-contrib/nb-cli/main/install.sh | bash

WORKDIR /home/${NB_USER}/work

ENTRYPOINT []
