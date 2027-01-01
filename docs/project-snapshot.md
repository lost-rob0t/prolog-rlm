# Coherent project-KB snapshots and freshness

`rlm_project_snapshot` is the #99 coherence, refresh, invalidation, and
evidence-adapter facade above the source, syntax, query, and semantic layers.
It adds no second parser or parallel index. It consumes:

- file identities, hashes, generations, and grammar registry from
  `rlm_project_source`;
- versioned syntax generations from `rlm_project_syntax`;
- persisted query extractions and pack identities from `rlm_project_query`;
- normalized semantic observations and normalizer version from
  `rlm_project_semantic`.

## Snapshot API

```prolog
project_kb_snapshot(+Registry, +Project, -Outcome).
```

`Outcome` is:

```text
ok(project_snapshot{
     project, revision, source_digest,
     parser_set, grammar_set, pack_versions,
     normalization_version, coherence, files, created_at
   })
| error(project_snapshot_error{kind, operation, detail/exception, ...})
```

- `revision` is a deterministic SHA-256 digest of the project, source digest,
  parser/grammar/pack configuration, normalization version, coherence value,
  and per-file revision inputs. `created_at` is observation time only and is
  excluded from `revision`, so a restart that hydrates equivalent journaled
  observations produces the same revision.
- `source_digest` covers every registered project file identity, path, hash,
  generation, and lifecycle flags.
- `parser_set` is a sorted list of `parser_config(Language, Backend, Status,
  GrammarRefOrNone)` entries for project file languages.
- `grammar_set` is a sorted list of `grammar_config(Language, Ref, Identity,
  Version, Abi, State)` entries for registered grammars of project languages.
- `pack_versions` is a sorted list of `pack_version(Language, Purpose,
  Identity, Sha256, Version)` entries for active query packs of project
  languages.
- `normalization_version` is the active semantic normalizer version from
  `project_semantic_normalization_version/1`.
- `files` is a sorted list of `project_snapshot_file{file, project, path,
  hash, generation, state, freshness, parse, extraction,
  semantic_extraction, normalization_version, reason}` entries.

### Coherence vocabulary

`coherence` is closed:

```text
complete
partial(stale(Files), unindexed(Files), pending(Files), failed(Files))
```

The four file lists are sorted and disjoint. `complete` requires every
registered project file to have a current query extraction whose file
hash/generation, active grammar, active pack set, syntax generation (when a
current syntax parse exists), and semantic publication version all match the
current registry/configuration. Zero project files is `complete`.

File `state` values are `current`, `stale`, `unindexed`, `pending`, or
`failed`. `freshness` is `current` for current files and `stale` otherwise.
Partial/recovered syntax errors are not failures by themselves (Tree-sitter
recovery is a complete parse observation), but node/depth-limit partial
projections and partial extractions are reported as `failed`/stale evidence and
never complete. Any partial snapshot cannot satisfy a strict current query or
VERIFY policy that requires `freshness:current` / coherent project evidence.

## Refresh and invalidation

```prolog
project_kb_refresh(+Registry, +Project, +Scope, -Outcome).
project_kb_invalidate(+Registry, +Project, +Scope, -Outcome).
```

Scopes are closed:

```text
file(File)
file_edit(File, Edit)
changed_range(File, StartByte, EndByte)
pack(Language, Purpose)
grammar(Language)
project
```

`file_edit/2` uses the same closed edit dict as `rlm_tree_sitter:ts_tree_edit/3`
(`start_byte`, `old_end_byte`, `new_end_byte`, `start_point`, `old_end_point`,
`new_end_point`). `changed_range/3` validates non-negative ordered byte
offsets.

`project_kb_invalidate/4` returns:

```prolog
ok(project_kb_invalidation{scope, effective_scope, invalidated, reason})
```

Invalidation is synchronous and conservative: it marks current parse,
extraction, and (transitively) semantic knowledge stale, fences pending
admissions, updates the durable query journal with stale extractions, and
returns the sorted invalidated file list. It never deletes historical
observations.

`project_kb_refresh/4` reindexes the selected scope using the existing layer
execution paths (`project_syntax_materialize/5`, `project_query_extract/6`,
`project_semantic_normalize/5`) and atomic publications. Source bytes come
from the process-local cached source when its content hash matches the
registered file hash; callers supply changed source explicitly through
`project_source_file_update/4`'s `source` staging key or through the lower
layer extract/materialize APIs. On complete success:

```prolog
ok(project_kb_refresh{scope, refreshed, snapshot})
```

For `file_edit`, `changed_range`, `pack`, and `grammar` scopes, `refreshed` is
wrapped as `refreshed_by(EffectiveScope, Files)`. If any selected file fails
source resolution or reindex, the result is:

```prolog
error(project_snapshot_error{
        kind:refresh_failed, operation:refresh, scope, refreshed, failed,
        snapshot, ...
      })
```

The failure is durably represented as closed snapshot state
(`failed(Files)` plus per-file `reason`) and remains visible until a
successful refresh (or a matching source-generation repair) clears it. A
failed refresh does not leave the previous generation current.

## Invalidation scope policy

The runtime never claims semantic locality from changed ranges alone. It
always invalidates at least the whole edited file. Language adapters may
request broader or narrower policy through:

```prolog
project_language_invalidation_register(+Language, +Scope, -Outcome).
project_language_invalidation_scope(+Language, -Scope).
```

Declared scopes are `range_local`, `containing_declaration`, `whole_file`, and
`project_resolution`; the default is `whole_file`. Language-adapter
invalidation scope declarations are conservative hints only: current
syntax/semantic workers do not implement selective range-local or
declaration-local observation reuse, so `range_local` and
`containing_declaration` are currently **always** conservatively escalated to
`whole_file` and never narrow invalidation below whole-file scope.
`project_language_invalidation_scope/2` reports the declared hint, while
`effective_scope` in the invalidation outcome records the actual scope
applied. Coordinators must not rely on narrower declared scopes as a
correctness shortcut; always expect whole-file stale marking for edited files.
`project_resolution` is honored as a broader project-wide
invalidation/refresh.

Grammar upgrades are handled by invalidating the language on grammar
unregistration/deactivation and by `grammar(Language)` refresh, which
re-extracts cached source bytes under the new grammar identity even when the
source is unchanged. Pack upgrades invalidate dependent extractions and
`pack(Language, Purpose)` refresh re-extracts/re-normalizes with unchanged
source bytes. Normalizer upgrades are explicit via
`project_semantic_set_normalization_version/2`; a `project` refresh recomputes
stale semantic publications under the new version.

## Concurrency and publication linearization

Snapshot publication is linearized per project by a write marker held across
each refresh or invalidation operation. While that marker is active,
`project_kb_snapshot/3` returns `complete` only if the marker is gone; otherwise
it reports all project files as `pending` with `reason:
write_in_progress(Operation)` and coherence
`partial(stale([]), unindexed([]), pending(Files), failed([]))`. It does not
read intermediate layer states during the transition.

Snapshot reads also hold the registry publication mutex for the whole read, and
all state transitions that produce snapshot-visible facts acquire that same
mutex: source file updates (invalidation and atomic record replacement),
syntax/query/semantic publications, and snapshot marker/failure updates.
Readers therefore observe a single committed state across all layers and never
observe a transiently missing file record or two files from different update
generations presented as one complete snapshot. Layer-level publications remain
atomic and fenced independently, so an in-flight layer operation from an older
generation cannot republish itself as current.

## Evidence adapter

The canonical VERIFY adapter emits the existing `project_kb/2` source shape
and observer fields:

```prolog
project_kb_evidence_source(+Registry, +Project, -Outcome).
% ok(project_kb(Snapshot, Facts))

project_kb_observer_fields(+Registry, +Project, -Outcome).
% ok(project_kb_evidence{
%      source_class: project_kb,
%      trust_class: observed,
%      provenance: project_kb_provenance{provider, version, project,
%                                        revision, source_digest,
%                                        normalization_version},
%      snapshot, freshness, coherence, state_ref, evidence_refs})

project_kb_evidence_payload(+Registry, +Project, +Status, +Value, -Outcome).
% adds status and value to the observer fields
```

`state_ref` is `project_state(Project, Snapshot.revision)`. `freshness` is
`current` only for a complete snapshot and `stale` otherwise. For evidence
policy compatibility the observer `coherence` field is the atom `project` for
complete snapshots and `partial` otherwise; the full structured coherence term
is carried in `snapshot.coherence`. `evidence_refs` are the sorted closed facts
from current files:

```text
definition(File, Name, Kind, StartByte, EndByte)
reference(File, Name, StartByte, EndByte)
call(File, Callee, StartByte, EndByte)
import(File, Target, Alias, StartByte, EndByte)
export(File, Name, StartByte, EndByte)
```

Strict VERIFY policies (`source_classes:[project_kb]`,
`trust_classes:[observed]`, `freshness:current`, `coherence:project`) accept a
complete snapshot and reject stale/partial/failed snapshots through the normal
evidence-policy gate. Observers bind trusted `Registry`/`Project` context and
call `project_kb_evidence_payload/5`; model output cannot supply either.

## Durability and restart

The snapshot itself is not persisted as a duplicate source of truth; it is
recomputed from the source registry plus the query and semantic journals. A
fresh process that re-registers the same project/file/grammar/pack
configuration hydrates the journals on first status/read and reproduces the
same revision and coherent file state when the journals remain current. A
superseded or invalidated extraction was journaled stale by the query layer
and therefore cannot resurrect as current after restart. Native Tree-sitter
trees and queries are never retained by snapshot state; only normalized,
closed Prolog provenance and facts remain.

## Non-goals

- No filesystem watcher or UI; callers supply changed source explicitly.
- No persistence of native Tree-sitter trees across process restart.
- No promise that semantic extraction is range-local; full-file fallback is
  the documented safe policy.
