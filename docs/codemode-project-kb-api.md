# Code Mode project-KB API boundary

`rlm_codemode_project_kb_bridge` is the Code Mode package seam onto the frozen
project-KB public APIs:

- `rlm_project_snapshot:project_kb_snapshot/3` from the freshness slice (#99);
- the canonical `project_kb_query` tool projected from the project-KB expert
  (#418) through `rlm_expert_tool:expert_tool_register/5`;
- the ordinary canonical tool runtime (`rlm_tool:tool_invoke_execute/6`,
  `rlm_tool:capabilities_normalize/2`) and closed-data normalizer
  (`rlm_closed_data:closed_data_normalize/2`).

It owns no parser, syntax/query/semantic index, `Project` model, second expert
or tool registry, scheduler, source reader, or raw file-read path. A Code Mode
execution therefore consumes project knowledge only through the same public
contracts as direct mode, typed plans, and verifier adapters.

## Public surface

```prolog
codemode_project_kb_request(+Context, +Request, -Outcome).
```

### Trusted host context

`Context` is host-built and never model-supplied:

```prolog
codemode_project_kb_context{
    tools: Tools,                  % canonical rlm_tool registry
    capabilities: Capabilities,    % exact caller capabilities
    project_registry: Registry,    % project source registry identity
    project: Project,              % project identity
    options: Options,              % optional tool invocation options; default []
    snapshot_api: Module           % optional; default rlm_project_snapshot
}.
```

Required fields are `tools`, `capabilities`, `project_registry`, and `project`.
Unknown context fields, missing required fields, invalid options, and invalid
`snapshot_api` values fail closed with a `codemode_project_kb_error` outcome.
`snapshot_api` exists so contract tests and trusted hosts can inject a provider
module exporting `project_kb_snapshot/3`; the production default is the
canonical `rlm_project_snapshot` module, with no test-only production branch.

### Closed request schema

Requests are closed ground data, normalized through
`rlm_closed_data:closed_data_normalize/2` before dispatch:

```prolog
project_kb_request{op: snapshot}.

project_kb_request{
    op: query,
    query: project_query{op: definitions, symbol: foo}   % opaque to the bridge
}.
```

- `op: snapshot` accepts no fields other than `op`.
- `op: query` requires `query` and accepts no other fields. `query` must be a
  `project_query{...}` dict; its operation vocabulary and argument validation
  remain owned by the project-KB expert tool.
- Unknown fields fail closed with `unknown_request_field`; missing fields fail
  with `missing_request_field`; wrong tags or non-dict/non-ground requests fail
  with `invalid_request` / `invalid_query`.
- Raw read operations (`read`, `raw_read`, `read_file`, `project_read`,
  `file_read`, `raw_file_read`) fail closed with `raw_read_forbidden`. Even when
  a raw read tool such as `project_read` is registered and the caller holds
  `tool(project_read)`, the bridge never substitutes it for the project-KB
  contract.

### Capability requirement

Every request requires `tool(project_kb_query)` in the caller's exact
capabilities. Capabilities are normalized with
`rlm_tool:capabilities_normalize/2`; missing capability fails with
`capability_denied` before any snapshot read or tool invocation. The bridge
passes only that exact normalized capability set to the canonical tool
runtime, so expert/tool `requires` checks, authority, budgets, tracing, and
cancellation semantics remain owned by `rlm_tool` and the expert projection.

### Snapshot pinning and result envelope

Each request performs at most one `project_kb_snapshot/3` call before
dispatching, and pins `Snapshot.revision` as `pinned_revision` in the result.
The snapshot term, including `coherence: complete` or
`partial(stale(...), unindexed(...), pending(...), failed(...))`, is preserved
unchanged.

Successful requests return:

```prolog
ok(codemode_project_kb_result{
       op: snapshot | query,
       pinned_revision: Revision,
       snapshot: project_snapshot{...},          % upstream term, unchanged
       tool_outcome: none | ToolOutcome,         % raw canonical tool outcome
       tool_trace: none | Trace
   })
```

For `op: query`, `tool_outcome` is the unchanged canonical tool outcome
(`ok(tool_execution{value: ExpertOutcome, trace: Trace})` where
`ExpertOutcome.result` is the closed project-KB answer dict). Provenance,
freshness, coherence, snapshot revision, evidence, usage, stale/incomplete/
ambiguous/blocked/error answer statuses, and truncation/next-cursor fields are
never rewritten or collapsed. Non-`ok` tool outcomes (`error`, or
`approval_required` if a registry policy ever produces one) and snapshot errors
(`error(project_snapshot_error{...})`) surface unchanged at the top level.

If the selected snapshot provider module is missing or does not export
`project_kb_snapshot/3`, the bridge fails closed with
`codemode_project_kb_error{kind: missing_upstream_api, api:
Module:project_kb_snapshot/3, ...}` instead of falling back to direct source
reads or a private implementation.

Snapshot provider outcomes are validated against the frozen contract before
use: only `ok(project_snapshot{...})` with a pinned ground `revision` and
`error(project_snapshot_error{...})` pass through. Any other winner shape fails
closed with `invalid_upstream_outcome`, malformed `ok`/`error` payloads or a
missing revision fail with `invalid_snapshot_contract`, and provider
exceptions, failures, or non-missing-API faults become `upstream_failure`.
The canonical tool invocation is likewise protected: tool errors and
`approval_required` outcomes pass through unchanged, while unexpected result or
outcome shapes become `invalid_upstream_outcome` and tool-runtime faults become
`upstream_failure`.

### Bridge errors

Bridge-built failures use `error(codemode_project_kb_error{kind: Kind, ...})`:

| `kind` | Meaning |
| --- | --- |
| `invalid_context`, `unknown_context_field`, `missing_context_field` | malformed or unknown host context |
| `invalid_request`, `invalid_query` | non-closed, wrong-tag, or malformed request/query |
| `missing_request_field`, `unknown_request_field` | closed request-field violation |
| `raw_read_forbidden` | raw read operation substitution attempt |
| `unsupported_operation` | operation outside `snapshot`/`query` |
| `capability_denied`, `invalid_capabilities` | missing `tool(project_kb_query)` or invalid capability set |
| `missing_upstream_api` | selected snapshot provider module/predicate unavailable |
| `invalid_snapshot_contract` | provider returned a malformed `ok`/`error` payload or a snapshot without a pinned ground revision |
| `invalid_upstream_outcome` | snapshot provider or tool runtime returned an outcome/result outside the frozen contract |
| `upstream_failure` | selected snapshot provider threw/failed or canonical tool invocation faulted |

## Frozen upstream contracts consumed

```prolog
rlm_project_snapshot:project_kb_snapshot(+Registry, +Project, -Outcome).
% Outcome = ok(project_snapshot{project, revision, source_digest, parser_set,
%               grammar_set, pack_versions, normalization_version, coherence,
%               files, created_at})
%         | error(project_snapshot_error{...})

% Registration performed by the host before requests:
rlm_project_kb_expert:project_kb_expert_register(
    +Tools, +Experts, +ProjectRegistry, +Project, +Options, -Outcome)
% Registers the expert and projects the canonical tool:
%   name project_kb_query, capability tool(project_kb_query), effect read,
%   arguments [project_query{op: resolve_symbol|definitions|references|calls|
%              imports|exports|dependencies|impact|evidence|state|why, ...}]
```

The bridge invokes the projected tool only by canonical name
`project_kb_query` through `rlm_tool:tool_invoke_execute/6` with
`_{arguments: [Query]}` and the host's exact capabilities/options. It never
auto-registers the expert or tool, never selects an expert itself, and never
calls internal project-query/semantic/source predicates.

## Conformance test

`test/rlm_codemode_project_kb_api_test.pl` proves the contract with local
fixtures declared in the test file:

- capability requirement (empty caps and `tool(project_read)` both denied
  before snapshot/tool calls; `tool(project_kb_query)` succeeds);
- context contract errors (`invalid_context`, `unknown_context_field`,
  `missing_context_field`) and `invalid_capabilities`;
- snapshot revision pinning once per request and unchanged partial coherence,
  including fail-closed missing-revision and malformed provider outcomes
  (`invalid_snapshot_contract`, `invalid_upstream_outcome`, `upstream_failure`);
- unchanged provenance/freshness/coherence and stale/incomplete answer
  contracts, including upstream snapshot errors, tool error and
  `approval_required` pass-through, and structured tool-runtime faults;
- raw read substitution and unknown request-field rejection;
- missing snapshot API reported as `missing_upstream_api`;
- static boundary check that the bridge imports only the allowed public modules,
  references no internal project modules, expert-tool internals, dynamic module
  loading/introspection, or raw file I/O.

The fixture snapshot provider is a dynamically declared module inside the test
file (injected via the documented `snapshot_api` context field); it does not
create upstream module files or copy core internals. The test uses the real
`rlm_tool`, `rlm_expert`, and `rlm_expert_tool` projection APIs for the fixture
`project_kb_query` tool.

Run:

```sh
swipl -q -s test/rlm_codemode_project_kb_api_test.pl \
  -g 'run_tests(rlm_codemode_project_kb_api),halt'
```

## Missing upstream APIs and shared wiring

At the slice base commit, the following upstream slices are not yet merged:

- `prolog/rlm_project_snapshot.pl` (`rlm_project_snapshot:project_kb_snapshot/3`)
  from freshness (#99);
- `prolog/rlm_project_kb_expert.pl` (`project_kb_expert_register/6` and the
  `project_kb_query` projection) from #418.

Integration wiring intentionally left to the shared-file owners:

1. Merge the freshness and project-KB-expert modules. The bridge default
   `snapshot_api: rlm_project_snapshot` then resolves to the real provider with
   no code change.
2. Code Mode package callers build the host context from their canonical
   registry/capabilities/project registry/project, ensure
   `project_kb_expert_register/6` has projected `project_kb_query` into that
   registry, and omit `snapshot_api` to use the canonical module.
3. Land shared manifests: add `prolog/rlm_codemode_project_kb_bridge.pl` to
   `test/load_all.pl` if it should load in aggregate, and add
   `test/rlm_codemode_project_kb_api_test.pl` to the deterministic corpus
   inventory. Those shared files are outside this slice's ownership.
4. Link this module from Code Mode package docs (`docs/codemode.md` when added)
   and the project-KB/expert docs as needed. Implementation of a parser,
   in-memory index, Project model, second expert/tool path, or raw source
   fallback belongs to no slice and must not be added here.
