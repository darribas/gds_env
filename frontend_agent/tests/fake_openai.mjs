// A scripted stand-in for an OpenAI-compatible model server, for testing
// `gdsa pi` wiring without a GPU. No dependencies.
//
//   node fake_openai.mjs <port> '<tool>' '<json args>'
//
// Every model listed in opencode.json behaves the same: on a turn with no
// tool result yet it calls <tool> with <json args>; once a tool result is in
// the conversation it replies with that result's text, prefixed "TOOL RESULT:".
// So `pi -p` prints exactly what the tool (or the guard) returned.
// Ollama keep-alive pings (POST /api/generate) get {} and, when FAKE_LOG is
// set, their bodies are appended to that file one per line.
import { appendFileSync } from "node:fs"
import { createServer } from "node:http"

const [port, tool, args] = process.argv.slice(2)

function sse(res, chunks) {
  res.writeHead(200, { "content-type": "text/event-stream" })
  for (const c of chunks) res.write(`data: ${JSON.stringify(c)}\n\n`)
  res.end("data: [DONE]\n\n")
}

const chunk = (model, delta, finish = null) => ({
  id: "fake", object: "chat.completion.chunk", created: 0, model,
  choices: [{ index: 0, delta, finish_reason: finish }],
})

const text = (c) => typeof c === "string" ? c
  : Array.isArray(c) ? c.map((p) => p.text ?? "").join("") : JSON.stringify(c)

createServer((req, res) => {
  let body = ""
  req.on("data", (d) => (body += d))
  req.on("end", () => {
    if (req.url === "/api/generate") {
      if (process.env.FAKE_LOG) appendFileSync(process.env.FAKE_LOG, body + "\n")
      res.writeHead(200, { "content-type": "application/json" }).end("{}")
      return
    }
    if (!req.url.endsWith("/chat/completions")) { res.writeHead(404).end(); return }
    const { model, messages } = JSON.parse(body)
    const result = [...messages].reverse().find((m) => m.role === "tool")
    if (result) {
      sse(res, [chunk(model, { role: "assistant", content: `TOOL RESULT: ${text(result.content)}` }),
                chunk(model, {}, "stop")])
    } else {
      sse(res, [chunk(model, { role: "assistant", tool_calls: [{ index: 0, id: "call_1", type: "function",
                  function: { name: tool, arguments: args } }] }),
                chunk(model, {}, "tool_calls")])
    }
  })
}).listen(Number(port), "127.0.0.1")
