:- module(rlm_project_snapshot,
          [ rlm_project_snapshot_ready/0,
            project_kb_snapshot/3,
            project_kb_refresh/4,
            project_kb_invalidate/4,
            project_kb_evidence_source/3,
            project_kb_observer_fields/3,
            project_kb_evidence_payload/5,
            project_snapshot_registry_clear/1
          ]).

/** <module> Coherent project-KB snapshot, refresh, and invalidation (#99)

This module publishes the canonical coherent project snapshot consumed by
the project-KB expert, codemode bridge, and VERIFY evidence adapter.  It adds
no second parser or source index: file source identities come from
rlm_project_source, syntax generations from rlm_project_syntax, query
extractions from rlm_project_query, and semantic observations from
rlm_project_semantic.

Coherence is closed:

```text
complete
partial(stale(Files), unindexed(Files), pending(Files), failed(Files))
```

A partial snapshot is never reported as complete evidence.  Refresh stages
each layer under its existing atomic publication rules and only reports
complete coherence after every required layer matches the current file hash,
generation, active grammar, active query packs, and normalization version.

Invalidation scopes are deliberately closed and conservative:

```text
file(File)
file_edit(File, Edit)
changed_range(File, StartByte, EndByte)
pack(Language, Purpose)
grammar(Language)
project
```

No native Tree-sitter object is retained by snapshot state.  Historical
observations remain in the lower-layer journals; snapshot failures are
closed Prolog data only and are cleared by a successful refresh.

Language-adapter invalidation scope declarations are conservative hints
only: `range_local` and `containing_declaration` are currently always
escalated to `whole_file` by effective_invalidation_scope/3 and never
narrow invalidation below whole-file scope.  Coordinators must not rely on
narrower declared scopes as a correctness shortcut.
*/

:- use_module(library(crypto)).
:- use_module(library(lists)).
:- use_module(library(option)).
:- use_module(rlm_project_source).
:- use_module(rlm_project_syntax).
:- use_module(rlm_project_query).
:- use_module(rlm_project_semantic).
:- use_module(rlm_project_semantic_pack).

:- dynamic snapshot_failure/6.
:- dynamic snapshot_write_in_progress/3.

rlm_project_snapshot_ready.

/* Public snapshot ------------------------------------------------------ */

project_kb_snapshot(Registry, Project, Outcome) :-
    catch(project_kb_snapshot_(Registry, Project, Outcome),
          Exception,
          snapshot_exception(snapshot, Exception, Outcome)).

project_kb_snapshot_(Registry, Project, Outcome) :-
    with_mutex(rlm_project_source_registry,
               project_kb_snapshot_locked(Registry, Project, Outcome)).

project_kb_snapshot_locked(Registry, Project, Outcome) :-
    registry_id(Registry, _),
    require_project(Registry, Project),
    findall(File, project_source_project_file(Registry, Project, File), Files0),
    sort(Files0, Files),
    source_digest(Registry, Files, SourceDigest),
    parser_set(Registry, Files, ParserSet),
    grammar_set(Registry, Files, GrammarSet),
    pack_versions(Registry, Files, PackVersions),
    project_semantic_normalization_version(NormalizationVersion),
    (   snapshot_write_in_progress(Registry, Project, Operation)
    ->  pending_snapshot_entries(Registry,
                                 Project,
                                 Files,
                                 Operation,
                                 NormalizationVersion,
                                 Entries),
        Stale = [],
        Unindexed = [],
        Pending = Files,
        Failed = []
    ;   file_entries(Registry,
                     Project,
                     Files,
                     Entries,
                     Stale,
                     Unindexed,
                     Pending,
                     Failed)
    ),
    coherence_value(Stale,
                    Unindexed,
                    Pending,
                    Failed,
                    Coherence),
    revision_digest(Project,
                    SourceDigest,
                    ParserSet,
                    GrammarSet,
                    PackVersions,
                    NormalizationVersion,
                    Coherence,
                    Entries,
                    Revision),
    get_time(CreatedAt),
    Snapshot = project_snapshot{project:Project,
                                revision:Revision,
                                source_digest:SourceDigest,
                                parser_set:ParserSet,
                                grammar_set:GrammarSet,
                                pack_versions:PackVersions,
                                normalization_version:NormalizationVersion,
                                coherence:Coherence,
                                files:Entries,
                                created_at:CreatedAt},
    Outcome = ok(Snapshot).

/* Public refresh / invalidation --------------------------------------- */

project_kb_refresh(Registry, Project, Scope0, Outcome) :-
    catch(project_kb_refresh_(Registry, Project, Scope0, Outcome),
          Exception,
          snapshot_exception(refresh, Exception, Outcome)).

project_kb_refresh_(Registry, Project, Scope0, Outcome) :-
    registry_id(Registry, _),
    require_project(Registry, Project),
    normalize_scope(Registry, Project, Scope0, Scope),
    with_mutex(rlm_project_snapshot_write,
               setup_call_cleanup(
                   begin_snapshot_write(Registry, Project, refresh(Scope)),
                   refresh_scope(Registry, Project, Scope, Result),
                   end_snapshot_write(Registry, Project, refresh(Scope)))),
    finish_refresh_outcome(Registry, Project, Scope, Result, Outcome).

finish_refresh_outcome(Registry, Project, Scope, ok(Refreshed), Outcome) :-
    !,
    project_kb_snapshot(Registry, Project, ok(Snapshot)),
    Outcome = ok(project_kb_refresh{scope:Scope,
                                    refreshed:Refreshed,
                                    snapshot:Snapshot}).
finish_refresh_outcome(Registry, Project, Scope, failed(Refreshed, Failures),
                       Outcome) :-
    project_kb_snapshot(Registry, Project, SnapshotOutcome),
    (   SnapshotOutcome = ok(Snapshot)
    ->  true
    ;   SnapshotOutcome = error(_),
        Snapshot = none
    ),
    Outcome = error(project_snapshot_error{
                        kind:refresh_failed,
                        operation:refresh,
                        scope:Scope,
                        refreshed:Refreshed,
                        failed:Failures,
                        snapshot:Snapshot,
                        message:"project KB refresh failed for one or more files"
                    }).

refresh_scope(Registry, Project, Scope, Result) :-
    (   Scope == project
    ->  project_files(Registry, Project, Files),
        refresh_project_files(Registry,
                              Project,
                              Files,
                              false,
                              Refreshed,
                              Failures)
    ;   Scope = file(File)
    ->  refresh_project_files(Registry,
                              Project,
                              [File],
                              true,
                              Refreshed,
                              Failures)
    ;   Scope = file_edit(File, Edit)
    ->  resolve_file_edit_scope(Registry, File, Edit, Effective),
        select_scope_files(Registry,
                           Project,
                           Effective,
                           Scope,
                           Files,
                           EffectiveScope),
        refresh_project_files(Registry,
                              Project,
                              Files,
                              true,
                              Refreshed0,
                              Failures),
        Refreshed = refreshed_by(EffectiveScope, Refreshed0)
    ;   Scope = changed_range(File, StartByte, EndByte)
    ->  resolve_changed_range_scope(Registry,
                                    File,
                                    StartByte,
                                    EndByte,
                                    Effective),
        select_scope_files(Registry,
                           Project,
                           Effective,
                           Scope,
                           Files,
                           EffectiveScope),
        refresh_project_files(Registry,
                              Project,
                              Files,
                              true,
                              Refreshed0,
                              Failures),
        Refreshed = refreshed_by(EffectiveScope, Refreshed0)
    ;   Scope = pack(Language, Purpose)
    ->  pack_scope_files(Registry, Project, Language, Purpose, Files),
        invalidate_file_set(Registry,
                            Files,
                            pack_changed(Language, Purpose)),
        refresh_project_files(Registry,
                              Project,
                              Files,
                              true,
                              Refreshed0,
                              Failures),
        Refreshed = refreshed_by(pack(Language, Purpose), Refreshed0)
    ;   Scope = grammar(Language)
    ->  grammar_scope_files(Registry, Project, Language, Files),
        invalidate_file_set(Registry,
                            Files,
                            grammar_changed(Language)),
        refresh_project_files(Registry,
                              Project,
                              Files,
                              true,
                              Refreshed0,
                              Failures),
        Refreshed = refreshed_by(grammar(Language), Refreshed0)
    ;   throw(snapshot_fault(invalid_scope(Scope)))
    ),
    (   Failures == []
    ->  Result = ok(Refreshed)
    ;   Result = failed(Refreshed, Failures)
    ).

refresh_project_files(_, _, [], _, [], []).
refresh_project_files(Registry, Project, [File|Files], Force,
                      Refreshed, Failures) :-
    refresh_project_files(Registry,
                          Project,
                          Files,
                          Force,
                          RestRefreshed,
                          RestFailures),
    refresh_one_file(Registry, Project, File, Force, Refreshed0, Failures0),
    append(Refreshed0, RestRefreshed, Refreshed),
    append(Failures0, RestFailures, Failures).

refresh_one_file(Registry, Project, File, Force, Refreshed, Failures) :-
    project_source_file(Registry, File, FileRecord),
    (   Force == false,
        snapshot_file_current(Registry, Project, File)
    ->  Refreshed = [],
        Failures = []
    ;   find_refresh_source(Registry, File, FileRecord, Source),
        (   Source == none
        ->  (   snapshot_file_current(Registry, Project, File)
            ->  Refreshed = [],
                Failures = []
            ;   Reason = source_unavailable(FileRecord.generation),
                record_snapshot_failure(Registry,
                                        Project,
                                        File,
                                        FileRecord,
                                        Reason),
                Refreshed = [],
                Failures = [project_kb_file_failure{file:File,
                                                    project:Project,
                                                    reason:Reason}]
            )
        ;   invalidate_file_layers(Registry,
                                    File,
                                    refresh_started),
            catch(refresh_file_pipeline(Registry, File, Source),
                  Exception,
                  refresh_pipeline_failure(Registry,
                                           Project,
                                           File,
                                           Exception,
                                           Refreshed,
                                           Failures)),
            (   var(Refreshed)
            ->  clear_snapshot_failure(Registry, Project, File),
                Refreshed = [File],
                Failures = []
            ;   true
            )
        )
    ).

refresh_pipeline_failure(Registry, Project, File, Exception,
                         Refreshed, Failures) :-
    project_source_file(Registry, File, FileRecord),
    refresh_failure_reason(Exception, Reason),
    record_snapshot_failure(Registry,
                            Project,
                            File,
                            FileRecord,
                            Reason),
    Refreshed = [],
    Failures = [project_kb_file_failure{file:File,
                                        project:Project,
                                        reason:Reason}].

refresh_failure_reason(snapshot_fault(Reason), Reason) :- !.
refresh_failure_reason(error(Formal, _), Formal) :- !.
refresh_failure_reason(Other, exception(Other)).

refresh_file_pipeline(Registry, File, Source) :-
    project_source_file(Registry, File, _FileRecord),
    project_source_file_language(Registry, File, ok(LanguageResolution)),
    require_refresh_language(LanguageResolution),
    Language = LanguageResolution.language,
    parser_for_file(Registry, File, ok(Parser)),
    require_refresh_parser(Parser),
    active_purposes(Registry, Language, Purposes),
    (   Purposes == []
    ->  throw(snapshot_fault(no_active_query_packs(Language)))
    ;   true
    ),
    project_syntax_materialize(Registry,
                               File,
                               Source,
                               [mode(named),
                                include_excluded(true),
                                include_vendor(true),
                                include_generated(true)],
                               SyntaxOutcome),
    require_syntax_refresh_outcome(SyntaxOutcome),
    project_query_extract(Registry,
                          File,
                          Source,
                          Purposes,
                          [kb_root(none)],
                          QueryOutcome),
    require_query_refresh_outcome(QueryOutcome),
    project_semantic_normalize(Registry,
                               File,
                               Source,
                               [kb_root(none)],
                               SemanticOutcome),
    require_semantic_refresh_outcome(SemanticOutcome).

require_refresh_language(Resolution) :-
    memberchk(Resolution.status, [known, explicit_override]),
    Resolution.language \== unknown,
    !.
require_refresh_language(Resolution) :-
    throw(snapshot_fault(language_unresolved(Resolution))).

require_refresh_parser(Parser) :-
    Parser.status == ready,
    Parser.backend == tree_sitter,
    !.
require_refresh_parser(Parser) :-
    throw(snapshot_fault(parser_not_ready(Parser.status,
                                          Parser.backend))).

require_syntax_refresh_outcome(ok(_)) :- !.
require_syntax_refresh_outcome(partial(Summary)) :-
    throw(snapshot_fault(partial_syntax(Summary.reason))).
require_syntax_refresh_outcome(blocked(Error)) :-
    throw(snapshot_fault(syntax_blocked(Error))).
require_syntax_refresh_outcome(error(Error)) :-
    throw(snapshot_fault(syntax_failed(Error))).

require_query_refresh_outcome(ok(_)) :- !.
require_query_refresh_outcome(partial(Summary)) :-
    throw(snapshot_fault(partial_extraction(Summary.reason))).
require_query_refresh_outcome(error(Error)) :-
    throw(snapshot_fault(query_failed(Error))).

require_semantic_refresh_outcome(ok(_)) :- !.
require_semantic_refresh_outcome(error(Error)) :-
    throw(snapshot_fault(semantic_failed(Error))).

active_purposes(Registry, Language, Purposes) :-
    findall(Purpose,
            ( project_query_active_packs(Registry, Language, Pack),
              Pack.language == Language,
              Purpose = Pack.purpose
            ),
            Purposes0),
    sort(Purposes0, Purposes).

find_refresh_source(Registry, File, FileRecord, Source) :-
    project_query_cached_source(Registry, File, CachedOutcome),
    (   CachedOutcome = ok(Cached),
        hash_matches_record(FileRecord.hash, Cached.content_hash)
    ->  Source = Cached.source
    ;   Source = none
    ).

hash_matches_record(unknown, _) :- !.
hash_matches_record(Hash0, ContentHash) :-
    text_atom_lower(Hash0, Hash),
    (   atom_concat('sha256:', Stripped, Hash)
    ->  Expected = Stripped
    ;   Expected = Hash
    ),
    downcase_atom(Expected, ExpectedLower),
    downcase_atom(ContentHash, ContentLower),
    ExpectedLower == ContentLower.

text_atom_lower(Value, Atom) :-
    (   atom(Value)
    ->  downcase_atom(Value, Atom)
    ;   string(Value)
    ->  atom_string(Atom0, Value),
        downcase_atom(Atom0, Atom)
    ;   Atom = Value
    ).

/* Invalidation --------------------------------------------------------- */

project_kb_invalidate(Registry, Project, Scope0, Outcome) :-
    catch(project_kb_invalidate_(Registry, Project, Scope0, Outcome),
          Exception,
          snapshot_exception(invalidate, Exception, Outcome)).

project_kb_invalidate_(Registry, Project, Scope0, Outcome) :-
    registry_id(Registry, _),
    require_project(Registry, Project),
    normalize_scope(Registry, Project, Scope0, Scope),
    with_mutex(rlm_project_snapshot_write,
               setup_call_cleanup(
                   begin_snapshot_write(Registry, Project, invalidate(Scope)),
                   invalidate_scope(Registry, Project, Scope,
                                    EffectiveScope, Invalidated, Reason),
                   end_snapshot_write(Registry, Project,
                                      invalidate(Scope)))),
    Outcome = ok(project_kb_invalidation{scope:Scope,
                                         effective_scope:EffectiveScope,
                                         invalidated:Invalidated,
                                         reason:Reason}).

invalidate_scope(Registry, Project, project, project, Files, project_invalidated) :-
    !,
    project_files(Registry, Project, Files),
    invalidate_file_set(Registry, Files, project_invalidated).
invalidate_scope(Registry, Project, file(File), whole_file, [File], file_invalidated) :-
    !,
    require_project_file(Registry, Project, File),
    invalidate_file_set(Registry, [File], file_invalidated).
invalidate_scope(Registry, Project, file_edit(File, Edit), EffectiveScope,
                 Files, edit_invalidated(EffectiveScope)) :-
    !,
    require_project_file(Registry, Project, File),
    resolve_file_edit_scope(Registry, File, Edit, EffectiveScope),
    select_scope_files(Registry,
                       Project,
                       EffectiveScope,
                       file_edit(File, Edit),
                       Files,
                       _),
    invalidate_file_set(Registry, Files, edit_invalidated(EffectiveScope)).
invalidate_scope(Registry, Project, changed_range(File, StartByte, EndByte),
                 EffectiveScope, Files, range_invalidated(EffectiveScope)) :-
    !,
    require_project_file(Registry, Project, File),
    resolve_changed_range_scope(Registry,
                                File,
                                StartByte,
                                EndByte,
                                EffectiveScope),
    select_scope_files(Registry,
                       Project,
                       EffectiveScope,
                       changed_range(File, StartByte, EndByte),
                       Files,
                       _),
    invalidate_file_set(Registry, Files, range_invalidated(EffectiveScope)).
invalidate_scope(Registry, Project, pack(Language, Purpose),
                 pack(Language, Purpose), Files, pack_invalidated(Language,
                                                                  Purpose)) :-
    !,
    pack_scope_files(Registry, Project, Language, Purpose, Files),
    invalidate_file_set(Registry, Files, pack_changed(Language, Purpose)).
invalidate_scope(Registry, Project, grammar(Language),
                 grammar(Language), Files, grammar_invalidated(Language)) :-
    !,
    grammar_scope_files(Registry, Project, Language, Files),
    invalidate_file_set(Registry, Files, grammar_changed(Language)).

invalidate_file_set(_, [], _).
invalidate_file_set(Registry, [File|Files], Reason) :-
    invalidate_file_layers(Registry, File, Reason),
    invalidate_file_set(Registry, Files, Reason).

invalidate_file_layers(Registry, File, Reason) :-
    project_syntax_invalidate_file(Registry, File, Reason),
    project_query_invalidate_file(Registry, File, Reason).

/* Scopes --------------------------------------------------------------- */

normalize_scope(Registry, Project, Scope0, Scope) :-
    (   Scope0 == project
    ->  Scope = project
    ;   Scope0 = file(File)
    ->  require_project_file(Registry, Project, File),
        Scope = file(File)
    ;   Scope0 = file_edit(File, Edit)
    ->  require_project_file(Registry, Project, File),
        validate_input_edit(Edit),
        Scope = file_edit(File, Edit)
    ;   Scope0 = changed_range(File, StartByte, EndByte)
    ->  require_project_file(Registry, Project, File),
        require_range(StartByte, EndByte),
        Scope = changed_range(File, StartByte, EndByte)
    ;   Scope0 = pack(Language, Purpose)
    ->  require_atom_name(language, Language),
        require_atom_name(purpose, Purpose),
        Scope = pack(Language, Purpose)
    ;   Scope0 = grammar(Language)
    ->  require_atom_name(language, Language),
        Scope = grammar(Language)
    ;   throw(snapshot_fault(invalid_scope(Scope0)))
    ).

resolve_file_edit_scope(Registry, File, Edit, EffectiveScope) :-
    validate_input_edit(Edit),
    language_invalidation_scope(Registry, File, Policy),
    effective_invalidation_scope(Policy, file_edit, EffectiveScope).

resolve_changed_range_scope(Registry, File, StartByte, EndByte, EffectiveScope) :-
    require_range(StartByte, EndByte),
    language_invalidation_scope(Registry, File, Policy),
    effective_invalidation_scope(Policy, changed_range, EffectiveScope).

language_invalidation_scope(Registry, File, Policy) :-
    (   project_source_file_language(Registry, File, ok(Resolution)),
        memberchk(Resolution.status, [known, explicit_override]),
        Resolution.language \== unknown
    ->  project_language_invalidation_scope(Resolution.language, Policy)
    ;   Policy = whole_file
    ).

/* Declared narrower scopes are conservative hints only.  Selective
   range-local/declaration-local reuse is not implemented, so they always
   escalate to whole_file and must not be used as a correctness shortcut. */
effective_invalidation_scope(project_resolution, _, project_resolution) :- !.
effective_invalidation_scope(whole_file, _, whole_file) :- !.
effective_invalidation_scope(Policy, _Event, whole_file) :-
    memberchk(Policy, [range_local, containing_declaration]),
    !.

select_scope_files(Registry, Project, project_resolution, _Scope, Files, project_resolution) :-
    !,
    project_files(Registry, Project, Files).
select_scope_files(_, _, EffectiveScope, Scope, [File], EffectiveScope) :-
    (   Scope = file(File)
    ;   Scope = file_edit(File, _)
    ;   Scope = changed_range(File, _, _)
    ),
    !.

pack_scope_files(Registry, Project, Language, _Purpose, Files) :-
    findall(File,
            ( project_source_project_file(Registry, Project, File),
              file_language_matches(Registry, File, Language),
              file_has_knowledge_history(Registry, File)
            ),
            Files0),
    sort(Files0, Files).

grammar_scope_files(Registry, Project, Language, Files) :-
    findall(File,
            ( project_source_project_file(Registry, Project, File),
              file_language_matches(Registry, File, Language),
              file_has_knowledge_history(Registry, File)
            ),
            Files0),
    sort(Files0, Files).

file_language_matches(Registry, File, Language) :-
    project_source_file_language(Registry, File, ok(Resolution)),
    memberchk(Resolution.status, [known, explicit_override]),
    Resolution.language == Language.

file_has_knowledge_history(Registry, File) :-
    project_syntax_file_status(Registry, File, SyntaxStatus),
    SyntaxStatus \== none,
    !.
file_has_knowledge_history(Registry, File) :-
    project_query_file_status(Registry, File, QueryStatus),
    QueryStatus \== none.

begin_snapshot_write(Registry, Project, Operation) :-
    with_mutex(rlm_project_source_registry,
               ( retractall(snapshot_write_in_progress(Registry,
                                                       Project,
                                                       _)),
                 assertz(snapshot_write_in_progress(Registry,
                                                    Project,
                                                    Operation))
               )).

end_snapshot_write(Registry, Project, Operation) :-
    with_mutex(rlm_project_source_registry,
               retractall(snapshot_write_in_progress(Registry,
                                                    Project,
                                                    Operation))).

pending_snapshot_entries(Registry,
                         Project,
                         Files,
                         Operation,
                         NormalizationVersion,
                         Entries) :-
    findall(Entry,
            ( member(File, Files),
              project_source_file(Registry, File, Record),
              entry_for_state(File,
                              Project,
                              Record,
                              pending,
                              write_in_progress(Operation),
                              none,
                              none,
                              none,
                              NormalizationVersion,
                              Entry)
            ),
            Entries).

/* Snapshot file state -------------------------------------------------- */

snapshot_file_current(Registry, Project, File) :-
    snapshot_file_entry(Registry, Project, File, Entry, Bucket),
    Entry.state == current,
    Bucket == current.

file_entries(Registry, Project, Files, Entries, Stale, Unindexed, Pending, Failed) :-
    maplist(file_entry_row(Registry, Project),
            Files,
            Rows),
    findall(Entry, member(_-Entry-_, Rows), Entries),
    findall(File, member(File-_StaleEntry-stale, Rows), Stale0),
    findall(File, member(File-_UnindexedEntry-unindexed, Rows), Unindexed0),
    findall(File, member(File-_PendingEntry-pending, Rows), Pending0),
    findall(File, member(File-_FailedEntry-failed, Rows), Failed0),
    sort(Stale0, Stale),
    sort(Unindexed0, Unindexed),
    sort(Pending0, Pending),
    sort(Failed0, Failed).

file_entry_row(Registry, Project, File, File-Entry-Bucket) :-
    snapshot_file_entry(Registry, Project, File, Entry, Bucket).

snapshot_file_entry(Registry, Project, File, Entry, Bucket) :-
    project_source_file(Registry, File, Record),
    (   snapshot_failure(Registry,
                         Project,
                         File,
                         Record.hash,
                         Record.generation,
                         FailureReason)
    ->  project_semantic_normalization_version(NormalizationVersion),
        entry_for_state(File,
                        Project,
                        Record,
                        failed,
                        FailureReason,
                        none,
                        none,
                        none,
                        NormalizationVersion,
                        Entry),
        Bucket = failed
    ;   project_syntax_file_status(Registry, File, SyntaxStatus),
        project_query_file_status(Registry, File, QueryStatus),
        project_semantic_file_status(Registry, File, SemanticStatus),
        project_semantic_normalization_version(NormalizationVersion),
        snapshot_file_status(Registry,
                             File,
                             Record,
                             SyntaxStatus,
                             QueryStatus,
                             SemanticStatus,
                             NormalizationVersion,
                             State,
                             Reason,
                             Parse,
                             Extraction,
                             SemanticExtraction,
                             Version),
        entry_for_state(File,
                        Project,
                        Record,
                        State,
                        Reason,
                        Parse,
                        Extraction,
                        SemanticExtraction,
                        Version,
                        Entry),
        Bucket = State
    ).

snapshot_file_status(_, _, _Record, SyntaxStatus, QueryStatus, _SemanticStatus,
                     _NormalizationVersion, pending, pending, none, none, none,
                     none) :-
    (   SyntaxStatus = pending(_)
    ;   QueryStatus == pending
    ),
    !.
snapshot_file_status(Registry, File, Record, SyntaxStatus, QueryStatus,
                     SemanticStatus, NormalizationVersion,
                     State, Reason, Parse, Extraction,
                     SemanticExtraction, Version) :-
    (   QueryStatus = current(Extraction0, ExtractionRecord)
    ->  (   extraction_matches_file(Record, ExtractionRecord),
            parser_current_matches(Registry, File, ExtractionRecord),
            packs_current_matches(Registry, ExtractionRecord),
            syntax_consistent(SyntaxStatus, ExtractionRecord)
        ->  (   ExtractionRecord.status == complete
            ->  semantic_file_state(SemanticStatus,
                                    Extraction0,
                                    NormalizationVersion,
                                    State,
                                    SemanticReason,
                                    SemanticExtraction,
                                    Version),
                (   State == current
                ->  Reason = none
                ;   Reason = SemanticReason
                ),
                Parse = ExtractionRecord.parse,
                Extraction = Extraction0
            ;   State = failed,
                Reason = partial_extraction(ExtractionRecord.reason),
                Parse = ExtractionRecord.parse,
                Extraction = Extraction0,
                SemanticExtraction = none,
                Version = NormalizationVersion
            )
        ;   State = stale,
            Reason = extraction_stale,
            Parse = ExtractionRecord.parse,
            Extraction = none,
            SemanticExtraction = none,
            Version = NormalizationVersion
        )
    ;   QueryStatus == stale
    ->  State = stale,
        Reason = stale_extraction,
        Parse = none,
        Extraction = none,
        SemanticExtraction = none,
        Version = NormalizationVersion
    ;   SemanticStatus = current(_, _)
    ->  State = stale,
        Reason = stale_semantic,
        Parse = none,
        Extraction = none,
        SemanticExtraction = none,
        Version = NormalizationVersion
    ;   SemanticStatus = stale(_)
    ->  State = stale,
        Reason = stale_semantic,
        Parse = none,
        Extraction = none,
        SemanticExtraction = none,
        Version = NormalizationVersion
    ;   SyntaxStatus = current(_, _)
    ->  State = unindexed,
        Reason = no_query_extraction,
        Parse = none,
        Extraction = none,
        SemanticExtraction = none,
        Version = NormalizationVersion
    ;   SyntaxStatus = stale(_)
    ->  State = stale,
        Reason = stale_syntax,
        Parse = none,
        Extraction = none,
        SemanticExtraction = none,
        Version = NormalizationVersion
    ;   State = unindexed,
        Reason = unindexed,
        Parse = none,
        Extraction = none,
        SemanticExtraction = none,
        Version = NormalizationVersion
    ).

semantic_file_state(current(SemanticExtraction, Version),
                    Extraction,
                    NormalizationVersion,
                    current,
                    none,
                    SemanticExtraction,
                    Version) :-
    SemanticExtraction == Extraction,
    Version == NormalizationVersion,
    !.
semantic_file_state(current(SemanticExtraction, Version),
                    Extraction,
                    _NormalizationVersion,
                    stale,
                    semantic_generation_mismatch(Extraction,
                                                 SemanticExtraction,
                                                 Version),
                    none,
                    Version) :-
    !.
semantic_file_state(stale(SemanticExtraction),
                    _Extraction,
                    NormalizationVersion,
                    stale,
                    stale_semantic(SemanticExtraction),
                    none,
                    NormalizationVersion) :-
    !.
semantic_file_state(none,
                    _Extraction,
                    NormalizationVersion,
                    unindexed,
                    no_semantic_knowledge,
                    none,
                    NormalizationVersion) :-
    !.

extraction_matches_file(Record, ExtractionRecord) :-
    ExtractionRecord.currentness == current,
    ExtractionRecord.file_generation =:= Record.generation,
    (   Record.hash == unknown
    ->  true
    ;   same_file_hash(Record.hash, ExtractionRecord.file_hash)
    ).

same_file_hash(Left, Right) :-
    text_atom_lower(Left, LeftAtom),
    text_atom_lower(Right, RightAtom),
    LeftAtom == RightAtom.

parser_current_matches(Registry, File, ExtractionRecord) :-
    parser_for_file(Registry, File, ok(Parser)),
    Parser.status == ready,
    Parser.backend == tree_sitter,
    get_dict(grammar_ref, Parser, GrammarRef),
    GrammarRef == ExtractionRecord.grammar_ref.

packs_current_matches(Registry, ExtractionRecord) :-
    ExtractionRecord.currentness == current,
    record_pack_pairs(ExtractionRecord, RecordPairs),
    Language = ExtractionRecord.language,
    findall(Identity-Sha256,
            ( project_query_active_packs(Registry, Language, Pack),
              Pack.language == Language,
              Identity = Pack.identity,
              Sha256 = Pack.sha256
            ),
            ActivePairs0),
    sort(ActivePairs0, ActivePairs),
    sort(RecordPairs, SortedRecordPairs),
    ActivePairs \== [],
    ActivePairs == SortedRecordPairs.

record_pack_pairs(Record, Pairs) :-
    Identities = Record.pack_identities,
    Hashes = Record.pack_sha256s,
    length(Identities, Count),
    length(Hashes, Count),
    pack_pairs_(Identities, Hashes, Pairs).

pack_pairs_([], [], []).
pack_pairs_([Identity|Identities], [Hash|Hashes], [Identity-Hash|Pairs]) :-
    pack_pairs_(Identities, Hashes, Pairs).

syntax_consistent(SyntaxStatus, ExtractionRecord) :-
    (   SyntaxStatus = current(_, SyntaxRecord)
    ->  SyntaxRecord.content_hash == ExtractionRecord.content_hash,
        SyntaxRecord.status == complete
    ;   true
    ).

entry_for_state(File,
                Project,
                Record,
                State,
                Reason,
                Parse,
                Extraction,
                SemanticExtraction,
                Version,
                project_snapshot_file{file:File,
                                      project:Project,
                                      path:Record.path,
                                      hash:Record.hash,
                                      generation:Record.generation,
                                      state:State,
                                      freshness:Freshness,
                                      parse:Parse,
                                      extraction:Extraction,
                                      semantic_extraction:SemanticExtraction,
                                      normalization_version:Version,
                                      reason:Reason}) :-
    (   State == current
    ->  Freshness = current
    ;   Freshness = stale
    ).

/* Digests and metadata -------------------------------------------------- */

source_digest(Registry, Files, Digest) :-
    findall(Row,
            ( member(File, Files),
              project_source_file(Registry, File, Record),
              file_source_row(File, Record, Row)
            ),
            Rows),
    canonical_digest(file_source_digest(Rows), Digest).

file_source_row(File, Record,
                file_source(File,
                            Path,
                            Hash,
                            Generation,
                            Excluded,
                            Vendor,
                            Generated,
                            Shebang,
                            Regions)) :-
    Path = Record.path,
    Hash = Record.hash,
    Generation = Record.generation,
    Excluded = Record.excluded,
    Vendor = Record.vendor,
    Generated = Record.generated,
    Shebang = Record.shebang,
    Regions = Record.embedded_regions.

parser_set(Registry, Files, ParserSet) :-
    findall(parser_config(Language, Backend, Status, GrammarRef),
            ( member(File, Files),
              project_source_file_language(Registry, File, ok(Resolution)),
              parser_for_file(Registry, File, ok(Parser)),
              Language = Resolution.language,
              Backend = Parser.backend,
              Status = Parser.status,
              (   get_dict(grammar_ref, Parser, Ref)
              ->  GrammarRef = Ref
              ;   GrammarRef = none
              )
            ),
            Rows0),
    sort(Rows0, ParserSet).

grammar_set(Registry, Files, GrammarSet) :-
    project_languages(Registry, Files, Languages),
    findall(Row,
            ( member(Language, Languages),
              ts_grammar(Registry, Language, Grammar),
              grammar_config_row(Language, Grammar, Row)
            ),
            Rows0),
    sort(Rows0, GrammarSet).

grammar_config_row(Language, Grammar,
                   grammar_config(Language,
                                  Ref,
                                  Identity,
                                  Version,
                                  Abi,
                                  State)) :-
    Ref = Grammar.ref,
    Identity = Grammar.identity,
    Version = Grammar.version,
    Abi = Grammar.abi,
    State = Grammar.state.

pack_versions(Registry, Files, PackVersions) :-
    project_languages(Registry, Files, Languages),
    findall(Row,
            ( member(Language, Languages),
              project_query_active_packs(Registry, Language, Pack),
              Pack.language == Language,
              pack_version_row(Pack, Row)
            ),
            Rows0),
    sort(Rows0, PackVersions).

pack_version_row(Pack,
                 pack_version(Language,
                              Purpose,
                              Identity,
                              Sha256,
                              Version)) :-
    Language = Pack.language,
    Purpose = Pack.purpose,
    Identity = Pack.identity,
    Sha256 = Pack.sha256,
    Version = Pack.version.

project_languages(Registry, Files, Languages) :-
    findall(Language,
            ( member(File, Files),
              project_source_file_language(Registry, File, ok(Resolution)),
              Language = Resolution.language
            ),
            Languages0),
    sort(Languages0, Languages).

coherence_value([], [], [], [], complete) :- !.
coherence_value(Stale, Unindexed, Pending, Failed,
                partial(stale(Stale),
                        unindexed(Unindexed),
                        pending(Pending),
                        failed(Failed))).

revision_digest(Project,
                SourceDigest,
                ParserSet,
                GrammarSet,
                PackVersions,
                NormalizationVersion,
                Coherence,
                Entries,
                Revision) :-
    findall(Row,
            ( member(Entry, Entries),
              file_revision_row(Entry, Row)
            ),
            FileRevisions),
    canonical_digest(snapshot_revision(Project,
                                       SourceDigest,
                                       ParserSet,
                                       GrammarSet,
                                       PackVersions,
                                       NormalizationVersion,
                                       Coherence,
                                       FileRevisions),
                     Revision).

file_revision_row(Entry,
                  file_revision(File,
                                Path,
                                Hash,
                                Generation,
                                State,
                                Parse,
                                Extraction,
                                SemanticExtraction,
                                NormalizationVersion,
                                Reason)) :-
    File = Entry.file,
    Path = Entry.path,
    Hash = Entry.hash,
    Generation = Entry.generation,
    State = Entry.state,
    Parse = Entry.parse,
    Extraction = Entry.extraction,
    SemanticExtraction = Entry.semantic_extraction,
    NormalizationVersion = Entry.normalization_version,
    Reason = Entry.reason.

canonical_digest(Term, Digest) :-
    with_output_to(string(Text), write_canonical(Term)),
    crypto_data_hash(Text, Digest, [algorithm(sha256), encoding(utf8)]).

/* Evidence adapter ------------------------------------------------------ */

project_kb_evidence_source(Registry, Project, Outcome) :-
    catch(project_kb_evidence_source_(Registry, Project, Outcome),
          Exception,
          snapshot_exception(evidence_source, Exception, Outcome)).

project_kb_evidence_source_(Registry, Project, Outcome) :-
    snapshot_and_facts(Registry, Project, Snapshot, Facts),
    Outcome = ok(project_kb(Snapshot, Facts)).

snapshot_and_facts(Registry, Project, Snapshot, Facts) :-
    project_kb_snapshot(Registry, Project, SnapshotOutcome),
    (   SnapshotOutcome = ok(Snapshot)
    ->  current_snapshot_files(Snapshot, CurrentFiles),
        findall(Fact,
                ( member(Entry, CurrentFiles),
                  get_dict(file, Entry, File),
                  project_kb_file_fact(Registry, File, Fact)
                ),
                Facts0),
        sort(Facts0, Facts)
    ;   SnapshotOutcome = error(Error),
        throw(snapshot_fault(snapshot_failed(Error)))
    ).

current_snapshot_files(Snapshot, Files) :-
    get_dict(files, Snapshot, AllFiles),
    findall(Entry,
            ( member(Entry, AllFiles),
              get_dict(state, Entry, current)
            ),
            Files).

project_kb_file_fact(Registry, File, definition(File, Name, Kind, Start, End)) :-
    project_semantic_definitions(Registry, File, none, Definition),
    Name = Definition.name,
    Kind = Definition.kind,
    Start = Definition.start_byte,
    End = Definition.end_byte.
project_kb_file_fact(Registry, File, reference(File, Name, Start, End)) :-
    project_semantic_references(Registry, File, none, Reference),
    Name = Reference.name,
    Start = Reference.start_byte,
    End = Reference.end_byte.
project_kb_file_fact(Registry, File, call(File, Callee, Start, End)) :-
    project_semantic_calls(Registry, File, none, Call),
    Callee = Call.callee,
    Start = Call.start_byte,
    End = Call.end_byte.
project_kb_file_fact(Registry, File, import(File, Target, Alias, Start, End)) :-
    project_semantic_imports(Registry, File, none, Import),
    Target = Import.target,
    Alias = Import.alias,
    Start = Import.start_byte,
    End = Import.end_byte.
project_kb_file_fact(Registry, File, export(File, Name, Start, End)) :-
    project_semantic_exports(Registry, File, none, Export),
    Name = Export.name,
    Start = Export.start_byte,
    End = Export.end_byte.

project_kb_observer_fields(Registry, Project, Outcome) :-
    catch(project_kb_observer_fields_(Registry, Project, Outcome),
          Exception,
          snapshot_exception(evidence_fields, Exception, Outcome)).

project_kb_observer_fields_(Registry, Project, Outcome) :-
    snapshot_and_facts(Registry, Project, Snapshot, Facts),
    (   Snapshot.coherence == complete
    ->  Freshness = current,
        EvidenceCoherence = project
    ;   Freshness = stale,
        EvidenceCoherence = partial
    ),
    Fields = project_kb_evidence{
                 source_class:project_kb,
                 trust_class:observed,
                 provenance:project_kb_provenance{
                                 provider:rlm_project_snapshot,
                                 version:1,
                                 project:Project,
                                 revision:Snapshot.revision,
                                 source_digest:Snapshot.source_digest,
                                 normalization_version:
                                     Snapshot.normalization_version
                             },
                 snapshot:Snapshot,
                 freshness:Freshness,
                 coherence:EvidenceCoherence,
                 state_ref:project_state(Project, Snapshot.revision),
                 evidence_refs:Facts
             },
    Outcome = ok(Fields).

project_kb_evidence_payload(Registry, Project, Status, Value, Outcome) :-
    catch(project_kb_evidence_payload_(Registry,
                                       Project,
                                       Status,
                                       Value,
                                       Outcome),
          Exception,
          snapshot_exception(evidence_payload, Exception, Outcome)).

project_kb_evidence_payload_(Registry, Project, Status, Value, Outcome) :-
    project_kb_observer_fields(Registry, Project, ok(Fields)),
    Payload = Fields.put(_{status:Status, value:Value}),
    Outcome = ok(Payload).

/* Snapshot failure state ----------------------------------------------- */

record_snapshot_failure(Registry, Project, File, FileRecord, Reason) :-
    with_mutex(rlm_project_source_registry,
               ( retractall(snapshot_failure(Registry,
                                             Project,
                                             File,
                                             _,
                                             _,
                                             _)),
                 assertz(snapshot_failure(Registry,
                                          Project,
                                          File,
                                          FileRecord.hash,
                                          FileRecord.generation,
                                          Reason))
               )).

clear_snapshot_failure(Registry, Project, File) :-
    with_mutex(rlm_project_source_registry,
               retractall(snapshot_failure(Registry,
                                           Project,
                                           File,
                                           _,
                                           _,
                                           _))).

project_snapshot_registry_clear(Registry) :-
    with_mutex(rlm_project_snapshot_write,
               with_mutex(rlm_project_source_registry,
                          ( retractall(snapshot_failure(Registry,
                                                        _,
                                                        _,
                                                        _,
                                                        _,
                                                        _)),
                            retractall(snapshot_write_in_progress(Registry,
                                                                  _,
                                                                  _))
                          ))).

/* Validation and helpers ----------------------------------------------- */

validate_input_edit(Edit) :-
    (   is_dict(Edit)
    ->  true
    ;   throw(snapshot_fault(invalid_edit(Edit)))
    ),
    dict_keys(Edit, Keys),
    sort(Keys, Sorted),
    EditKeys = [start_byte,
                old_end_byte,
                new_end_byte,
                start_point,
                old_end_point,
                new_end_point],
    sort(EditKeys, SortedKeys),
    (   Sorted == SortedKeys
    ->  true
    ;   throw(snapshot_fault(invalid_edit_keys(Sorted)))
    ),
    require_edit_uint32(Edit.start_byte, start_byte),
    require_edit_uint32(Edit.old_end_byte, old_end_byte),
    require_edit_uint32(Edit.new_end_byte, new_end_byte),
    require_edit_point(Edit.start_point, start_point),
    require_edit_point(Edit.old_end_point, old_end_point),
    require_edit_point(Edit.new_end_point, new_end_point),
    (   Edit.start_byte =< Edit.old_end_byte,
        Edit.start_byte =< Edit.new_end_byte,
        edit_point_leq(Edit.start_point, Edit.old_end_point),
        edit_point_leq(Edit.start_point, Edit.new_end_point)
    ->  true
    ;   throw(snapshot_fault(invalid_edit_range(Edit)))
    ).

require_edit_uint32(Value, Name) :-
    (   integer(Value),
        Value >= 0,
        Value =< 4294967295
    ->  true
    ;   throw(snapshot_fault(invalid_edit_uint32(Name, Value)))
    ).

require_edit_point(point(Row, Column), _Name) :-
    integer(Row),
    Row >= 0,
    Row =< 4294967295,
    integer(Column),
    Column >= 0,
    Column =< 4294967295,
    !.
require_edit_point(Value, Name) :-
    throw(snapshot_fault(invalid_edit_point(Name, Value))).

edit_point_leq(point(Row0, Column0), point(Row, Column)) :-
    (   Row0 < Row
    ;   Row0 =:= Row,
        Column0 =< Column
    ).

require_range(StartByte, EndByte) :-
    (   integer(StartByte),
        integer(EndByte),
        StartByte >= 0,
        EndByte >= StartByte
    ->  true
    ;   throw(snapshot_fault(invalid_changed_range(StartByte, EndByte)))
    ).

require_atom_name(Name, Value) :-
    (   atom(Value),
        Value \== ''
    ->  true
    ;   throw(snapshot_fault(invalid_scope_name(Name, Value)))
    ).

project_files(Registry, Project, Files) :-
    findall(File,
            project_source_project_file(Registry, Project, File),
            Files0),
    sort(Files0, Files).

require_project(Registry, Project) :-
    (   project_source_project(Registry, Project, _)
    ->  true
    ;   throw(snapshot_fault(unknown_project(Project)))
    ).

require_project_file(Registry, Project, File) :-
    (   project_source_project_file(Registry, Project, File)
    ->  true
    ;   throw(snapshot_fault(unknown_file(Project, File)))
    ).

registry_id(Registry, _) :-
    catch(project_source_registry_valid(Registry), _, fail),
    !,
    Registry = project_source_registry(_).
registry_id(Registry, _) :-
    throw(snapshot_fault(invalid_registry(Registry))).

snapshot_exception(Operation,
                   snapshot_fault(Fault),
                   error(Error)) :-
    !,
    fault_kind(Fault, Kind),
    Error = project_snapshot_error{kind:Kind,
                                   operation:Operation,
                                   detail:Fault,
                                   message:"project snapshot operation failed"}.
snapshot_exception(Operation, Exception, error(Error)) :-
    safe_exception(Exception, Safe),
    Error = project_snapshot_error{kind:project_snapshot_exception,
                                   operation:Operation,
                                   exception:Safe,
                                   message:"project snapshot operation raised an exception"}.

fault_kind(Fault, Kind) :-
    compound(Fault),
    !,
    functor(Fault, Kind, _).
fault_kind(Fault, Fault).

safe_exception(error(Formal, _), Formal) :- !.
safe_exception(Exception, Exception).
