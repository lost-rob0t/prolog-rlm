# Retrieval / evidence expert

`rlm_retrieval_expert` is the generic deterministic runtime/contract slice for
#417. It owns retrieval/evidence planning, strategy/source selection, closed
evidence classification, conflicts/staleness/gap outcomes, corroboration
rules, bounded attempt state, and a canonical read-only tool projection. It is
backend-neutral and provider-free: normal planning runs zero model calls.

The reusable domain expert definition remains canonically owned by
`lost-rob0t/dotfiles/.zara/experts/` per dotfiles#292. This module is the
Prolog-RLM contract/engine integration required to execute the retrieval/evidence
expert, not a duplicate project-KB or domain expert.

```text
closed retrieval_request{...}
        -> Project Knowledge expert consulted first (project_kb/1)
        -> deterministic strategy/source plan (zero model calls)
        -> Project-KB evidence OR backend-neutral trusted sensor seam
        -> hard admission / conflict / corroboration / support closure
        -> closed retrieval_answer{...} + TAPS-style receipt
```

## Module layout

- `prolog/rlm_retrieval_expert.pl` — expert contract, host-bound registration,
  closed request normalization, Project-KB consultation, deterministic strategy
  selection, backend-neutral sensor/expansion seams, evidence evaluation,
  bounded attempt ledger, and answer/receipt construction.
- `test/rlm_retrieval_expert_test.pl` — native-free deterministic fixtures for
  strategy selection, Project-KB-first avoidance of vector/external work,
  corroboration/dependence collapse, conflicts, staleness, support closure,
  coverage, backend errors, bounded exhaustion, optional model expansion,
  two-project/snapshot isolation, and closed tool input validation.
- `docs/retrieval-expert.md` — this document.

It does not parse source, build an index, implement embeddings/vector/graph
storage, call a model in normal planning, or grant filesystem, network,
process, tool, or repository authority.

## Contracts

```prolog
rlm_retrieval_expert:expert_contract(-Contract).
rlm_retrieval_expert:retrieval_expert_register(
    +Tools, +Experts, +ProjectRegistry, +Project, +Options, -Outcome).
rlm_retrieval_expert:retrieval_handler(+Binding, +Goal, +Context, -Outcome).
rlm_retrieval_expert:retrieval_handler(+Goal, +Context, -Outcome).
rlm_retrieval_expert:retrieval_query_classes(-Classes).
rlm_retrieval_expert:retrieval_strategies(-Strategies).
rlm_retrieval_expert:retrieval_evidence_kinds(-Kinds).
rlm_retrieval_expert:retrieval_attempt_reset/0.
rlm_retrieval_expert:retrieval_attempt_reset(+Registry, +Project).
rlm_retrieval_expert:retrieval_attempt_stats(+Registry, +Project, -Stats).
```

`expert_contract/1` is fixed:

```text
id:           retrieval_evidence
accepts:      [retrieval_query/1]
produces:     retrieval_answer
specialties:  [retrieval, evidence, strategy, provenance, gaps]
requires:     []
effects:      []
fallback:     none
child_policy: children     % allows bound nested project_knowledge invocation
handler:      rlm_retrieval_expert:retrieval_handler
```

`retrieval_expert_register/6` binds the host-fixed source registry project and
closed policy options, registers `retrieval_evidence` in `Experts`, and
projects the canonical read tool `retrieval_query` through
`rlm_expert_tool:expert_tool_register/5`. Registration is a trusted host action;
model data never supplies a project, registry, handler, capability, root, or
expert id.

### Registration options

Options may be `[]`, a dict, or a list of `key(Value)` terms. Unknown/duplicate
options and invalid values fail closed.

| option | values | default |
| --- | --- | --- |
| `max_attempts` | positive integer | `3` |
| `min_independent_origins` | positive integer | `2` |
| `backends` | list subset of `[lexical, vector, external]` | `[external, lexical, vector]` (sorted) |
| `model_expansion` | `disabled` \| `enabled` | `disabled` |
| `namespace` | non-empty atom/string | `default` |

Options do not persist `allow_session` or widen authority; capabilities remain
empty (`requires:[]`). Invocation still requires `tool(retrieval_query)` in
the host capability set.

## Model-facing tool and request contract

The projected tool is `retrieval_query` with capability
`tool(retrieval_query)`, `effect:read`, and `requires:[]`. The model supplies
exactly one closed `retrieval_request{...}` value in `arguments:[...]`.

Closed request fields:

| field | values/required | notes |
| --- | --- | --- |
| `need` | required text | information need text |
| `query_class` | required; one of `identifier`, `symbol_relation`, `dependency`, `lexical`, `conceptual`, `broad_question` | drives deterministic strategy rules |
| `symbol` | optional text | required for `identifier`/`symbol_relation`; identifier seed or fallback for `dependency` |
| `file` | optional text | registered project-relative file seed/filter |
| `requirement` | optional text; default `default` | carried on evidence/gap records |
| `freshness` | `current` (default) \| `any` | current evidence requirements reject stale/unknown records |
| `profile` | `standard` (default) \| `current` \| `verify` \| `contested` \| `action_sensitive` | triggers typed obligations |
| `require_corroboration` | boolean; default `false` | requires configured independent origins |
| `sources` | optional list subset of `[project_kb, lexical, vector, external]` | limits additional backends; Project KB is always consulted |
| `limit` | optional integer 1..200; default `50` | passed to Project KB/sensor requests |

The schema and handler both fail closed on unknown fields (including `handler`,
`root`, `registry`, `capability`, `trust`, `pin`, `mandatory`, `attention_policy`),
unknown ops, invalid values, non-ground data, or cyclic data. Source/query text
cannot self-set pin/mandatory/trust/attention-policy metadata.

## Project Knowledge is consulted first

Every request invokes the registered `project_knowledge` expert through the
canonical expert runtime (`expert_invoke(..., project_kb(ProjectQuery), ...)`)
before any external/lexical/vector work:

| query class | Project-KB op | satisfied strategy mapping |
| --- | --- | --- |
| `identifier` | `resolve_symbol` | `exact` |
| `symbol_relation` | `references` | `structural` |
| `dependency` | `dependencies` | `graph` |
| `lexical` | `evidence` | direct non-snapshot evidence lookup -> `exact` |
| `conceptual` | `evidence` | direct non-snapshot evidence lookup -> `exact` |
| `broad_question` | `evidence` | direct non-snapshot evidence lookup -> `exact` |

Project KB satisfies the need only when its answer is current resolved with
relevant, non-snapshot results (for `evidence`, actual source observations;
the snapshot-only record is not sufficient). When satisfied, the plan contains
one `project_kb` step and no sensor/vector/lexical provider is invoked.

Project KB's stale/incomplete/blocked/unresolved/ambiguous/external statuses
and reasons are preserved in `project_kb_consultation` and `gaps`; a stale
project snapshot record preserves its snapshot revision/coherence/provenance
and is never treated as current evidence. If the Project Knowledge expert is
not registered or cannot be invoked, the request fails closed as `blocked`
(`project_kb_unavailable(...)`) with no external retrieval.

## Deterministic strategy and source selection

Normal planning uses closed rules over the normalized request, Project-KB
answer, host-configured backends, and observed state. Zero model calls occur.

Fallback rules when Project KB did not satisfy the need:

```text
identifier / symbol_relation / dependency:
    external available -> external (project_kb_insufficient_external_fallback)
    otherwise          -> no_available_strategy(Class)

lexical:
    lexical available  -> lexical
    external available -> external (lexical_backend_unavailable_external_fallback)
    otherwise          -> no_available_strategy(lexical)

conceptual:
    vector available   -> vector
    lexical available  -> lexical (vector_unavailable_lexical_fallback)
    external available -> external (vector_and_lexical_unavailable_external_fallback)
    otherwise          -> no_available_strategy(conceptual)

broad_question:
    lexical + vector   -> hybrid plan [lexical, vector]
    lexical only       -> lexical (hybrid_degraded_missing_vector)
    vector only        -> vector (hybrid_degraded_missing_lexical)
    external only      -> external (hybrid_backends_unavailable_external_fallback)
    otherwise          -> no_available_strategy(broad_question)
```

Each `strategy_plan` step is a closed
`retrieval_strategy_step{strategy, source_class, route, rule, reason, observed}`.
Top-level `explanation` includes a `consult_project_kb` decision with rule
`project_kb_checked_first` and per-step strategy decisions with rule/observed
state, so selection is explainable from rules and observed state.

## Trusted backend-neutral seams

The expert contains no backend-specific logic. #219 adapters (or test fixtures)
implement two dynamic trusted-host seams keyed by exact `(Registry, Project)`:

```prolog
rlm_retrieval_expert:retrieval_observation_provider(
    +Registry, +Project, +SensorRequest, -Outcome).

rlm_retrieval_expert:retrieval_expansion_provider(
    +Registry, +Project, +ExpansionRequest, -Outcome).
```

`SensorRequest` is a closed
`retrieval_sensor_request{strategy, source_class, request, world_model_cut,
attempt_number, namespace}`; it carries no backend-specific fields.
`ExpansionRequest` is a closed
`retrieval_expansion_request{request, world_model_cut, attempt_number, gaps,
namespace}`.

Sensor outcome accepted shapes:

```prolog
ok(retrieval_sensor_result{observations:List, coverage:Coverage, errors:List})
ok(List)                       % convenience: coverage=heuristic, errors=[]
error(Reason)
```

`Coverage` is one of `exhaustive_for_declared_fragment`, `bounded_structural`,
`heuristic`, `partial_backend`, `unknown`. Provider errors and partially
degraded coverage are explicit `partial_backend`/`resource_limited` evidence,
never an implicit LLM bailout.

Raw observation fields are closed:

```text
id, claim, source, source_class, kind(retrieved_observation|derived_relation),
origin, dependence_component, trust_class(trusted|observed|weak|unresolved),
freshness(current|stale|unknown), snapshot_revision, coherence, provenance,
stance(support|oppose|neutral),
role(evidence|counterexample|defeater|exception|identity_counterexample),
integrity(clean|suspicious), support_refs, backend_rank, lineage, subject
```

Unknown observation fields (such as `pin`, `mandatory`, `authoritative`, or
`trust`) fail closed as invalid observations. `source_class` must match the
selected strategy's source class. Backend-local rank data (`backend_rank`) is
preserved verbatim as selection provenance; no universal confidence is
invented and backend agreement never becomes truth/warrant.

## Evidence contract and result shape

`retrieval_answer{...}` is closed and includes:

```text
request, status, selected_strategy, strategy_plan, evidence, gaps,
obligations, explanation, project_kb_consultation, world_model_cut,
plan_fingerprint, support_closure, search_coverage, opposition_coverage,
receipt, rank_features, tie_break, attempt, expansion_trace, no_progress,
reason
```

Statuses: `satisfied`, `conflicting`, `stale`, `incomplete`, `missing`,
`candidate_only`, `exhausted`, `blocked`, `error`.

Blocked/error failure-path answers never echo raw unvalidated model input:
invalid-request, unbound-handler, and internal-exception answers set
`request:none`. Blocked answers produced after request normalization succeeded
(such as `project_kb_unavailable(...)`) may carry the validated closed
`retrieval_request`.

The closed evidence kinds are:

- `retrieved_observation` — admitted current source observation (Project KB or sensor).
- `derived_relation` — Project-KB dependency/impact-derived relation with step provenance.
- `candidate` — quarantined/unresolved/suspicious observation or optional model-expansion output; never authoritative.
- `corroborated` — fact supported by at least `min_independent_origins` distinct dependence/origin components.
- `conflicting` — preserved support/opposition sides linked by a deterministic `conflict_group`.
- `stale` — preserved stale record that cannot satisfy a current requirement.
- `missing` — explicit missing-evidence record for missing/incomplete/no-answer outcomes.

Every `retrieval_evidence` record carries a fixed closed field set including
`id, kind, subject, claim, requirement, source, source_class, origin,
dependence_component, independent_origins, corroborates, trust_class,
freshness, snapshot_revision, coherence, provenance, observation, file, path,
span, stance, role, integrity, authoritative, support_refs, conflict_group,
backend_rank, lineage, detail, rank_features`.

### Hard admission, freshness, staleness, suspicion

Hard admission runs before any ranking:

- Disallowed source classes are rejected (`source_not_allowed`).
- Under `freshness:current`, non-current evidence is converted to `stale`
  kind with `authoritative:false`, retained with a `stale_evidence/2` gap,
  and cannot support satisfaction. Stale Project-KB snapshots preserve their
  snapshot revision/coherence in `project_kb_snapshot_provenance`.
- Under `freshness:any`, no currentness requirement is imposed: current,
  stale, and unknown-freshness evidence are admitted consistently by
  Project-KB acceptance, hard-admission classification, and
  `seek_fresher_state` obligations. Observations without an explicit freshness
  default to `unknown`, so under `freshness:current` they are rejected as
  stale, while under `freshness:any` they remain admissible.
- `integrity:suspicious` observations are quarantined as `candidate` with
  `poisoning_suspicion/1`, never as semantic false and never as opposition.
- `trust_class:unresolved` observations become `candidate` with
  `unresolved_trust/1`.
- Suspicious/poisoned/unknown records cannot satisfy a requirement.

### Corroboration and source dependence

Origin components are collapsed by `dependence_component` (default `origin`).
Multiple backends/observations sharing one origin component count as one
source; retriever agreement is not independent corroboration. Weak sources
(`trust_class:weak`), `require_corroboration:true`, or `contested`/
`action_sensitive` profiles require at least `min_independent_origins` origin
components; failure yields status `incomplete`, a `requires_corroboration(Detail)`
gap with `required/found/origins/weak_source/independence_policy`, and an
unsatisfied `seek_independent_origin` obligation. Satisfied corroboration emits
a `corroborated` record with `independent_origins`, `corroborates`, combined
provenance, and a synthesis source class.

### Conflicts and opposition obligations

When admitted support and opposition both exist, both sides are emitted as
`conflicting` records with preserved claims/stances/provenance and a shared
`conflict_group`, status is `conflicting`, and gap
`conflicting_evidence(Group)` is recorded. No side is silently selected or
averaged away. Opposition-only evidence is also preserved as `conflicting`
with `opposition_without_support(Group)`.

Profiles map to typed TAPS/OATH obligations:

- `standard`: `seek_support`
- `current`: + `seek_fresher_state`
- `verify`: + `seek_refutation`, `seek_fresher_state`
- `contested`: + `seek_refutation`, `seek_exception_or_defeater`, `seek_fresher_state`, `seek_independent_origin`
- `action_sensitive`: + `seek_refutation`, `seek_exception_or_defeater`, `seek_fresher_state`, `seek_independent_origin`, `seek_identity_counterexample`
- weak/require-corroboration: ensures `seek_independent_origin`

Unsatisfied/not-established relevant obligations block satisfaction as
`incomplete` with `obligation_not_satisfied/3` gaps. Missing opposition is
reported as `not_established`/`not_sought` and `opposition_coverage` never
claims that no defeater exists merely because top-k did not contain one.

### Support closure, coverage, and receipt

Mandatory `support_refs` dependencies must resolve to admitted observations.
Missing mandatory dependencies produce `unsupported_evidence(Ref)` gaps,
`support_closure:partial`, and `incomplete` status even if a soft-ranked
observation exists. `support_closure` is closed:

```text
closed | partial | resource_limited | stale
```

A support-closed result can still have heuristic search coverage; the two are
reported independently. `search_coverage` is one of:

```text
exhaustive_for_declared_fragment | bounded_structural | heuristic |
partial_backend | unknown
```

Coverage is derived only from trusted sensor step results. A symbolic
Project-KB proof performs no sensor search, so it reports
`search_coverage:unknown` (and `opposition_coverage:not_sought`); it never
claims `exhaustive_for_declared_fragment` merely because its support is
support-closed. Exhaustive/bounded coverage requires an explicit sensor
coverage report, and multiple steps take the minimum rank.

`opposition_coverage` is one of `found`,
`searched_exhaustive_declared_fragment_none_found`,
`searched_bounded_none_found`, `searched_partial_none_found`, `not_sought`,
`unknown`. Provider errors degrade coverage to `partial_backend` and mark
support closure `resource_limited`; backend disagreement is preserved rather
than averaged.

`receipt` carries a TAPS-style projection/receipt with:
`world_model_cut` (project, snapshot revision, freshness, coherence, profile,
requirement freshness, namespace), `seeds`, `discovery_strategy`,
`hard_admission`, `hard_admission_result`,
`mandatory_support_dependencies`, `counterevidence`, `support_closure`,
`search_coverage`, `opposition_coverage`, `selection_integrity`,
`unresolved_frontier`, inspectable `rank_features`, deterministic
`tie_break = lexicographic([source_class,source,origin,
dependence_component,observation,id])`, and `fingerprint`.
`selection_integrity` records hard admission counts/rejections and explicitly
marks `ranking_is_warrant:false`, `fusion_is_warrant:false`,
`backend_disagreement_preserved:true`, `hard_admission_before_ranking:true`.

`plan_fingerprint` includes request hash, project snapshot revision,
freshness/coherence/profile/namespace, policy version, policy limits/backends,
model-expansion policy, strategy signature, and dependence-collapse policy.
Snapshot/coherence changes create a new attempt/fingerprint epoch.

## Optional model query expansion

Normal planning is zero-model. A host may explicitly configure
`model_expansion(enabled)`; disabled is the default. When enabled and no
authoritative support exists, the expert calls the trusted
`retrieval_expansion_provider/4` seam after deterministic evaluation.

Expansion outcome shapes:

```prolog
ok(retrieval_expansion_result{expansions:List, usage:retrieval_usage{model_calls:N, cost:C}, trace:Trace})
error(Reason)
```

Expansion items are closed (`id, claim|query, provenance, detail,
snapshot_revision, lineage`) and are always emitted as `kind:candidate`,
`source_class:model_expansion`, `trust_class:candidate`,
`authoritative:false`, never `retrieved_observation`/`corroborated`. They
cannot satisfy a requirement; `missing` becomes `candidate_only` when
candidates exist. `expansion_trace{enabled, invoked, reason, usage,
candidate_only:true, trace}` is separate from expert runtime usage (the expert
itself performs zero direct model calls), and a satisfied Project-KB need never
invokes expansion. Only the real expansion provider call increments its
reported usage and trace.

## Bounded attempts and no-progress state

Advisory strategy/attempt stats are stored separately from authoritative
evidence via dynamic `retrieval_attempt_state/7` keyed by exact
`(Registry, Project, Fingerprint)`. The key deliberately does not include the
expert registration or agent identity: registrations for the same
`(Registry, Project, Fingerprint)` share the advisory ledger, so repeated
failures across separate tool/expert bindings or agent calls in one project
epoch are bounded together. This is intended advisory cross-agent semantics,
not authoritative evidence. Repeated equivalent failed retrieval (statuses
`missing`, `stale`, `conflicting`, `incomplete`, `candidate_only`) increments
the failure count; once prior failures reach `max_attempts`, the next
identical request returns `status:exhausted`, `attempt.exhausted:true`,
`attempt.provider_invoked:false`, gap
`retrieval_budget_exhausted(PriorFailures, MaxAttempts)`, no provider call,
and `no_progress:true`. The exhausted answer and receipt report
`support_closure:resource_limited`, `search_coverage:unknown`, and
`opposition_coverage:not_sought` honestly (no search or support closure is
claimed for a skipped attempt). Repeated identical evidence digs the same
digest and sets `no_progress:true`; successful retrieval clears only the
matching fingerprint entry. A new snapshot revision/coherence or project
yields a new fingerprint epoch and fresh lineage, permitting a successful
post-exhaustion retry; older epoch failure entries remain advisory until
reset. The ledger has no automatic cleanup hook on project-registry destroy:
it is advisory state with no hygiene guarantee, so operators can call
`retrieval_attempt_reset/0,2` or use a fresh registry.
`retrieval_attempt_stats/3` exposes advisory stats;
`retrieval_attempt_reset/0,2` clear them.

## Tests and gates

```sh
swipl -q -s test/rlm_retrieval_expert_test.pl -g run_tests -t halt
swipl -q -s test/rlm_project_kb_expert_test.pl -g run_tests -t halt
swipl -q -s test/rlm_expert_tool_test.pl -g run_tests -t halt
swipl -q -s test/load_all.pl
git diff --check
```

The focused suite is native-free and uses the same public #98 semantic facts
and #99 snapshot seam fixtures as the project-KB expert tests. It covers:

- contract/closed enums, registration options, and closed tool schema;
- exact/structural/graph/lexical/vector/hybrid selection with zero model calls;
- Project-KB-first avoidance of lexical/vector/external work;
- explainable fallback with restricted backend availability;
- weak-source corroboration, same-origin retriever agreement, independent
  origins, and configured `min_independent_origins`;
- conflicting evidence preservation and verify-profile opposition gaps;
- stale sensor/Project-KB evidence under current requirements and mixed
  freshness;
- mandatory support dependency closure vs bounded search coverage, poisoning
  quarantine, backend errors, and closed metadata refusal;
- repeated failed retrieval bounds, no-progress, advisory shared-ledger
  stats, exhausted receipt honesty, and snapshot/project-epoch fingerprint
  retry behavior;
- optional model expansion metering/trace/candidate-only behavior and disabled
  default;
- backend-local rank preservation and two-project/snapshot isolation;
- closed model input rejection in schema and handler (including failure-path
  non-echo in `answer.request`), plus missing Project-KB fail-closed behavior;
- honest coverage behavior (symbolic Project-KB proofs stay `unknown`; sensor
  exhaustive reports are preserved) and consistent `freshness:any`
  acceptance of stale/unknown evidence.

## Integrator wiring needed

This slice intentionally edits only its owned paths. The integrator must wire:

1. `test/load_all.pl`: load `../prolog/rlm_retrieval_expert` and assert
   `rlm_retrieval_expert:rlm_retrieval_expert_ready` if readiness is tracked.
2. `test/deterministic_corpus.pl`: add
   `corpus_entry('rlm_retrieval_expert_test.pl',
   include(rlm_retrieval_expert)).`
3. `prolog/rlm.pl` (if runtime exports are desired): load
   `rlm_retrieval_expert` and optionally export registration/handler/attempt
   inspection predicates alongside `expert_tool_register/5`.
4. `docs/prolog-agent-roadmap.md` / `TODO.md` / issue bookkeeping owned by
   the integrator should record this slice's landing evidence and remaining
   #219 backend-adapter/dotfiles expert-library work.
5. Production #219 backend integration should implement the trusted
   `retrieval_observation_provider/4` and optional
   `retrieval_expansion_provider/4` seams from host-configured adapters,
   keyed by exact `(Registry, Project)`, with no backend-specific logic added
   to this module.
