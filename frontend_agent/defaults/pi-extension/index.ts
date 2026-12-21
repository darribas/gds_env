// pi extension baked into gds_agent at /opt/gds_agent/pi-extension and
// loaded by `gdsa pi` with `-e`. Two jobs, both fail-open: a broken extension
// must never wedge the agent.
//
//  1. Providers: register the self-hosted providers declared in opencode.json
//     (one model list for opencode and pi; see skills/opencode-models).
//  2. Guard: route every tool call through /opt/gds_agent/ipynb_guard.py, the
//     same guard Claude Code, Copilot CLI and opencode use, and block it when
//     the guard says no.
//  3. Keep-alive: keep the active Ollama model loaded between turns.
//
// Paths are overridable so the extension can be tested outside the image:
//   GDS_AGENT_MODELS  opencode.json to read  (default /opt/gds_agent/opencode.json)
//   GDS_AGENT_GUARD   guard script to run    (default /opt/gds_agent/ipynb_guard.py)
//   GDS_AGENT_KEEPALIVE_MS  keep-alive interval (default 240000; for tests)
import { spawnSync } from "node:child_process"
import { existsSync, readFileSync } from "node:fs"

const MODELS = process.env.GDS_AGENT_MODELS || "/opt/gds_agent/opencode.json"
const GUARD = process.env.GDS_AGENT_GUARD || "/opt/gds_agent/ipynb_guard.py"

type OcModel = { name?: string; limit?: { context?: number; output?: number } }
type OcProvider = { name?: string; options?: { baseURL?: string }; models?: Record<string, OcModel> }

// "http://{env:OLLAMA_HOST}/v1" -> "http://host:11434/v1", or null when a
// referenced variable is unset (the provider is then skipped, not broken).
function expand(template: string): string | null {
  let missing = false
  const out = template.replace(/\{env:([A-Za-z_][A-Za-z0-9_]*)\}/g, (_, name) => {
    const v = process.env[name]
    if (!v) missing = true
    return v ?? ""
  })
  return missing ? null : out
}

function registerProviders(pi: any) {
  let config: { provider?: Record<string, OcProvider> }
  try {
    config = JSON.parse(readFileSync(MODELS, "utf8"))
  } catch (e) {
    console.warn(`gds_agent: could not read ${MODELS} (${(e as Error).message}); no self-hosted providers registered`)
    return
  }
  for (const [id, p] of Object.entries(config.provider ?? {})) {
    const baseUrl = p.options?.baseURL ? expand(p.options.baseURL) : null
    if (!baseUrl) continue // endpoint env unset: provider not in use this run
    const models = Object.entries(p.models ?? {}).map(([mid, m]) => ({
      id: mid,
      name: m.name ?? mid,
      reasoning: false,
      input: ["text"],
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
      contextWindow: m.limit?.context ?? 32768,
      maxTokens: m.limit?.output ?? 8192,
    }))
    pi.registerProvider(id, {
      name: p.name ?? id,
      baseUrl,
      api: "openai-completions",
      apiKey: "local", // self-hosted servers ignore it; pi needs one to list the models
      models,
    })
  }
}

function guard(pi: any) {
  // python3 also exits 2 when it cannot open the script, which would read as
  // "blocked" and wedge every tool call. A missing guard means no guard.
  if (!existsSync(GUARD)) {
    console.warn(`gds_agent: ${GUARD} not found; the .ipynb guard is off`)
    return
  }
  pi.on("tool_call", async (event: any) => {
    const input = event?.input ?? {}
    const payload = {
      tool_name: event?.toolName ?? "",
      tool_input: { path: input.path, command: input.command },
    }
    const r = spawnSync("python3", [GUARD], {
      input: JSON.stringify(payload),
      encoding: "utf8",
      timeout: 10000,
    })
    if (r.status === 2) return { block: true, reason: (r.stderr || "Blocked by ipynb guard").trim() }
  })
}

// Keep the active Ollama model loaded: every 4 minutes, ping Ollama with a
// 5-minute keep_alive window (the same cadence as gdsa's opencode loop). Done
// here rather than on the host because the extension knows the model.
// Timers start at session_start, never in the factory, which also runs for
// invocations without a session (e.g. --list-models).
function keepAlive(pi: any) {
  const host = process.env.OLLAMA_HOST
  if (!host) return
  const base = /^https?:\/\//.test(host) ? host.replace(/\/v1\/?$/, "") : `http://${host}`
  let model: { provider?: string; id?: string } | undefined
  let timer: ReturnType<typeof setInterval> | undefined
  const ping = () => {
    if (model?.provider !== "ollama" || !model.id) return
    fetch(`${base}/api/generate`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ model: model.id, keep_alive: "5m" }),
    }).catch(() => {})
  }
  pi.on("session_start", (_e: any, ctx: any) => {
    model = ctx?.model
    if (!timer) {
      timer = setInterval(ping, Number(process.env.GDS_AGENT_KEEPALIVE_MS) || 240_000)
      timer.unref?.() // never keep `pi -p` alive on its account
    }
  })
  pi.on("model_select", (e: any) => { model = e?.model })
  pi.on("session_shutdown", () => { if (timer) clearInterval(timer); timer = undefined })
}

export default function (pi: any) {
  try { registerProviders(pi) } catch (e) { console.warn(`gds_agent: provider setup failed: ${(e as Error).message}`) }
  try { guard(pi) } catch (e) { console.warn(`gds_agent: guard setup failed: ${(e as Error).message}`) }
  try { keepAlive(pi) } catch (e) { console.warn(`gds_agent: keep-alive setup failed: ${(e as Error).message}`) }
}
