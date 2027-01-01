# Project knowledge expert

`rlm_project_kb_expert` is the deterministic, read-only Project symbolic
knowledge expert for #418. It is a thin consumer of the existing #95 source
registry, #97 query observations, #98 semantic query surface and the #99
coherent project snapshot contract. It does not parse source, build a parallel
index, call a model, consult project text, or grant filesystem, process,
network, tool, or capability authority.

```text
registered Project/File + current #98 semantic observations
        + coherent #99 project snapshot
        -> project_knowledge expert (project_kb/1)
        -> canonical tool project_kb_query
        -> closed project_kb_answer{...}
```

## Module layout

- `prolog/rlm_project_kb_expert.pl` — expert contract, host-bound handler,
  closed query normalization/validation, op execution, snapshot freshness gate
  and closed answer construction.
- `prolog/rlm_expert_tool.pl` — shared readonly expert tool projection. This
  slice adds the optional closed `arguments_schema` projection field used to
  publish an expert-specific model-facing input schema.
- `test/rlm_project_kb_expert_test.pl` — native-free contract, launch,
  freshness, isolation, provenance and deterministic-supersession tests.

## Contracts

```prolog
rlm_project_kb_expert:expert_contract(-Contract).
rlm_project_kb_expert:project_kb_expert_register(
    +Tools, +Experts, +ProjectRegistry, +Project, +Options, -Outcome).
rlm_project_kb_expert:project_kb_handler(+Binding, +Goal, +Context, -Outcome).
rlm_project_kb_expert:project_kb_handler(+Goal, +Context, -Outcome).
rlm_project_kb_expert:project_kb_query_ops(-Ops).
```

`expert_contract/1` is the fixed `project_knowledge` contract:

```text
id:          project_knowledge
accepts:     [project_kb/1]
effects:     []
fallback:    none
child_policy:never
requires:    []
handler:     rlm_project_kb_expert:project_kb_handler
```

The contract is provider-free/read-only and deterministic. Normal reasoning
makes zero model calls.

`project_kb_expert_register/6` binds the host-fixed project, source registry
and root:

- `ProjectRegistry` must already know `Project` (`project_source_project/3`).
- `Root` comes from an explicit option (`[root(Root)]`, `[project_root(Root)]`,
  `_{root:Root}` or `_{project_root:Root}`) or the project metadata's
  `project_root`.
- Unknown/duplicate registration options fail closed.
- It registers the bound `project_knowledge` expert in `Experts` and projects
  the canonical read tool `project_kb_query` into `Tools` through
  `rlm_expert_tool:expert_tool_register/5`.
- Tool-name uniqueness and tool-registry validity are preflighted before
  `expert_register/3`, so a duplicate `project_kb_query` or invalid tool
  registry fails closed without registering `project_knowledge` or advancing
  the shared expert registry generation. Existing sibling projections in the
  same `Experts` registry stay valid.
- If projection still fails after expert registration, the newly registered
  expert is rolled back.

`project_kb_expert_register/6` returns
`ok(project_kb_expert{expert_id:project_knowledge, tool:project_kb_query,
project:Project, root:Root, schema:ToolSchema})`.

## Model-facing tool and auto-invocation contract

The projected tool is `project_kb_query` with capability
`tool(project_kb_query)`, `effect:read`, and `requires:[]` from the expert
contract. Registration and projection grant nothing: invocation still requires
`tool(project_kb_query)` in the tool capability set, as for every canonical
tool.

The model tool-call output supplies only the positional argument vector
containing one closed `project_query{...}` value:

```prolog
tool_invoke(Tools,
            [tool(project_kb_query)],
            project_kb_query,
            json{arguments:[project_query{op:resolve_symbol, symbol:helper}]},
            [],
            Outcome,
            Trace).
```

Equivalently, the same tool is projected to the typed-plan runtime with
`tool_registry_runtime_tools/3` and invoked by a plan step
`tool(project_kb_query, literal(json{arguments:[...]}), Result)`.

Model data never supplies a handler, project, source registry, root,
capability set, expert id, or expert registry. Those are frozen in the
registered expert contract and the tool projection binding. The model-facing
schema is closed at both levels:

```text
{arguments: [project_query{...}]}   additional_properties:false
project_query{...}                  additional_properties:false
```

The handler re-validates the closed data again even when invocation bypasses
the tool schema. Unknown query fields, fields not allowed for the selected op,
unknown ops, invalid kinds, missing required fields, invalid limits/cursors,
non-ground or cyclic data all fail closed as an explicit blocked answer.
Unknown/extra tool argument fields (for example `handler`, `root`, `registry`,
`capability`) are rejected by tool schema validation before the expert runs.

### Query ops and argument fields

Closed fields: `op`, `symbol`, `kind`, `file`, `caller`, `target`,
`requirement`, `limit`, `cursor`. `kind` is restricted to the closed #98
symbol kinds. `file` is a registered project-relative path, not a filesystem
operation. `limit` is 1..200 (default 50); `cursor` is zero-based (default 0).

| op | required | optional filters/fields | primary result key |
| --- | --- | --- | --- |
| `resolve_symbol` | `symbol` | `kind`, `limit`, `cursor` | `matches` |
| `definitions` | — | `symbol`, `kind`, `file`, `limit`, `cursor` | `definitions` |
| `references` | `symbol` | `file`, `limit`, `cursor` | `matches` |
| `calls` | — | `symbol` (callee), `caller`, `file`, `limit`, `cursor` | `matches` |
| `imports` | — | `file`, `target`, `limit`, `cursor` | `matches` |
| `exports` | — | `symbol`, `file`, `limit`, `cursor` | `matches` |
| `dependencies` | `file` or `symbol` | `file`, `symbol`, `limit`, `cursor` | `dependency_path` |
| `impact` | `symbol` or `file` | `symbol`, `file`, `limit`, `cursor` | `matches` |
| `evidence` | — | `symbol`, `file`, `requirement`, `limit`, `cursor` | `evidence` |
| `state` | — | — | `matches` |
| `why` | `symbol` | `kind` | `matches`, `provenance_path`, `evidence` |

`why` resolves a symbol and does not accept `file`; supplying `file` for
`why` fails closed as `fields_not_allowed(why, [file])` rather than silently
ignoring it.

The full generated schema (including the closed op `enum`, symbol-kind `enum`,
field descriptions, minimum/maximum limits) is visible through
`tool_discover/2` and `tool_lookup/3`.

## Answer result contract

Every accepted `project_kb/1` goal produces a closed `project_kb_answer` dict:

```text
query              normalized closed project_query{...}
status             resolved | ambiguous | unresolved | external | stale |
                   incomplete | unknown | blocked | error
snapshot_revision  revision from the coherent snapshot, or none
freshness          current | stale | incomplete | unknown
coherence          complete | partial(stale(..), unindexed(..),
                   pending(..), failed(..)) | unknown
truncated          boolean
matches            list (as relevant)
definitions        list (as relevant)
dependency_path    list (as relevant)
provenance_path    list (as relevant)
evidence           list (as relevant)
next_cursor        optional integer, present only when truncated
reason             optional closed reason (gating, invalid query, errors)
```

The handler returns the closed answer inside the normal `expert_outcome`
(`status:succeeded`, `usage.model_calls:0`) rather than inventing a successful
finding. A domain-level `stale`, `incomplete`, `blocked` or `error` status is
part of the answer value; tool admission/budget failures remain ordinary tool
errors.

The `status` field is a superset vocabulary from the frozen contract: this
expert emits `resolved`, `ambiguous`, `unresolved`, `external`, `stale`,
`incomplete`, `blocked`, and `error`. Missing or unknown snapshot state is not
reported as `status:unknown`; it maps fail-closed to `blocked` (snapshot
error, no provider, project mismatch, invalid record, or invalid coherence),
`stale` (partial coherence with stale files), or `incomplete` (partial
coherence without stale files, or registered files lacking current semantic
knowledge). `freshness:unknown` is emitted with `blocked` answers. The
`status:unknown` value remains reserved/forward-compatible in the advertised
vocabulary and is never emitted by this expert.

Resolution preserves `resolved`, `ambiguous`, `unresolved`, `external` and
`incomplete` distinctly. `resolve_symbol` maps directly onto
`rlm_project_semantic:project_semantic_resolve/4`; `imports` attaches each
import's target resolution and reports `external` for unknown external import
targets. `incomplete` carries `missing_files(Files)` when registered files have
no current semantic knowledge. `why` reconstructs the path from the definition
observation through its #98 source provenance to the snapshot revision and
returns the same definition as a closed evidence reference. `evidence` returns
closed `project_evidence` records carrying spans, provenance, requirement
labels and snapshot freshness. `dependency_path` is the bounded cycle-safe
transitive closure of #98 file dependencies; `impact` combines target,
references, direct calls, transitive callers (with supporting call steps) and
reverse importers.

## Freshness policy

Current-state answers require a coherent complete snapshot:

```prolog
rlm_project_snapshot:project_kb_snapshot(+ProjectRegistry, +Project, -Outcome)
% ok(project_snapshot{project, revision, source_digest, parser_set,
%                      grammar_set, pack_versions, normalization_version,
%                      coherence, files, created_at})
% | error(project_snapshot_error{...})
```

The expert calls that frozen seam automatically when `rlm_project_snapshot`
is loaded. A trusted host/test fixture can install a ground
`rlm_project_kb_expert:snapshot_provider/3` clause keyed by the exact
`(ProjectRegistry, Project)` pair; production wiring uses the canonical module.

Mapping:

| snapshot outcome/coherence | freshness | answer status for current queries |
| --- | --- | --- |
| `ok` + `coherence:complete` | `current` | normal answer (`resolved`/op-specific) |
| `ok` + `partial(stale([...]),...)` | `stale` | `stale`, empty result lists, explicit reason |
| `ok` + `partial(...)` without stale files | `incomplete` | `incomplete`, empty result lists, explicit reason |
| snapshot error / no provider / project mismatch / invalid record | `unknown` | `blocked`, empty result lists, explicit reason |

A snapshot whose `project` does not equal the bound host project is rejected
as `project_mismatch`; facts from one project never satisfy another project's
query. The `state` op is the one inspection exception: for stale or incomplete
coherent snapshots it returns the snapshot state record in `matches` while its
status remains `stale` or `incomplete`, never `resolved`. Missing/error
snapshots return `blocked` with no state match. Stale facts remain inspectable
through `state` but never silently satisfy a current query.

## Tests and gates

```sh
swipl -q -s test/rlm_project_kb_expert_test.pl
swipl -q -s test/rlm_expert_tool_test.pl
swipl -q -s test/load_all.pl
swipl -q -s test/run_tests.pl
git diff --check
```

The focused test is native-free: it seeds closed #98 observation facts for a
real source registry and supplies a coherent snapshot through the trusted
`snapshot_provider/3` seam. It covers contract/schema, direct and typed-plan
tool invocation, zero model calls, closed input rejection in schema and
handler, ambiguous/unresolved/external/incomplete outcomes, stale/partial/
missing/error snapshots, provenance/why/evidence/dependency closure/impact,
pagination/truncation, deterministic supersession after a source generation
change, and two-project isolation (including rejecting a cross-project
snapshot).

## Integrator wiring needed

This slice intentionally does not edit shared manifest/landing files. The
integrator must add:

1. `test/load_all.pl`: load `../prolog/rlm_project_kb_expert` (and the #99
   `rlm_project_snapshot` module when freshness lands) and assert its ready
   predicate if that manifest tracks readiness.
2. `test/deterministic_corpus.pl`: add
   `corpus_entry('rlm_project_kb_expert_test.pl',
   include(rlm_project_kb_expert)).`
3. `prolog/rlm.pl` (if runtime exports are desired by downstream consumers):
   load `rlm_project_kb_expert` and optionally export
   `project_kb_expert_register/6` alongside `expert_tool_register/5`.
4. `docs/expert-tools.md`: document the optional `arguments_schema` projection
   field (a closed full tool-arguments JSON-schema dict) and the
   `project_kb_query` example/pointer to this document, keeping consistency
   with #513 work.
5. Freshness integration: ensure `rlm_project_snapshot` is loaded where the
   host expects `project_kb_snapshot/3`; no `rlm_project_snapshot.pl` is
   created or duplicated here. When freshness lands, extend strict-current
   acceptance to exercise the real coherent snapshot module instead of only
   the test `snapshot_provider/3` seam.
6. Roadmap/TODO/issue bookkeeping owned by the integrator should record this
   slice's landing evidence and remaining freshness-dependent acceptance.
