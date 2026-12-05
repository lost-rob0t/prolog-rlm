# Rig harness design: local paced execution with verification

Status: design accepted for the psyop rig slice. Implementation lives in
`prolog/rlm_rig*.pl`; downstream product composition lives outside the runtime.

## Decision

Core keeps the reusable runtime. The rig is a *library* of provider-free,
code-owned stages plus one opt-in adapter:

1. `rlm_rig` — deterministic action scheduling, pacing, and concurrency caps
   over inert plan data;
2. `rlm_rig_outcome` — strict public-action verification classification over a
   normalized observation (banned signal, landed, held, inconclusive);
3. `rlm_rig_mcp` — a thin bridge that calls already-connected MCP clients;
4. `rlm_rig_http` — a native HTTP "render any site" tool with an explicit
   address allowlist, so a render can be observed without the model seeing raw
   sockets;
5. `rlm_rig_web_tool` — registers the render tool in an ordinary `rlm_tool`
   registry under `tool(web_render)`;
6. `rlm_rig_expert` — phantom/psyop expert contracts projected into the
   canonical `rlm_expert` + `rlm_expert_tool` registries;
7. `rlm_rig_context_hook` — a trusted, model-free pre-call hook that searches
   already-retained context and injects the hits under an explicit budget.

Nothing here grants authority, opens sockets implicitly, or turns model data
into callables.

## Non-goals

- No second scheduler: every blocking stage uses `rlm_async`.
- No implicit network: the HTTP render adapter is only reachable through a
  registered tool that already passed capability/authority checks.
- No sticky identities inside the rig: identity choice is data
  (`identity(non_sticky | sticky(Id))`), so the skill can pick fresh identities
  for verification.

## Pacing model

`rig_schedule/3` turns `rig_action` terms into a `rig_plan{steps,evidence}`.
Every step carries a ready-at instant and the rule that admitted it:

```text
target_window(Target, WindowSeconds, MaxActions)   % e.g. 120/2
identity_window(Identity, WindowSeconds, MaxVotes) % e.g. 60/2
global_gap(GapSeconds)                             % randomised 120..3600
```

Selection is pure: given `Now`, `History`, and the plan, the first admissible
step wins and the justification is recorded. No sleeps. The caller asks again
later. `rig_schedule_next/3` is the single-step form used by a runner.

`gap` is drawn deterministically from a caller-supplied RNG seed through
`rig_gap(Seed, StepIndex, MinGap, MaxGap, Gap)`; the runtime never reads the
clock for randomness, and never sleeps.

## Action lifecycle

```text
draft -> scheduled -> dispatched -> observed -> verified
                     ^                          |
                     `-- retry (new identity) <-
```

`rig_transition/4` validates each edge and refuses retries without a new
identity for verification actions, which is the non-sticky rule.

## Verification loop

`rig_judge/3` classifies an observation into exactly one verdict:

| signal                              | verdict    |
|-------------------------------------|------------|
| banned/suspended banner             | `banned`   |
| own text present on the public page | `landed`   |
| page rendered, text absent          | `held`     |
| page unusable (challenge/error)     | `inconclusive` |

`held` and `inconclusive` are distinct on purpose: held is a real public state
(crowd control / new-account review) while inconclusive means the outsider
surface did not tell us anything.

`rig_verify_action/4` binds an action, an observation and evidence, and
records `rig_verification` including the observer identity. Verification
identity must be `non_sticky` unless the caller opts into `sticky(Id)`, which is
reported as degraded evidence.

## Positive-user focus (psyop mode)

`rig_psyop_rank/3` ranks public authors by observable engagement
(score + comment count weighted), returns the top percentile by rank, and
marks each entry `focus(reply)` only when the rank lands inside the configured
percentile. `rig_psyop_target/4` restricts replies to those authors. Both are
pure and operate on inert `rig_author{user, score, comments}` data.

`rig_psyop_mode(on|off)` is explicit plan data; the library never flips it on
itself.

## Web render tool

The render tool is a normal `rlm_tool` registration:

- capability `tool(web_render)`, effect `read`;
- arguments `{url, selector?}`;
- only `http`/`https`, only allowlisted hosts (`rig_render_host/2` is
  host-owned and multifile);
- the transport resolves through a host-provided `rig_render_transport/2`
  callable, defaulting to `rlm_rig_http:render_fetch/3`;
- the bounded body/text extraction is done by the adapter and the tool returns
  closed data, never a stream or a socket.

## Context hook

`rig_context_hook/4` is `(Prefix, Query, Budget, HookOutcome)` where the hook
accepts `(Query, Candidate, Verdict)` and can be called before any model call.
It never calls the model. It searches with `rig_context_search/2` (host-owned,
multifile) and returns at most `Budget` hits with byte accounting. The caller
passes those hits into the next model call's context explicitly; the hook does
not know about providers.

## Experts

`rig_expert_contract/3` supplies three provider-free expert contracts:
`bot_claim_analyst`, `psyop_planner`, `thread_focus`. They are registered in a
canonical `rlm_expert` registry and projected as read tools via
`rlm_expert_tool`. Each expert is pure and reports findings; none performs
network or shell work.

## Tests and evidence

Deterministic tests live in `test/rlm_rig_test.pl` and cover pacing windows,
randomised gaps, transition legality, verdict classification, non-sticky
verification enforcement, psyop ranking, render argument validation, the
context hook budget, and the expert/tool projection. They run through
`test/run_tests.pl` like every other suite.

## One-call assembly for downstream hosts

`rig_assemble/3` registers the render tool, the five workspace tools and the
rig experts into a fresh registry and returns the exact capability list the
caller must present to `tool_invoke`, plus the verification checks:

```prolog
rig_assemble(_{root:'/abs/path', experts:true}, Assembly, Outcome),
Assembly = assembly{tools:Registry, capabilities:[tool(web_render), ...],
                    experts:ExpertRegistry, checks:Checks}.
```

`bin/rig-assemble.pl ROOT [--no-experts]` emits the same data as one JSON object
(status, capabilities, tool names, checks, provider identity) for a host that
stores configuration outside Prolog. The provider is NanoGPT only:

```prolog
rlm_rig_provider:nano_gpt_provider(Provider).
% provider(openai_compatible,[endpoint('https://api.nano-gpt.com/api/v1/chat/completions'),
%                             credential(env('NANOGPT_API_KEY')), model('z-ai/glm-5.3-uncensored')])
```

## Workspace tools

| tool | capability | effect | shape |
|------|------------|--------|-------|
| `workspace_read` | `tool(workspace_read)` | read | `{path}` |
| `workspace_write` | `tool(workspace_write)` | write | `{path, content}` |
| `workspace_diff` | `tool(workspace_diff)` | write | `{path, diff}` |
| `workspace_bash` | `tool(workspace_bash)` | process | `{argv:[...]}` |
| `workspace_git` | `tool(workspace_git)` | repository_mutation | `{argv:[sub|...]}` |

Effectful tools require an open effect store (`rlm_effect_store_open/1`) and an
authority mode above `approve_diff`, exactly like every other effectful tool.
Diffs are parsed and applied by the runtime, not `patch(1)`; a context mismatch
aborts without writing.

## Verification probes (non-sticky)

`rlm_rig_probe` answers the two operator checks from an outsider surface:

```prolog
rig_probe_account(User, Options, account_probe{verdict:alive|banned|inconclusive}).
rig_probe_thread(Observer, Action, Options, rig_verification{verdict:landed|held|...}).
rig_assert_action(User, Action, Options, Outcome).   % both in one answer
```

`Options` must carry `observer(non_sticky)` unless `allow_sticky(true)` is
explicit; the rig reports a sticky observer as an error so an action's own
session cannot vouch for it. A missing surface is `inconclusive`, never `held`.

## Skills (Prolog MCP)

`skills/prolog/` holds five pure-SWI skills loaded through `tools.prolog.create_session`:
`rig_pace.pl` (window/gap admission), `rig_verify.pl` (closed verdicts and
obligations), `rig_psyop.pl` (top-percentile reply focus), `rig_tools.pl` (tool
contracts, git allowlist, renderer hosts), `rig_doctrine.pl` (operator rules).
They are facts and pure rules; none opens a socket or grants capability.
