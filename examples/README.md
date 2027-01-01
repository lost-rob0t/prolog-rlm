# prolog-rlm examples

These examples assume the installed `prolog-rlm` command is on `PATH` (see
`docs/install.md`). An uninstalled checkout can substitute
`swipl -q -s bin/prolog-rlm.pl --` for `prolog-rlm`.

## 1. Credential-free runtime walkthrough

```sh
prolog-rlm demo
```

This exercises opaque context, a capability-gated tool, adaptive recursion, supervised agents, graph checkpoint/resume, and the version-neutral MCP facade.

## 2. External context

```sh
prolog-rlm demo context --view
```

Or use external context in a real RLM call:

```sh
export OPENROUTER_API_KEY='...'

prolog-rlm rlm \
  "What token is present?" \
  --context "The token is EXAMPLE_CONTEXT_42."
```

## 3. Capability-gated tool use

```sh
prolog-rlm demo tool --json
```

The demo invokes the production `project_read` tool under `tool(project_read)` and reads only the repository test fixture.

## 4. Adaptive recursion

```sh
prolog-rlm demo recursion --view
```

For a credentialed recursive model call:

```sh
prolog-rlm rlm \
  "Answer using the supplied context." \
  --context "42 is the answer in this example." \
  --trace /tmp/rlm-example.json
```

## 5. Graph resume

```sh
prolog-rlm graph \
  --trace /tmp/graph-example.json

prolog-rlm trace-view /tmp/graph-example.json
```

The graph interrupts for approval, persists an in-memory checkpoint, resumes, and exposes history events.

## 6. MCP interoperability

```sh
prolog-rlm mcp --json
```

This exercises the version-neutral canonical command surface shared by the 2025 and 2026 MCP adapters.

## 7. Hosted OpenRouter direct completion

```sh
export OPENROUTER_API_KEY='...'

prolog-rlm direct \
  "Reply with HOSTED_OK" \
  --model openrouter/free
```

## 8. Local OpenAI-compatible completion

No credential:

```sh
prolog-rlm direct \
  "Reply with LOCAL_OK" \
  --endpoint http://127.0.0.1:8000/v1/chat/completions \
  --model local-model \
  --no-credential
```

Credential from an environment variable:

```sh
export LOCAL_LLM_KEY='...'

prolog-rlm direct \
  "Reply with LOCAL_OK" \
  --endpoint https://llm.example/v1/chat/completions \
  --model hosted-compatible-model \
  --credential-env LOCAL_LLM_KEY
```

## 9. JSONL trajectory export

```sh
prolog-rlm demo agent \
  --trace /tmp/agent-example.jsonl \
  --trace-format jsonl

prolog-rlm trace-view /tmp/agent-example.jsonl \
  --trace-format jsonl
```

See `docs/cli-demo-traces.md` for the trace schema, budgets, capability boundaries, and failure semantics.
