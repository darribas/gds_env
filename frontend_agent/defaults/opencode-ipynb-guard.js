// opencode plugin: route every .ipynb interaction through the `nb` CLI.
//
// Baked into the gds_agent image at ~/.config/opencode/plugin/. opencode has
// no command hooks, so this forwards each tool call to the same guard the
// Claude Code and Copilot CLI hooks run (/opt/gds_agent/ipynb_guard.py),
// translated to Claude Code's payload shape, and throws -- which blocks the
// call and shows the reason to the model -- when the guard says no.
// If the guard cannot run at all, the call goes through: a broken guard must
// never wedge the agent.
import { spawnSync } from "node:child_process"

const GUARD = "/opt/gds_agent/ipynb_guard.py"

export const GdsIpynbGuard = async () => ({
  "tool.execute.before": async (input, output) => {
    const args = output?.args ?? {}
    const payload = {
      tool_name: input?.tool ?? "",
      tool_input: { file_path: args.filePath, command: args.command },
    }
    const r = spawnSync("python3", [GUARD], {
      input: JSON.stringify(payload),
      encoding: "utf8",
      timeout: 10000,
    })
    if (r.status === 2) throw new Error((r.stderr || "Blocked by ipynb guard").trim())
  },
})
