:- begin_tests(rlm_project_snapshot).

:- use_module(library(crypto)).
:- use_module(library(filesex)).
:- use_module(library(process)).
:- use_module(library(readutil)).
:- use_module('../prolog/rlm_tree_sitter').
:- use_module('../prolog/rlm_project_source').
:- use_module('../prolog/rlm_project_syntax').
:- use_module('../prolog/rlm_project_query').
:- use_module('../prolog/rlm_project_semantic_pack').
:- use_module('../prolog/rlm_project_semantic').
:- use_module('../prolog/rlm_project_snapshot').
:- use_module('../prolog/rlm_assertion').
:- use_module('../prolog/rlm_spec').
:- use_module('../prolog/rlm_verify').

:- dynamic snapshot_test_directory/1.
:- prolog_load_context(directory, TestDirectory),
   assertz(snapshot_test_directory(TestDirectory)).

:- dynamic adapter_context/2.

/* Fixture ------------------------------------------------------------- */

with_snapshot_registry(Goal) :-
    tmp_file(project_snapshot_root, Root),
    make_directory_path(Root),
    reset_snapshot_test_state,
    setup_call_cleanup(
        ( project_source_registry_create(Registry),
          project_semantic_set_normalization_version(1, ok(_)),
          project_language_invalidation_register(python, whole_file, ok(_))
        ),
        call(Goal, Registry, Root),
        ( project_semantic_set_normalization_version(1, _),
          project_source_registry_destroy(Registry),
          retractall(adapter_context(_, _)),
          catch(delete_directory_and_contents(Root), _, true)
        )
    ).

reset_snapshot_test_state :-
    retractall(adapter_context(_, _)).

fixture_path(Language, Path) :-
    snapshot_test_directory(TestDirectory),
    current_prolog_flag(shared_object_extension, Extension),
    atomic_list_concat([Language, Extension], '.', FileName),
    directory_file_path(TestDirectory,
                        'fixtures/tree-sitter',
                        FixtureDirectory),
    directory_file_path(FixtureDirectory, FileName, Path).

fixture_symbol(python, tree_sitter_python).

activate_python(Registry) :-
    fixture_path(python, Path),
    fixture_symbol(python, Symbol),
    ts_grammar_register(Registry,
                        python,
                        _{identity:snapshot_fixture(python),
                          library:Path,
                          symbol:Symbol,
                          abi:unknown,
                          version:"fixture-v1",
                          provenance:_{origin:snapshot_fixture}},
                        ok(_)),
    ts_grammar_activate(Registry, python, ok(activated(_))).

setup_python_project(Registry, Root, Project, File) :-
    project_source_project_register(Registry,
                                    project(snapshot_fixture),
                                    _{origin:test, project_root:Root},
                                    ok(project(Project))),
    project_source_file_register(Registry,
                                 Project,
                                 _{id:main,
                                   path:"src/example.py",
                                   generation:1,
                                   provenance:_{origin:test}},
                                 ok(File)),
    activate_python(Registry),
    project_semantic_pack_register(Registry, python, ok(_)),
    project_semantic_pack_activate(Registry, python, ok(_)).

register_python_file(Registry, Project, Id, Path, File) :-
    project_source_file_register(Registry,
                                 Project,
                                 _{id:Id,
                                   path:Path,
                                   generation:1,
                                   provenance:_{origin:test}},
                                 ok(File)).

stage_source(Registry, File, Source) :-
    project_source_file_update(Registry,
                               File,
                               _{source:Source},
                               ok(existing(File))).

refresh_snapshot(Registry, Project, Scope, Snapshot) :-
    project_kb_refresh(Registry, Project, Scope, Outcome),
    (   Outcome = ok(Refresh)
    ->  Snapshot = Refresh.snapshot
    ;   throw(refresh_failed(Outcome))
    ).

index_source(Registry, Project, File, Source, Snapshot) :-
    stage_source(Registry, File, Source),
    refresh_snapshot(Registry, Project, file(File), Snapshot).

source_hash(Source, Hash) :-
    crypto_data_hash(Source,
                     Digest,
                     [algorithm(sha256), encoding(utf8)]),
    atom_concat('sha256:', Digest, Hash).

advance_source(Registry, Project, File, Source, Generation, Snapshot) :-
    source_hash(Source, Hash),
    project_source_file_update(Registry,
                               File,
                               _{hash:Hash,
                                 generation:Generation,
                                 source:Source},
                               ok(updated(File))),
    refresh_snapshot(Registry, Project, file(File), Snapshot).

definition_names(Registry, File, Names) :-
    findall(Name,
            ( project_semantic_definitions(Registry, File, none, Definition),
              Name = Definition.name
            ),
            Names0),
    sort(Names0, Names).

call_names(Registry, File, Names) :-
    findall(Name,
            ( project_semantic_calls(Registry, File, none, Call),
              Name = Call.callee
            ),
            Names0),
    sort(Names0, Names).

current_definition_count(Registry, File, Count) :-
    findall(_, project_semantic_definitions(Registry, File, none, _), Rows),
    length(Rows, Count).

/* Evidence adapter assertion fixture ---------------------------------- */

strict_assertion_registry([
    assertion_provider(
        project_definition,
        1,
        plunit_rlm_project_snapshot:validate_project_definition_args,
        plunit_rlm_project_snapshot:evaluate_project_definition,
        plunit_rlm_project_snapshot:observe_project_definition,
        _{ verifier:_{id:project_snapshot_adapter,version:1},
           collector:_{id:project_kb,version:1},
           evidence_policy:_{ required_evidence:true,
                              source_classes:[project_kb],
                              trust_classes:[observed],
                              freshness:current,
                              coherence:project,
                              state_ref:any
                            },
           latency:pure,
           description:"project snapshot evidence adapter fixture"
        }
    )
]).

validate_project_definition_args(Args) :-
    is_dict(Args),
    dict_keys(Args, [name]),
    atom(Args.name).

evaluate_project_definition(Assertion, Observation, Status) :-
    Name = Assertion.args.name,
    (   Observation.value == definition_present(Name, true)
    ->  Status = passed
    ;   Status = failed
    ).

observe_project_definition(Requirement, Sources, _, Raw) :-
    adapter_context(Registry, Project),
    member(project_kb(_Snapshot, Facts), Sources),
    Name = Requirement.assertion.args.name,
    (   memberchk(definition(_, Name, _, _, _), Facts)
    ->  Present = true
    ;   Present = false
    ),
    project_kb_evidence_payload(Registry,
                                Project,
                                passed,
                                definition_present(Name, Present),
                                ok(Raw)).

strict_spec(ProjectId, Spec) :-
    Spec = _{schema_version:1,
             subject:_{project:ProjectId},
             requirements:[
                 _{id:answer_defined,
                   assertion:assertion(project_definition,_{name:answer}),
                   severity:required,
                   provenance:_{source:snapshot_test}
                 }
             ],
             provenance:_{source:snapshot_test}}.

strict_frozen(ProjectId, Registry, Frozen) :-
    strict_assertion_registry(Registry),
    strict_spec(ProjectId, Spec),
    spec_validate(Spec, Registry, ok(Validated)),
    spec_freeze(Validated,
                [series(snapshot_test), version(1)],
                ok(Frozen)).

/* Snapshot tests ------------------------------------------------------- */

test(snapshot_reports_complete_coherent_state_and_closed_fields) :-
    with_snapshot_registry(snapshot_reports_complete_coherent_state_and_closed_fields_).

snapshot_reports_complete_coherent_state_and_closed_fields_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source = "def answer():\n    return helper(1)\n",
    index_source(Registry, Project, File, Source, Snapshot),
    assertion(Snapshot.project == Project),
    assertion(Snapshot.coherence == complete),
    assertion(atom(Snapshot.revision)),
    assertion(atom(Snapshot.source_digest)),
    assertion(is_list(Snapshot.parser_set)),
    assertion(is_list(Snapshot.grammar_set)),
    assertion(is_list(Snapshot.pack_versions)),
    assertion(length(Snapshot.pack_versions, 4)),
    assertion(Snapshot.normalization_version == 1),
    assertion(number(Snapshot.created_at)),
    Snapshot.files = [FileEntry],
    assertion(FileEntry.file == File),
    assertion(FileEntry.state == current),
    assertion(FileEntry.freshness == current),
    assertion(FileEntry.extraction == FileEntry.semantic_extraction),
    assertion(\+ sub_term('$BLOB'(_), Snapshot)),
    project_kb_evidence_source(Registry,
                               Project,
                               ok(project_kb(EvidenceSnapshot, Facts))),
    assertion(EvidenceSnapshot.revision == Snapshot.revision),
    memberchk(definition(File, answer, function, 0, 34), Facts),
    memberchk(call(File, helper, 25, 34), Facts),
    \+ sub_term('$BLOB'(_), Facts),
    project_kb_observer_fields(Registry, Project, ok(Fields)),
    assertion(Fields.source_class == project_kb),
    assertion(Fields.trust_class == observed),
    assertion(Fields.snapshot.revision == Snapshot.revision),
    assertion(Fields.freshness == current),
    assertion(Fields.coherence == project),
    assertion(Fields.state_ref == project_state(Project, Snapshot.revision)),
    assertion(Fields.provenance.provider == rlm_project_snapshot),
    assertion(Fields.provenance.revision == Snapshot.revision),
    assertion(Fields.evidence_refs == Facts).

test(strict_verify_accepts_complete_and_rejects_partial_snapshot) :-
    with_snapshot_registry(strict_verify_accepts_complete_and_rejects_partial_snapshot_).

strict_verify_accepts_complete_and_rejects_partial_snapshot_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source = "def answer():\n    return helper(1)\n",
    index_source(Registry, Project, File, Source, Snapshot),
    strict_frozen(snapshot_fixture, AssertRegistry, Frozen),
    assertz(adapter_context(Registry, Project)),
    project_kb_evidence_source(Registry,
                               Project,
                               ok(project_kb(EvidenceSnapshot, Facts))),
    spec_observe_execute(Frozen,
                         [project_kb(EvidenceSnapshot, Facts)],
                         AssertRegistry,
                         [],
                         ok(Observations)),
    spec_verify(Frozen, Observations, AssertRegistry, ok(Report)),
    assertion(Report.status == passed),
    Observations = [Observation],
    assertion(Observation.source_class == project_kb),
    assertion(Observation.trust_class == observed),
    assertion(Observation.snapshot.revision == Snapshot.revision),
    assertion(Observation.freshness == current),
    assertion(Observation.coherence == project),
    assertion(Observation.state_ref == project_state(Project, Snapshot.revision)),
    assertion(Observation.provenance.provider == rlm_project_snapshot),
    % Invalidation makes the snapshot partial.  A strict current VERIFY
    % policy must reject it rather than treating partial as complete.
    project_kb_invalidate(Registry, Project, file(File), InvalidateOutcome),
    InvalidateOutcome = ok(Invalidation),
    assertion(Invalidation.invalidated == [File]),
    project_kb_snapshot(Registry, Project, ok(PartialSnapshot)),
    assertion(PartialSnapshot.coherence ==
              partial(stale([File]), unindexed([]), pending([]), failed([]))),
    project_kb_evidence_source(Registry,
                               Project,
                               ok(project_kb(PartialEvidenceSnapshot,
                                             PartialFacts))),
    forall(member(Fact, PartialFacts),
           Fact = definition(File, _, _, _, _)),
    spec_observe_execute(Frozen,
                         [project_kb(PartialEvidenceSnapshot, PartialFacts)],
                         AssertRegistry,
                         [],
                         ok(StaleObservations)),
    spec_verify(Frozen, StaleObservations, AssertRegistry, ok(StaleReport)),
    assertion(StaleReport.status == rejected),
    StaleObservations = [StaleObservation],
    assertion(StaleObservation.freshness == stale),
    assertion(StaleObservation.coherence == partial),
    StaleReport.requirements = [Result],
    assertion(Result.status = stale(policy_rejected(_))),
    % Non-strict evidence still exists, but it is explicitly stale.
    project_kb_observer_fields(Registry, Project, ok(StaleFields)),
    assertion(StaleFields.freshness == stale),
    assertion(StaleFields.coherence == partial).

test(source_update_invalidates_old_snapshot_and_refresh_publishes_new_generation) :-
    with_snapshot_registry(source_update_invalidates_old_snapshot_and_refresh_publishes_new_generation_).

source_update_invalidates_old_snapshot_and_refresh_publishes_new_generation_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source1 = "def answer():\n    return helper(1)\n",
    index_source(Registry, Project, File, Source1, Snapshot1),
    Snapshot1.files = [Entry1],
    Entry1.extraction = query_extraction(File, Extraction1Generation),
    Source2 = "def next():\n    return 1\n",
    advance_source(Registry, Project, File, Source2, 2, Snapshot2),
    assertion(Snapshot2.coherence == complete),
    assertion(Snapshot2.revision \== Snapshot1.revision),
    assertion(Snapshot2.source_digest \== Snapshot1.source_digest),
    Snapshot2.files = [Entry2],
    assertion(Entry2.generation == 2),
    Entry2.extraction = query_extraction(File, Extraction2Generation),
    assertion(Extraction2Generation > Extraction1Generation),
    definition_names(Registry, File, Names),
    assertion(Names == [next]),
    assertion(\+ memberchk(answer, Names)),
    assertion(\+ memberchk(helper, Names)),
    % A stale snapshot value is historical data only; it never satisfies
    % a fresh snapshot read after the source update.
    project_source_file_update(Registry,
                               File,
                               _{hash:"sha256:outdated", generation:3},
                               ok(updated(File))),
    project_kb_snapshot(Registry, Project, ok(InvalidatedSnapshot)),
    assertion(InvalidatedSnapshot.revision \== Snapshot2.revision),
    assertion(InvalidatedSnapshot.coherence ==
              partial(stale([File]), unindexed([]), pending([]), failed([]))),
    InvalidatedSnapshot.files = [InvalidatedEntry],
    assertion(InvalidatedEntry.state == stale),
    assertion(\+ project_query_current_extraction(Registry, File, _)),
    assertion(\+ project_semantic_knowledge_state(Registry, File, current)),
    definition_names(Registry, File, StaleNames),
    assertion(StaleNames == []),
    % Old extraction observations remain historical but not current.
    project_query_extraction_record(Registry,
                                    query_extraction(File, Extraction2Generation),
                                    StaleRecord),
    assertion(StaleRecord.currentness == stale).

test(incremental_source_edits_cover_insertion_deletion_replacement_unicode_error_and_scope) :-
    with_snapshot_registry(incremental_source_edits_cover_insertion_deletion_replacement_unicode_error_and_scope_).

incremental_source_edits_cover_insertion_deletion_replacement_unicode_error_and_scope_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source1 = "def alpha():\n    return 1\n",
    index_source(Registry, Project, File, Source1, Snapshot1),
    definition_names(Registry, File, Names1),
    assertion(Names1 == [alpha]),
    % Insertion.
    Source2 = "def beta():\n    return 2\n\ndef alpha():\n    return 1\n",
    advance_source(Registry, Project, File, Source2, 2, Snapshot2),
    assertion(Snapshot2.coherence == complete),
    assertion(Snapshot2.revision \== Snapshot1.revision),
    definition_names(Registry, File, Names2),
    assertion(Names2 == [alpha, beta]),
    % Deletion.
    Source3 = "def alpha():\n    return 1\n",
    advance_source(Registry, Project, File, Source3, 3, Snapshot3),
    definition_names(Registry, File, Names3),
    assertion(Names3 == [alpha]),
    assertion(Snapshot3.revision \== Snapshot2.revision),
    % Replacement.
    Source4 = "def gamma():\n    return 3\n",
    advance_source(Registry, Project, File, Source4, 4, _Snapshot4),
    definition_names(Registry, File, Names4),
    assertion(Names4 == [gamma]),
    % Unicode source bytes and points.
    Source5 = "# π\ndef delta():\n    return 'β'\n",
    advance_source(Registry, Project, File, Source5, 5, Snapshot5),
    definition_names(Registry, File, Names5),
    assertion(Names5 == [delta]),
    assertion(Snapshot5.coherence == complete),
    project_syntax_current_parse(Registry, File, Parse5),
    project_syntax_node_text(Registry, syntax_node(Parse5, []), [], ok(_)),
    % Syntax-error adjacency: recovered tree is still an explicit complete
    % file generation; the valid definition before the error remains known.
    Source6 = "def omega():\n    return 1\n\ndef broken(:\n",
    advance_source(Registry, Project, File, Source6, 6, Snapshot6),
    assertion(Snapshot6.coherence == complete),
    project_syntax_current_parse(Registry, File, Parse6),
    project_syntax_parse_record(Registry, Parse6, Parse6Record),
    assertion(Parse6Record.tree_status == recovered_with_errors),
    definition_names(Registry, File, Names6),
    assertion(memberchk(omega, Names6)),
    % Repair and scope-changing edit: add a nested function definition.
    Source7 = "def outer():\n    def inner():\n        return 1\n    return inner()\n",
    advance_source(Registry, Project, File, Source7, 7, Snapshot7),
    assertion(Snapshot7.coherence == complete),
    definition_names(Registry, File, Names7),
    assertion(Names7 == [inner, outer]),
    call_names(Registry, File, Calls7),
    assertion(Calls7 == [inner]).

test(failed_reindex_is_explicit_and_cannot_be_complete) :-
    with_snapshot_registry(failed_reindex_is_explicit_and_cannot_be_complete_).

failed_reindex_is_explicit_and_cannot_be_complete_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source1 = "def answer():\n    return 1\n",
    index_source(Registry, Project, File, Source1, Snapshot1),
    assertion(Snapshot1.coherence == complete),
    Source2 = "def replacement():\n    return 2\n",
    source_hash(Source2, Hash2),
    project_source_file_update(Registry,
                               File,
                               _{hash:Hash2, generation:2},
                               ok(updated(File))),
    project_kb_refresh(Registry,
                       Project,
                       file(File),
                       error(RefreshError)),
    assertion(RefreshError.kind == refresh_failed),
    RefreshError.failed = [Failure],
    assertion(Failure.file == File),
    assertion(Failure.reason = source_unavailable(_)),
    project_kb_snapshot(Registry, Project, ok(FailedSnapshot)),
    assertion(FailedSnapshot.coherence ==
              partial(stale([]), unindexed([]), pending([]), failed([File]))),
    FailedSnapshot.files = [FailedEntry],
    assertion(FailedEntry.state == failed),
    assertion(FailedEntry.freshness == stale),
    assertion(FailedEntry.reason \== none),
    assertion(\+ project_query_current_extraction(Registry, File, _)),
    assertion(\+ project_semantic_knowledge_state(Registry, File, current)),
    definition_names(Registry, File, FailedNames),
    assertion(FailedNames == []),
    project_kb_observer_fields(Registry, Project, ok(FailedFields)),
    assertion(FailedFields.freshness == stale),
    assertion(FailedFields.coherence == partial),
    strict_frozen(snapshot_fixture, AssertRegistry, Frozen),
    assertz(adapter_context(Registry, Project)),
    project_kb_evidence_source(Registry,
                               Project,
                               ok(project_kb(EvidenceFailedSnapshot,
                                             FailedFacts))),
    spec_observe_execute(Frozen,
                         [project_kb(EvidenceFailedSnapshot, FailedFacts)],
                         AssertRegistry,
                         [],
                         ok(Observations)),
    spec_verify(Frozen, Observations, AssertRegistry, ok(Report)),
    assertion(Report.status == rejected),
    Report.requirements = [Result],
    assertion(Result.status = stale(policy_rejected(_))),
    % Repair with the matching source clears failure and restores coherence.
    project_source_file_update(Registry,
                               File,
                               _{source:Source2},
                               ok(existing(File))),
    refresh_snapshot(Registry, Project, file(File), RecoveredSnapshot),
    assertion(RecoveredSnapshot.coherence == complete),
    definition_names(Registry, File, RecoveredNames),
    assertion(RecoveredNames == [replacement]).

test(pack_upgrade_forces_reextraction_without_source_change) :-
    with_snapshot_registry(pack_upgrade_forces_reextraction_without_source_change_).

pack_upgrade_forces_reextraction_without_source_change_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source = "def answer():\n    return helper(1)\n",
    index_source(Registry, Project, File, Source, Snapshot1),
    Snapshot1.files = [Entry1],
    Entry1.extraction = query_extraction(File, Extraction1Generation),
    definition_names(Registry, File, [answer]),
    project_query_pack_register(Registry,
                                python,
                                definitions,
                                "(class_definition name: (identifier) @definition.name) @definition.class",
                                _{version:"pack-v2",
                                  provenance:_{origin:snapshot_test}},
                                ok(replaced(_))),
    project_query_pack_activate(Registry,
                                python,
                                definitions,
                                ok(activated(_))),
    project_kb_snapshot(Registry, Project, ok(StaleSnapshot)),
    assertion(StaleSnapshot.coherence ==
              partial(stale([File]), unindexed([]), pending([]), failed([]))),
    definition_names(Registry, File, []),
    project_kb_refresh(Registry,
                       Project,
                       pack(python, definitions),
                       PackRefreshOutcome),
    PackRefreshOutcome = ok(PackRefresh),
    Refreshed = PackRefresh.refreshed,
    Snapshot2 = PackRefresh.snapshot,
    assertion(Refreshed = refreshed_by(pack(python, definitions), [File])),
    assertion(Snapshot2.coherence == complete),
    assertion(Snapshot2.revision \== Snapshot1.revision),
    Snapshot2.files = [Entry2],
    Entry2.extraction = query_extraction(File, Extraction2Generation),
    assertion(Extraction2Generation > Extraction1Generation),
    % The new class-only pack produces zero definitions for this function.
    definition_names(Registry, File, Names2),
    assertion(Names2 == []),
    project_query_current_extraction(Registry, File, CurrentExtraction),
    project_query_extraction_record(Registry, CurrentExtraction, CurrentRecord),
    assertion(memberchk(query_pack(python,
                                   definitions,
                                   _),
                        CurrentRecord.pack_identities)).

test(normalizer_upgrade_forces_recomputation_without_source_change) :-
    with_snapshot_registry(normalizer_upgrade_forces_recomputation_without_source_change_).

normalizer_upgrade_forces_recomputation_without_source_change_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source = "def answer():\n    return helper(1)\n",
    index_source(Registry, Project, File, Source, Snapshot1),
    Snapshot1.files = [Entry1],
    Entry1.extraction = query_extraction(File, Extraction1Generation),
    project_semantic_set_normalization_version(2, ok(_)),
    project_kb_snapshot(Registry, Project, ok(StaleSnapshot)),
    assertion(StaleSnapshot.coherence ==
              partial(stale([File]), unindexed([]), pending([]), failed([]))),
    project_semantic_knowledge_state(Registry, File, stale(_)),
    definition_names(Registry, File, StaleNames),
    assertion(StaleNames == []),
    project_kb_refresh(Registry, Project, project, ProjectRefreshOutcome),
    ProjectRefreshOutcome = ok(ProjectRefresh),
    Refreshed = ProjectRefresh.refreshed,
    Snapshot2 = ProjectRefresh.snapshot,
    assertion(Refreshed = [File]),
    assertion(Snapshot2.coherence == complete),
    assertion(Snapshot2.normalization_version == 2),
    assertion(Snapshot2.revision \== Snapshot1.revision),
    Snapshot2.files = [Entry2],
    assertion(Entry2.normalization_version == 2),
    Entry2.extraction = query_extraction(File, Extraction2Generation),
    assertion(Extraction2Generation > Extraction1Generation),
    project_semantic_definitions(Registry, File, none, Definition),
    assertion(Definition.name == answer),
    assertion(Definition.provenance.extractor == semantic_adapter(python, 2)).

test(grammar_upgrade_forces_reextraction_without_source_change) :-
    with_snapshot_registry(grammar_upgrade_forces_reextraction_without_source_change_).

grammar_upgrade_forces_reextraction_without_source_change_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source = "def answer():\n    return helper(1)\n",
    index_source(Registry, Project, File, Source, Snapshot1),
    project_query_current_extraction(Registry, File, Extraction1),
    project_query_extraction_record(Registry, Extraction1, Record1),
    OldGrammarRef = Record1.grammar_ref,
    ts_grammar_unregister(Registry, python, ok(unregistered(_, _))),
    project_kb_snapshot(Registry, Project, ok(StaleSnapshot)),
    assertion(StaleSnapshot.coherence ==
              partial(stale([File]), unindexed([]), pending([]), failed([]))),
    fixture_path(python, Path),
    ts_grammar_register(Registry,
                        python,
                        _{identity:snapshot_fixture(python),
                          library:Path,
                          symbol:tree_sitter_python,
                          abi:unknown,
                          version:"fixture-v2",
                          provenance:_{origin:snapshot_fixture_v2}},
                        ok(_)),
    ts_grammar_activate(Registry, python, ok(activated(_))),
    project_kb_refresh(Registry, Project, grammar(python), GrammarRefreshOutcome),
    GrammarRefreshOutcome = ok(GrammarRefresh),
    Refreshed = GrammarRefresh.refreshed,
    Snapshot2 = GrammarRefresh.snapshot,
    assertion(Refreshed = refreshed_by(grammar(python), [File])),
    assertion(Snapshot2.coherence == complete),
    assertion(Snapshot2.revision \== Snapshot1.revision),
    project_query_current_extraction(Registry, File, Extraction2),
    project_query_extraction_record(Registry, Extraction2, Record2),
    assertion(Record2.grammar_ref \== OldGrammarRef),
    assertion(memberchk(grammar_config(python, Record2.grammar_ref, _, "fixture-v2", _, active),
                        Snapshot2.grammar_set)),
    definition_names(Registry, File, Names),
    assertion(Names == [answer]).

test(invalidation_scopes_and_language_adapter_widening) :-
    with_snapshot_registry(invalidation_scopes_and_language_adapter_widening_).

invalidation_scopes_and_language_adapter_widening_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, File),
    Source = "def answer():\n    return helper(1)\n",
    index_source(Registry, Project, File, Source, _),
    project_kb_invalidate(Registry,
                          Project,
                          changed_range(File, 0, 1),
                          ok(Invalidation1)),
    assertion(Invalidation1.effective_scope == whole_file),
    assertion(Invalidation1.invalidated == [File]),
    project_kb_snapshot(Registry, Project, ok(StaleSnapshot)),
    assertion(StaleSnapshot.coherence ==
              partial(stale([File]), unindexed([]), pending([]), failed([]))),
    % Narrower adapter scopes are conservative hints only and are always
    % escalated to whole-file invalidation; this runtime never overclaims
    % semantic locality and callers must not rely on them as a shortcut.
    project_language_invalidation_register(python, range_local, ok(_)),
    project_language_invalidation_scope(python, DeclaredRange),
    assertion(DeclaredRange == range_local),
    project_kb_invalidate(Registry,
                          Project,
                          changed_range(File, 0, 1),
                          ok(Invalidation2)),
    assertion(Invalidation2.effective_scope == whole_file),
    project_language_invalidation_register(python,
                                           containing_declaration,
                                           ok(_)),
    project_language_invalidation_scope(python, DeclaredDeclaration),
    assertion(DeclaredDeclaration == containing_declaration),
    project_kb_invalidate(Registry,
                          Project,
                          changed_range(File, 0, 1),
                          ok(InvalidationDeclaration)),
    assertion(InvalidationDeclaration.effective_scope == whole_file),
    % A language adapter can request broader project-resolution invalidation.
    project_language_invalidation_register(python,
                                           project_resolution,
                                           ok(_)),
    project_kb_invalidate(Registry,
                          Project,
                          changed_range(File, 0, 1),
                          ok(Invalidation3)),
    assertion(Invalidation3.effective_scope == project_resolution),
    assertion(Invalidation3.invalidated == [File]),
    Edit = input_edit{start_byte:0,
                      old_end_byte:0,
                      new_end_byte:1,
                      start_point:point(0, 0),
                      old_end_point:point(0, 0),
                      new_end_point:point(0, 1)},
    project_kb_invalidate(Registry,
                          Project,
                          file_edit(File, Edit),
                          ok(Invalidation4)),
    assertion(Invalidation4.effective_scope == project_resolution),
    project_language_invalidation_register(python, whole_file, ok(_)),
    project_kb_invalidate(Registry,
                          Project,
                          file_edit(File, Edit),
                          ok(Invalidation5)),
    assertion(Invalidation5.effective_scope == whole_file),
    project_kb_invalidate(Registry,
                          Project,
                          file_edit(File,
                                    input_edit{start_byte:0,
                                               old_end_byte:0,
                                               new_end_byte:0,
                                               start_point:point(0, 0),
                                               old_end_point:point(0, 0),
                                               new_end_point:point(0, 0),
                                               bogus:true}),
                          error(EditError)),
    assertion(EditError.kind == invalid_edit_keys),
    project_kb_invalidate(Registry,
                          Project,
                          changed_range(File, 5, 2),
                          error(RangeError)),
    assertion(RangeError.kind == invalid_changed_range),
    project_kb_invalidate(Registry,
                          Project,
                          bogus_scope,
                          error(ScopeError)),
    assertion(ScopeError.kind == invalid_scope),
    refresh_snapshot(Registry, Project, project, Recovered),
    assertion(Recovered.coherence == complete).

test(concurrent_reader_never_observes_complete_mixed_generation) :-
    with_snapshot_registry(concurrent_reader_never_observes_complete_mixed_generation_).

concurrent_reader_never_observes_complete_mixed_generation_(Registry, Root) :-
    setup_python_project(Registry, Root, Project, MainFile),
    register_python_file(Registry,
                         Project,
                         util,
                         "src/util.py",
                         UtilFile),
    OldMain = "def old_main():\n    return old_util()\n",
    OldUtil = "def old_util():\n    return 1\n",
    NewMain = "def new_main():\n    return new_util()\n",
    NewUtil = "def new_util():\n    return 2\n",
    source_hash(OldMain, OldMainHash),
    source_hash(OldUtil, OldUtilHash),
    stage_source(Registry, MainFile, OldMain),
    stage_source(Registry, UtilFile, OldUtil),
    refresh_snapshot(Registry, Project, project, InitialSnapshot),
    assertion(InitialSnapshot.coherence == complete),
    source_hash(NewMain, NewMainHash),
    source_hash(NewUtil, NewUtilHash),
    message_queue_create(CommandQueue),
    message_queue_create(ResultQueue),
    setup_call_cleanup(
        true,
        ( thread_create(
              plunit_rlm_project_snapshot:reader_thread(
                  Registry,
                  Project,
                  CommandQueue,
                  ResultQueue),
              Reader,
              []),
          reader_batch_roundtrip(CommandQueue, ResultQueue),
          writer_cycles(Registry,
                        Project,
                        MainFile,
                        UtilFile,
                        1,
                        OldMain,
                        NewMain,
                        OldUtil,
                        NewUtil,
                        OldMainHash,
                        NewMainHash,
                        OldUtilHash,
                        NewUtilHash,
                        CommandQueue,
                        ResultQueue),
          thread_send_message(CommandQueue, stop),
          thread_get_message(ResultQueue, ReaderMessage),
          (   ReaderMessage = reader_result(Results)
          ->  true
          ;   throw(reader_thread_failed(ReaderMessage))
          ),
          thread_join(Reader, ReaderStatus),
          assertion(ReaderStatus == true)
        ),
        ( message_queue_destroy(CommandQueue),
          message_queue_destroy(ResultQueue)
        )
    ),
    assert_reader_results(Results),
    project_kb_snapshot(Registry, Project, ok(FinalSnapshot)),
    assertion(FinalSnapshot.coherence == complete),
    definition_names(Registry, MainFile, MainNames),
    assertion(MainNames == [new_main]),
    definition_names(Registry, UtilFile, UtilNames),
    assertion(UtilNames == [new_util]).

writer_cycles(_, _, _, _, Cycle, _, _, _, _, _, _, _, _, _CommandQueue, _ResultQueue) :-
    Cycle > 4,
    !.
writer_cycles(Registry,
              Project,
              MainFile,
              UtilFile,
              Cycle,
              OldMain,
              NewMain,
              OldUtil,
              NewUtil,
              OldMainHash,
              NewMainHash,
              OldUtilHash,
              NewUtilHash,
              CommandQueue,
              ResultQueue) :-
    (   0 =:= Cycle mod 2
    ->  MainSource = NewMain,
        UtilSource = NewUtil,
        MainHash = NewMainHash,
        UtilHash = NewUtilHash
    ;   MainSource = OldMain,
        UtilSource = OldUtil,
        MainHash = OldMainHash,
        UtilHash = OldUtilHash
    ),
    Generation is Cycle + 1,
    reader_batch_roundtrip_start(CommandQueue),
    project_source_file_update(Registry,
                               MainFile,
                               _{hash:MainHash,
                                 generation:Generation,
                                 source:MainSource},
                               ok(updated(MainFile))),
    project_source_file_update(Registry,
                               UtilFile,
                               _{hash:UtilHash,
                                 generation:Generation,
                                 source:UtilSource},
                               ok(updated(UtilFile))),
    (   refresh_snapshot(Registry, Project, project, RefreshSnapshot),
        RefreshSnapshot.coherence == complete
    ->  true
    ;   throw(writer_refresh_failed(Cycle))
    ),
    reader_batch_roundtrip_wait(ResultQueue),
    NextCycle is Cycle + 1,
    writer_cycles(Registry,
                  Project,
                  MainFile,
                  UtilFile,
                  NextCycle,
                  OldMain,
                  NewMain,
                  OldUtil,
                  NewUtil,
                  OldMainHash,
                  NewMainHash,
                  OldUtilHash,
                  NewUtilHash,
                  CommandQueue,
                  ResultQueue).

reader_batch_roundtrip(CommandQueue, ResultQueue) :-
    reader_batch_roundtrip_start(CommandQueue),
    reader_batch_roundtrip_wait(ResultQueue).

reader_batch_roundtrip_start(CommandQueue) :-
    thread_send_message(CommandQueue, batch).

reader_batch_roundtrip_wait(ResultQueue) :-
    thread_get_message(ResultQueue, Message),
    (   Message == batch_done
    ->  true
    ;   throw(reader_batch_failed(Message))
    ).

reader_thread(Registry, Project, CommandQueue, ResultQueue) :-
    catch(reader_command_loop(Registry, Project, CommandQueue, ResultQueue, [], 0),
          Error,
          thread_send_message(ResultQueue, reader_error(Error))).

reader_command_loop(Registry, Project, CommandQueue, ResultQueue,
                    CompleteRows, PartialCount) :-
    thread_get_message(CommandQueue, Command),
    (   Command == stop
    ->  thread_send_message(ResultQueue,
                            reader_result(
                                reader_result_data(CompleteRows,
                                                   PartialCount)))
    ;   Command == batch,
        reader_batch(Registry,
                     Project,
                     40,
                     CompleteRows,
                     PartialCount,
                     CompleteRows1,
                     PartialCount1),
        thread_send_message(ResultQueue, batch_done),
        reader_command_loop(Registry,
                            Project,
                            CommandQueue,
                            ResultQueue,
                            CompleteRows1,
                            PartialCount1)
    ).

reader_batch(_, _, 0, CompleteRows, PartialCount,
             CompleteRows, PartialCount) :- !.
reader_batch(Registry, Project, Remaining,
             CompleteRows, PartialCount,
             CompleteRowsOut, PartialCountOut) :-
    project_kb_snapshot(Registry, Project, Outcome),
    reader_state(Outcome,
                 CompleteRows,
                 PartialCount,
                 CompleteRows1,
                 PartialCount1),
    Remaining1 is Remaining - 1,
    reader_batch(Registry,
                 Project,
                 Remaining1,
                 CompleteRows1,
                 PartialCount1,
                 CompleteRowsOut,
                 PartialCountOut).

reader_state(Outcome, CompleteRows, PartialCount,
             CompleteRows1, PartialCount1) :-
    (   Outcome = ok(Snapshot),
        Snapshot.coherence == complete
    ->  snapshot_complete_row(Snapshot, Row),
        append(CompleteRows, [Row], CompleteRows1),
        PartialCount1 = PartialCount
    ;   CompleteRows1 = CompleteRows,
        PartialCount1 is PartialCount + 1
    ).

snapshot_complete_row(Snapshot, Row) :-
    get_dict(files, Snapshot, Files),
    findall(file_generation(File, Generation, State),
            ( member(Entry, Files),
              get_dict(file, Entry, File),
              get_dict(generation, Entry, Generation),
              get_dict(state, Entry, State)
            ),
            Row).

assert_reader_results(reader_result_data(CompleteRows, PartialCount)) :-
    assertion((CompleteRows \== [])),
    assertion(PartialCount >= 0),
    forall(member(Row, CompleteRows),
           (   Row \== [],
               findall(Generation,
                       member(file_generation(_, Generation, State), Row),
                       Generations),
               findall(State,
                       member(file_generation(_, _, State), Row),
                       States),
               assertion(States == [current, current]),
               sort(Generations, UniqueGenerations),
               assertion(UniqueGenerations = [_])
           )),
    assertion(is_list(CompleteRows)).

test(fresh_process_restart_restores_coherent_snapshot) :-
    tmp_file(project_snapshot_restart, Root),
    make_directory_path(Root),
    setup_call_cleanup(
        true,
        ( absolute_file_name('test/rlm_project_snapshot_test.pl',
                             Script,
                             [access(read)]),
          run_snapshot_phase(Script,
                             Root,
                             phase1,
                             "snapshot_phase1_complete"),
          run_snapshot_phase(Script,
                             Root,
                             phase2,
                             "snapshot_phase2_complete")
        ),
        catch(delete_directory_and_contents(Root), _, true)).

run_snapshot_phase(Script, Root, Phase, Marker) :-
    format(string(Goal),
           "plunit_rlm_project_snapshot:phase_main(~q, ~q)",
           [Root, Phase]),
    process_create(path(swipl),
                   ['-q', '-s', Script, '-g', Goal],
                   [process(Pid), stdout(pipe(Out))]),
    setup_call_cleanup(
        true,
        ( read_line_to_string(Out, Line),
          assertion(Line == Marker),
          process_wait(Pid, Status),
          assertion(Status == exit(0))
        ),
        ( catch(close(Out), _, true),
          catch(process_kill(Pid, kill), _, true),
          catch(process_wait(Pid, _), _, true)
        )
    ).

/* Restart phase helpers ----------------------------------------------- */

restart_expected_file(Root, Path) :-
    directory_file_path(Root, 'snapshot_expected_revision.pl', Path).

phase_main(Root, Phase) :-
    (   catch(run_restart_phase(Root, Phase), Error,
              ( print_message(error, Error),
                halt(1)
              ))
    ->  halt(0)
    ;   halt(1)
    ).

run_restart_phase(Root, phase1) :-
    setup_call_cleanup(
        project_source_registry_create(Registry),
        ( setup_python_project(Registry, Root, Project, File),
          Source = "def answer():\n    return helper(1)\n",
          index_source(Registry, Project, File, Source, Snapshot),
          Snapshot.coherence == complete,
          definition_names(Registry, File, [answer]),
          restart_expected_file(Root, ExpectedFile),
          setup_call_cleanup(
              open(ExpectedFile, write, Stream),
              format(Stream, '~q.~n', [Snapshot.revision]),
              close(Stream)
          )
        ),
        project_source_registry_destroy(Registry)
    ),
    writeln(snapshot_phase1_complete),
    flush_output.

run_restart_phase(Root, phase2) :-
    setup_call_cleanup(
        project_source_registry_create(Registry),
        ( setup_python_project(Registry, Root, Project, File),
          restart_expected_file(Root, ExpectedFile),
          setup_call_cleanup(
              open(ExpectedFile, read, Stream),
              read(Stream, ExpectedRevision),
              close(Stream)
          ),
          project_kb_snapshot(Registry, Project, ok(Snapshot)),
          assertion(Snapshot.coherence == complete),
          assertion(Snapshot.revision == ExpectedRevision),
          Snapshot.files = [Entry],
          assertion(Entry.state == current),
          assertion(Entry.file == File),
          definition_names(Registry, File, [answer]),
          project_semantic_knowledge_state(Registry, File, current),
          project_kb_evidence_source(Registry,
                                     Project,
                                     ok(project_kb(EvidenceSnapshot, Facts))),
          assertion(EvidenceSnapshot.revision == ExpectedRevision),
          assertz(adapter_context(Registry, Project)),
          assertion(memberchk(definition(File, answer, function, 0, 34), Facts)),
          strict_frozen(snapshot_fixture, AssertRegistry, Frozen),
          spec_observe_execute(Frozen,
                               [project_kb(Snapshot, Facts)],
                               AssertRegistry,
                               [],
                               ok(Observations)),
          spec_verify(Frozen, Observations, AssertRegistry, ok(Report)),
          assertion(Report.status == passed)
        ),
        project_source_registry_destroy(Registry)
    ),
    writeln(snapshot_phase2_complete),
    flush_output.

:- end_tests(rlm_project_snapshot).
