:- begin_tests(rlm_retrieval_expert).

:- use_module('../prolog/rlm_retrieval_expert').
:- use_module('../prolog/rlm_project_kb_expert',
              [project_kb_expert_register/6]).
:- use_module('../prolog/rlm_expert').
:- use_module('../prolog/rlm_expert_tool', []).
:- use_module('../prolog/rlm_tool').
:- use_module('../prolog/rlm_plan').
:- use_module('../prolog/rlm_project_source').
:- use_module('../prolog/rlm_project_semantic').

:- dynamic retrieval_fixture_sensor/4.
:- dynamic retrieval_fixture_expansion/4.
:- dynamic provider_calls/4.
:- dynamic expansion_calls/3.

/* -------------------------------------------------------------------------
 * Native-free project/snapshot fixtures (same public #98/#99 seams as the
 * project-KB expert tests) and backend-neutral sensor fixtures.
 * ---------------------------------------------------------------------- */

with_kb_registry(Goal) :-
    tmp_file(retrieval_expert, Root),
    make_directory_path(Root),
    project_source_registry_create(Registry),
    setup_call_cleanup(
        true,
        call(Goal, Registry, Root),
        ( retractall(rlm_retrieval_expert:retrieval_observation_provider(Registry, _, _, _)),
          retractall(rlm_retrieval_expert:retrieval_expansion_provider(Registry, _, _, _)),
          retractall(rlm_project_kb_expert:snapshot_provider(Registry, _, _)),
          retrieval_attempt_reset,
          project_source_registry_destroy(Registry),
          catch(delete_directory_and_contents(Root), _, true)
        )
    ).

register_project(Registry, ProjectId, Project) :-
    project_source_project_register(Registry,
                                    project(ProjectId),
                                    _{origin:test},
                                    ok(project(Project))).

register_file(Registry, Project, Id, Path, File) :-
    project_source_file_register(Registry,
                                 Project,
                                 _{id:Id,
                                   path:Path,
                                   generation:1,
                                   provenance:_{origin:test}},
                                 ok(File)).

seed_file(Registry, Project, Id, Path, Specs, File) :-
    register_file(Registry, Project, Id, Path, File),
    seed_extraction_version(Registry, File, 1, Specs).

seed_extraction_version(Registry, File, Generation, Specs) :-
    Registry = project_source_registry(RegId),
    project_source_file(Registry, File, FileRecord),
    Project = FileRecord.project,
    Extraction = query_extraction(File, Generation),
    retractall(rlm_project_query:query_current_extraction(RegId, File, _)),
    retractall(rlm_project_semantic:semantic_current(RegId, File, _)),
    retractall(rlm_project_semantic:semantic_current_version(RegId, File, _, _)),
    assertz(rlm_project_query:query_current_extraction(RegId, File, Extraction)),
    assertz(rlm_project_semantic:semantic_current(RegId, File, Extraction)),
    assertz(rlm_project_semantic:semantic_current_version(RegId,
                                                          File,
                                                          Extraction,
                                                          1)),
    retractall(rlm_project_semantic:semantic_observation(RegId, File, _, _)),
    seed_specs(Specs, 1, RegId, File, Project, FileRecord, Extraction).

seed_specs([], _, _, _, _, _, _).
seed_specs([Spec|Specs], Seq, RegId, File, Project, FileRecord, Extraction) :-
    seed_spec(Spec, Seq, RegId, File, Project, FileRecord, Extraction),
    Next is Seq + 1,
    seed_specs(Specs, Next, RegId, File, Project, FileRecord, Extraction).

seed_spec(definition(Name, Kind, Start, End),
          Seq, RegId, File, Project, FileRecord, Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    Symbol = project_symbol(Project, Name, Kind, Id),
    synthetic_provenance(FileRecord, File, Extraction, Start, End,
                         definitions, Seq, Provenance),
    Observation = project_semantic_definition{
                      id:Id, symbol:Symbol, name:Name, kind:Kind,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start, end_byte:End,
                      start_point:point(0, Start), end_point:point(0, End),
                      extraction:Extraction, provenance:Provenance},
    assertz(rlm_project_semantic:semantic_observation(RegId, File,
                                                      Extraction, Observation)).
seed_spec(reference(Name, Start, End),
          Seq, RegId, File, _Project, FileRecord, Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord, File, Extraction, Start, End,
                         references, Seq, Provenance),
    Observation = project_semantic_reference{
                      id:Id, name:Name, kind:none,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start, end_byte:End,
                      start_point:point(0, Start), end_point:point(0, End),
                      extraction:Extraction, provenance:Provenance},
    assertz(rlm_project_semantic:semantic_observation(RegId, File,
                                                      Extraction, Observation)).
seed_spec(call(Callee, Start, End),
          Seq, RegId, File, _Project, FileRecord, Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord, File, Extraction, Start, End,
                         calls, Seq, Provenance),
    Observation = project_semantic_call{
                      id:Id, callee:Callee,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start, end_byte:End,
                      start_point:point(0, Start), end_point:point(0, End),
                      extraction:Extraction, provenance:Provenance},
    assertz(rlm_project_semantic:semantic_observation(RegId, File,
                                                      Extraction, Observation)).
seed_spec(import(Target, Alias, Start, End),
          Seq, RegId, File, _Project, FileRecord, Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord, File, Extraction, Start, End,
                         imports, Seq, Provenance),
    Observation = project_semantic_import{
                      id:Id, target:Target, alias:Alias,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start, end_byte:End,
                      start_point:point(0, Start), end_point:point(0, End),
                      extraction:Extraction, provenance:Provenance},
    assertz(rlm_project_semantic:semantic_observation(RegId, File,
                                                      Extraction, Observation)).
seed_spec(export(Name, Start, End),
          Seq, RegId, File, _Project, FileRecord, Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord, File, Extraction, Start, End,
                         exports, Seq, Provenance),
    Observation = project_semantic_export{
                      id:Id, name:Name,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start, end_byte:End,
                      start_point:point(0, Start), end_point:point(0, End),
                      extraction:Extraction, provenance:Provenance},
    assertz(rlm_project_semantic:semantic_observation(RegId, File,
                                                      Extraction, Observation)).

synthetic_provenance(FileRecord, File, Extraction, Start, End,
                     Purpose, Seq, Provenance) :-
    Project = FileRecord.project,
    FileHash = FileRecord.hash,
    FileGeneration = FileRecord.generation,
    Provenance = project_semantic_provenance{
                     project:Project,
                     file:File,
                     file_hash:FileHash,
                     file_generation:FileGeneration,
                     content_hash:fixture_content_hash,
                     parse:syntax_parse(File, 1),
                     parse_generation:1,
                     language:python,
                     backend:tree_sitter,
                     grammar_ref:grammar_ref(python, fixture_grammar),
                     pack_identity:query_pack(python, Purpose, fixture_pack),
                     pack_sha256:fixture_pack,
                     pack_purpose:Purpose,
                     extractor:semantic_adapter(python, 1),
                     node:syntax_node(Extraction, [Seq]),
                     start_byte:Start,
                     end_byte:End,
                     start_point:point(0, Start),
                     end_point:point(0, End),
                     extraction:Extraction
                 }.

snapshot_record(Project, Revision, Coherence, Files,
                project_snapshot{project:Project,
                                 revision:Revision,
                                 source_digest:Revision,
                                 parser_set:[python-1],
                                 grammar_set:[python-1],
                                 pack_versions:[python-1],
                                 normalization_version:1,
                                 coherence:Coherence,
                                 files:Files,
                                 created_at:fixture}).

install_snapshot(Registry, Project, Revision, Coherence, Files) :-
    snapshot_record(Project, Revision, Coherence, Files, Snapshot),
    retractall(rlm_project_kb_expert:snapshot_provider(Registry, Project, _)),
    assertz(rlm_project_kb_expert:snapshot_provider(Registry,
                                                    Project,
                                                    ok(Snapshot))).

seed_graph_project(Registry, Project, Files) :-
    seed_file(Registry, Project, app, "src/app.py",
              [definition(answer, function, 0, 40),
               definition(relay, function, 50, 90),
               call(relay, 10, 20),
               call(helper, 60, 70),
               reference(helper, 62, 68),
               import('./src/mid.py', none, 95, 110),
               import(os, none, 115, 125)
              ],
              AppFile),
    seed_file(Registry, Project, mid, "src/mid.py",
              [definition(helper, function, 0, 40),
               definition(dup, function, 50, 70),
               definition(dup, function, 80, 100),
               import('./src/leaf.py', none, 105, 120)
              ],
              MidFile),
    seed_file(Registry, Project, leaf, "src/leaf.py",
              [definition(util, function, 0, 30),
               export(util, 0, 30)
              ],
              LeafFile),
    Files = [AppFile, MidFile, LeafFile].

install_sensor_redirect(Registry, Project) :-
    retractall(rlm_retrieval_expert:retrieval_observation_provider(Registry, Project, _, _)),
    assertz((rlm_retrieval_expert:retrieval_observation_provider(Registry, Project, SensorRequest, Outcome) :-
             plunit_rlm_retrieval_expert:fixture_sensor(Registry, Project, SensorRequest, Outcome))),
    retractall(rlm_retrieval_expert:retrieval_expansion_provider(Registry, Project, _, _)),
    assertz((rlm_retrieval_expert:retrieval_expansion_provider(Registry, Project, ExpansionRequest, Outcome) :-
             plunit_rlm_retrieval_expert:fixture_expansion(Registry, Project, ExpansionRequest, Outcome))).

fixture_sensor(Registry, Project, SensorRequest, Outcome) :-
    Strategy = SensorRequest.strategy,
    retrieval_fixture_sensor(Registry, Project, Strategy, Outcome),
    ( retract(provider_calls(Registry, Project, Strategy, Count0))
    -> Count is Count0 + 1
    ; Count = 1
    ),
    assertz(provider_calls(Registry, Project, Strategy, Count)).

fixture_expansion(Registry, Project, _ExpansionRequest, Outcome) :-
    retrieval_fixture_expansion(Registry, Project, Outcome),
    ( retract(expansion_calls(Registry, Project, Count0))
    -> Count is Count0 + 1
    ; Count = 1
    ),
    assertz(expansion_calls(Registry, Project, Count)).

materialize_observations([], []).
materialize_observations([Spec|Specs], [Obs|ObsList]) :-
    materialize_observation(Spec, Obs),
    materialize_observations(Specs, ObsList).

materialize_observation(Spec, Obs) :-
    (   is_dict(Spec)
    ->  Obs = Spec
    ;   nonvar(Spec),
        Spec = observation(Id, Claim, Source, SourceClass, Origin, Extra, _)
    ->  observation(Id, Claim, Source, SourceClass, Origin, Extra, Obs)
    ;   Obs = Spec
    ).

install_sensor(Registry, Project, Strategy, sensor_ok(Observations0)) :-
    !,
    materialize_observations(Observations0, Observations),
    sensor_outcome(Observations, Outcome),
    install_sensor(Registry, Project, Strategy, Outcome).
install_sensor(Registry, Project, Strategy,
               sensor_ok(Observations0, Coverage, Errors)) :-
    !,
    materialize_observations(Observations0, Observations),
    sensor_outcome(Observations, Coverage, Errors, Outcome),
    install_sensor(Registry, Project, Strategy, Outcome).
install_sensor(Registry, Project, Strategy, Outcome) :-
    retractall(retrieval_fixture_sensor(Registry, Project, Strategy, _)),
    assertz(retrieval_fixture_sensor(Registry, Project, Strategy, Outcome)).

install_expansion(Registry, Project, expansion_ok(Expansions, Usage, Trace)) :-
    !,
    Outcome = ok(retrieval_expansion_result{expansions:Expansions,
                                            usage:Usage,
                                            trace:Trace}),
    install_expansion(Registry, Project, Outcome).
install_expansion(Registry, Project, Outcome) :-
    retractall(retrieval_fixture_expansion(Registry, Project, _)),
    assertz(retrieval_fixture_expansion(Registry, Project, Outcome)).

provider_call_count(Registry, Project, Strategy, Count) :-
    ( provider_calls(Registry, Project, Strategy, Count) -> true ; Count = 0 ).

expansion_call_count(Registry, Project, Count) :-
    ( expansion_calls(Registry, Project, Count) -> true ; Count = 0 ).

cleanup_project_providers(Registry, Project) :-
    retractall(rlm_retrieval_expert:retrieval_observation_provider(Registry, Project, _, _)),
    retractall(rlm_retrieval_expert:retrieval_expansion_provider(Registry, Project, _, _)),
    retractall(rlm_project_kb_expert:snapshot_provider(Registry, Project, _)),
    retractall(retrieval_fixture_sensor(Registry, Project, _, _)),
    retractall(retrieval_fixture_expansion(Registry, Project, _)),
    retractall(provider_calls(Registry, Project, _, _)),
    retractall(expansion_calls(Registry, Project, _)),
    retrieval_attempt_reset(Registry, Project).

sensor_outcome(Observations,
               ok(retrieval_sensor_result{observations:Observations,
                                          coverage:heuristic,
                                          errors:[]})).

sensor_outcome(Observations, Coverage, Errors,
               ok(retrieval_sensor_result{observations:Observations,
                                          coverage:Coverage,
                                          errors:Errors})).

observation(Id, Claim, Source, SourceClass, Origin, Extra, Obs) :-
    Base = [id-Id,
            claim-Claim,
            source-Source,
            source_class-SourceClass,
            origin-Origin,
            freshness-current,
            trust_class-observed,
            stance-support,
            role-evidence,
            integrity-clean,
            support_refs-[]],
    merge_pairs(Base, Extra, Pairs),
    dict_pairs(Obs, retrieval_observation, Pairs).

merge_pairs(Base, Extra, Merged) :-
    findall(Key,
            ( member(Key-_, Base)
            ; member(Key-_, Extra)
            ),
            Keys0),
    sort(Keys0, Keys),
    findall(Key-Value,
            ( member(Key, Keys),
              ( memberchk(Key-Value, Extra)
              -> true
              ; memberchk(Key-Value, Base)
              )
            ),
            Merged).

with_graph_binding(Registry, Root, ProjectId, Options, Goal) :-
    register_project(Registry, ProjectId, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( seed_graph_project(Registry, Project, Files),
          install_snapshot(Registry, Project, r1, complete, Files),
          install_sensor_redirect(Registry, Project),
          project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(Tools, Experts, Registry, Project,
                                    Options, ok(_)),
          call(Goal, Registry, Root, Tools, Experts, Project, Files)
        ),
        ( cleanup_project_providers(Registry, Project),
          expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

tool_answer(Tools, Query, Answer) :-
    tool_invoke_execute(Tools,
                        [tool(retrieval_query)],
                        retrieval_query,
                        json{arguments:[Query]},
                        [],
                        Result),
    Result.outcome = ok(Execution),
    Value = Execution.value,
    get_dict(status, Value, succeeded),
    get_dict(result, Value, Answer),
    get_dict(usage, Value, Usage),
    Usage.model_calls =:= 0.

evidence_of_kind(Evidence, Kind, Records) :-
    findall(Record,
            ( member(Record, Evidence),
              Record.kind == Kind
            ),
            Records).

gap_of_kind(Gaps, Kind, Matches) :-
    findall(Gap,
            ( member(Gap, Gaps),
              functor(Gap, Kind, _)
            ),
            Matches).

obligation_status(Obligations, Name, Status) :-
    member(Obligation, Obligations),
    Obligation.obligation == Name,
    !,
    Status = Obligation.status.

/* -------------------------------------------------------------------------
 * Contract, registration, tool schema
 * ---------------------------------------------------------------------- */

test(contract_is_deterministic_read_only_retrieval_evidence) :-
    rlm_retrieval_expert:expert_contract(Contract),
    assertion(Contract.id == retrieval_evidence),
    assertion(Contract.accepts == [retrieval_query/1]),
    assertion(Contract.effects == []),
    assertion(Contract.fallback == none),
    assertion(Contract.requires == []),
    assertion(Contract.child_policy == children),
    assertion(callable(Contract.handler)),
    retrieval_query_classes(Classes),
    assertion(Classes == [identifier, symbol_relation, dependency,
                          lexical, conceptual, broad_question]),
    retrieval_strategies(Strategies),
    assertion(Strategies == [exact, structural, graph, lexical,
                             vector, hybrid, external]),
    retrieval_evidence_kinds(Kinds),
    assertion(Kinds == [retrieved_observation, derived_relation, candidate,
                        corroborated, conflicting, stale, missing]),
    assertion(\+ predicate_property(rlm_retrieval_expert:_,
                                    imported_from(rlm_chain))),
    assertion(\+ predicate_property(rlm_retrieval_expert:_,
                                    imported_from(rlm_completion))).

test(registration_projects_closed_tool_schema) :-
    with_kb_registry(registration_projects_closed_tool_schema_).

registration_projects_closed_tool_schema_(Registry, Root) :-
    register_project(Registry, retr_schema, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(Tools, Experts, Registry, Project,
                                    [max_attempts(2),
                                     min_independent_origins(3),
                                     backends([lexical, vector]),
                                     model_expansion(enabled),
                                     namespace(test_ns)],
                                    ok(Registration)),
          assertion(Registration.expert_id == retrieval_evidence),
          assertion(Registration.tool == retrieval_query),
          assertion(Registration.project == Project),
          assertion(Registration.options.max_attempts == 2),
          assertion(Registration.options.min_independent_origins == 3),
          assertion(Registration.options.backends == [lexical, vector]),
          assertion(Registration.options.model_expansion == enabled),
          assertion(Registration.options.namespace == test_ns),
          tool_discover(Tools, Schemas),
          findall(Schema,
                  ( member(S, Schemas), S.name == retrieval_query, Schema = S ),
                  [Schema]),
          assertion(Schema.effect == read),
          assertion(Schema.capability == tool(retrieval_query)),
          assertion(Schema.requires == []),
          ArgumentSchema = Schema.arguments,
          assertion(ArgumentSchema.additional_properties == false),
          assertion(ArgumentSchema.required == [arguments]),
          ItemSchema = ArgumentSchema.properties.arguments.items,
          assertion(ItemSchema.additional_properties == false),
          assertion(ItemSchema.required == [need, query_class]),
          retrieval_query_classes(Classes),
          assertion(ItemSchema.properties.query_class.enum == Classes),
          forall(member(Field,
                        [need, query_class, symbol, file, requirement,
                         freshness, profile, require_corroboration, sources,
                         limit]),
                 assertion(get_dict(Field, ItemSchema.properties, _))),
          assertion(\+ get_dict(handler, Schema, _)),
          assertion(\+ get_dict(root, ItemSchema.properties, _)),
          assertion(\+ get_dict(registry, ItemSchema.properties, _)),
          assertion(\+ get_dict(capability, ItemSchema.properties, _)),
          assertion(\+ get_dict(pin, ItemSchema.properties, _)),
          assertion(\+ get_dict(mandatory, ItemSchema.properties, _)),
          tool_registry_create(Tools2),
          expert_registry_create([], Experts2),
          retrieval_expert_register(Tools2, Experts2, Registry, Project,
                                    [bogus(option)], error(Error1)),
          assertion(Error1.kind == registration_failed),
          assertion(Error1.detail == invalid_option(bogus(option))),
          retrieval_expert_register(Tools2, Experts2, Registry, Project,
                                    [backends([chroma])], error(Error2)),
          assertion(Error2.detail == invalid_backend(chroma)),
          retrieval_expert_register(Tools2, Experts2, Registry, Project,
                                    [max_attempts(0)], error(Error3)),
          assertion(Error3.detail == invalid_max_attempts(0)),
          tool_registry_destroy(Tools2),
          expert_registry_destroy(Experts2)
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

/* -------------------------------------------------------------------------
 * Deterministic strategy fixtures with zero model calls
 * ---------------------------------------------------------------------- */

test(strategy_selection_fixtures_are_deterministic_with_zero_model_calls) :-
    with_kb_registry(strategy_selection_fixtures_are_deterministic_with_zero_model_calls_).

strategy_selection_fixtures_are_deterministic_with_zero_model_calls_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_strategies, [], strategy_fixtures_body).

strategy_fixtures_body(Registry, _Root, Tools, _Experts, Project, _Files) :-
    install_sensor(Registry, Project, lexical,
                   sensor_ok([observation(lex1, lexical_fact,
                                         lexical_index, lexical,
                                         origin_lex, [], _)])),
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(vec1, vector_fact,
                                         vector_index, vector,
                                         origin_vec, [], _)])),
    % Exact project-KB identifier route.
    tool_answer(Tools,
                retrieval_request{need:find_helper,
                                  query_class:identifier,
                                  symbol:helper},
                Identifier),
    assertion(Identifier.status == satisfied),
    assertion(Identifier.selected_strategy == exact),
    Identifier.strategy_plan = [RetrievalStep],
    assertion(RetrievalStep.route == project_kb),
    assertion(RetrievalStep.rule == project_kb_satisfied),
    assertion(Identifier.project_kb_consultation.satisfied == true),
    assertion(Identifier.project_kb_consultation.op == resolve_symbol),
    assertion(Identifier.attempt.provider_invoked == false),
    assertion(provider_call_count(Registry, Project, lexical, 0)),
    assertion(provider_call_count(Registry, Project, vector, 0)),
    Identifier.evidence = [IdentifierEvidence],
    assertion(IdentifierEvidence.kind == retrieved_observation),
    assertion(IdentifierEvidence.source_class == project_kb),
    assertion(IdentifierEvidence.snapshot_revision == r1),
    assertion(IdentifierEvidence.authoritative == true),
    % Symbolic project-KB proofs do not claim exhaustive search coverage;
    % only trusted sensor coverage reports can justify it.
    assertion(Identifier.search_coverage == unknown),
    assertion(Identifier.opposition_coverage == not_sought),
    assertion(Identifier.receipt.search_coverage == unknown),
    assertion(Identifier.receipt.opposition_coverage == not_sought),
    % Structural route.
    tool_answer(Tools,
                retrieval_request{need:who_uses_helper,
                                  query_class:symbol_relation,
                                  symbol:helper},
                Structural),
    assertion(Structural.status == satisfied),
    assertion(Structural.selected_strategy == structural),
    Structural.strategy_plan = [StructuralStep],
    assertion(StructuralStep.route == project_kb),
    assertion(provider_call_count(Registry, Project, lexical, 0)),
    assertion(provider_call_count(Registry, Project, vector, 0)),
    % Graph dependency route.
    tool_answer(Tools,
                retrieval_request{need:app_dependencies,
                                  query_class:dependency,
                                  file:'src/app.py'},
                Graph),
    assertion(Graph.status == satisfied),
    assertion(Graph.selected_strategy == graph),
    Graph.strategy_plan = [GraphStep],
    assertion(GraphStep.route == project_kb),
    evidence_of_kind(Graph.evidence, derived_relation, DerivedRecords),
    assertion(DerivedRecords \== []),
    forall(member(Derived, DerivedRecords),
           ( assertion(Derived.snapshot_revision == r1),
             assertion(Derived.authoritative == true)
           )),
    % Lexical fixture invokes only lexical sensor.
    tool_answer(Tools,
                retrieval_request{need:lexical_terms, query_class:lexical},
                Lexical),
    assertion(Lexical.status == satisfied),
    assertion(Lexical.selected_strategy == lexical),
    Lexical.strategy_plan = [LexicalStep],
    assertion(LexicalStep.source_class == lexical),
    assertion(LexicalStep.route == sensor),
    assertion(provider_call_count(Registry, Project, lexical, 1)),
    assertion(provider_call_count(Registry, Project, vector, 0)),
    evidence_of_kind(Lexical.evidence, retrieved_observation, [LexicalObs]),
    assertion(LexicalObs.source_class == lexical),
    assertion(LexicalObs.claim == lexical_fact),
    assertion(LexicalObs.origin == origin_lex),
    assertion(LexicalObs.snapshot_revision == none),
    assertion(Lexical.attempt.provider_invoked == true),
    % Conceptual fixture invokes vector sensor.
    tool_answer(Tools,
                retrieval_request{need:conceptual_meaning,
                                  query_class:conceptual},
                Conceptual),
    assertion(Conceptual.status == satisfied),
    assertion(Conceptual.selected_strategy == vector),
    assertion(provider_call_count(Registry, Project, vector, 1)),
    assertion(provider_call_count(Registry, Project, lexical, 1)),
    % Broad question -> hybrid lexical + vector plan; both invoked, order
    % independent normalization.
    tool_answer(Tools,
                retrieval_request{need:broad_question,
                                  query_class:broad_question},
                Broad),
    assertion(Broad.status == satisfied),
    assertion(Broad.selected_strategy == hybrid),
    findall(Strategy,
            (member(Step, Broad.strategy_plan), Strategy = Step.strategy),
            PlanStrategies),
    assertion(PlanStrategies == [lexical, vector]),
    assertion(provider_call_count(Registry, Project, lexical, 2)),
    assertion(provider_call_count(Registry, Project, vector, 2)),
    findall(Claim,
            (member(Rec, Broad.evidence), Claim = Rec.claim),
            Claims),
    assertion(memberchk(lexical_fact, Claims)),
    assertion(memberchk(vector_fact, Claims)),
    % Explainability and TAPS receipt fields.
    findall(Rule,
            (member(Decision, Broad.explanation), Rule = Decision.rule),
            Rules),
    assertion(memberchk(project_kb_checked_first, Rules)),
    assertion(memberchk(hybrid_lexical_first, Rules)),
    assertion(memberchk(hybrid_vector_second, Rules)),
    assertion(Broad.world_model_cut.project == Project),
    assertion(Broad.world_model_cut.snapshot_revision == r1),
    assertion(Broad.world_model_cut.profile == standard),
    assertion(Broad.world_model_cut.namespace == default),
    assertion(Broad.search_coverage == heuristic),
    assertion(Broad.support_closure == closed),
    assertion(Broad.receipt.tie_break ==
               lexicographic([source_class, source, origin,
                              dependence_component, observation, id])),
    assertion(Broad.receipt.selection_integrity.ranking_is_warrant == false),
    assertion(Broad.receipt.selection_integrity
              .hard_admission_before_ranking == true),
    assertion(Broad.plan_fingerprint.snapshot_revision == r1),
    assertion(Broad.plan_fingerprint.strategies ==
               [step(lexical, lexical, sensor),
                step(vector, vector, sensor)]),
    % Sensor ordering does not change normalized evidence.
    tool_answer(Tools,
                retrieval_request{need:broad_question,
                                  query_class:broad_question},
                BroadAgain),
    assertion(BroadAgain.evidence == Broad.evidence).

test(avoids_external_vector_when_project_kb_satisfies_conceptual) :-
    with_kb_registry(avoids_external_vector_when_project_kb_satisfies_conceptual_).

avoids_external_vector_when_project_kb_satisfies_conceptual_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_pk_satisfies, [],
                       avoids_vector_body).

avoids_vector_body(Registry, _Root, Tools, _Experts, Project, _Files) :-
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(vec_should_not_run,
                                         never_retrieved,
                                         vector_index, vector,
                                         origin_vec, [], _)])),
    install_sensor(Registry, Project, lexical,
                   sensor_ok([observation(lex_should_not_run,
                                         never_retrieved,
                                         lexical_index, lexical,
                                         origin_lex, [], _)])),
    tool_answer(Tools,
                retrieval_request{need:describe_helper,
                                  query_class:conceptual,
                                  symbol:helper,
                                  requirement:req_helper},
                Answer),
    assertion(Answer.status == satisfied),
    % Project KB evidence op returned actual source observations for helper.
    assertion(Answer.selected_strategy == exact),
    Answer.strategy_plan = [Step],
    assertion(Step.route == project_kb),
    assertion(Answer.project_kb_consultation.op == evidence),
    assertion(Answer.project_kb_consultation.satisfied == true),
    assertion(provider_call_count(Registry, Project, vector, 0)),
    assertion(provider_call_count(Registry, Project, lexical, 0)),
    forall(member(Record, Answer.evidence),
           ( assertion(Record.kind == retrieved_observation),
             assertion(Record.source_class == project_kb),
             assertion(Record.snapshot_revision == r1),
             assertion(Record.requirement == req_helper)
           )).

test(symbolic_project_kb_coverage_stays_unknown_unless_sensor_reports_it) :-
    with_kb_registry(symbolic_project_kb_coverage_stays_unknown_unless_sensor_reports_it_).

symbolic_project_kb_coverage_stays_unknown_unless_sensor_reports_it_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_coverage, [],
                       symbolic_coverage_body).

symbolic_coverage_body(Registry, _Root, Tools, _Experts, Project, _Files) :-
    tool_answer(Tools,
                retrieval_request{need:find_helper,
                                  query_class:identifier,
                                  symbol:helper},
                Symbolic),
    assertion(Symbolic.status == satisfied),
    Symbolic.strategy_plan = [SymbolicStep],
    assertion(SymbolicStep.route == project_kb),
    assertion(Symbolic.search_coverage == unknown),
    assertion(Symbolic.opposition_coverage == not_sought),
    assertion(Symbolic.receipt.search_coverage == unknown),
    % A genuine sensor report can justify exhaustive declared-fragment coverage.
    install_sensor(Registry, Project, lexical,
                   sensor_ok([observation(exhaustive_obs, exhaustive_claim,
                                         lexical_index, lexical,
                                         origin_l, [], _)],
                             exhaustive_for_declared_fragment, [])),
    retrieval_attempt_reset(Registry, Project),
    tool_answer(Tools,
                retrieval_request{need:exhaustive_lexical,
                                  query_class:lexical},
                Sensor),
    assertion(Sensor.status == satisfied),
    assertion(Sensor.search_coverage == exhaustive_for_declared_fragment),
    assertion(Sensor.opposition_coverage ==
               searched_exhaustive_declared_fragment_none_found),
    assertion(Sensor.receipt.search_coverage ==
               exhaustive_for_declared_fragment).

test(strategy_availability_fallback_is_explainable) :-
    with_kb_registry(strategy_availability_fallback_is_explainable_).

strategy_availability_fallback_is_explainable_(Registry, Root) :-
    register_project(Registry, retr_fallback, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( seed_graph_project(Registry, Project, Files),
          install_snapshot(Registry, Project, r1, complete, Files),
          install_sensor_redirect(Registry, Project),
          install_sensor(Registry, Project, lexical,
                         sensor_ok([observation(lex_only, lex_fallback,
                                               lexical_index, lexical,
                                               origin_l, [], _)])),
          project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(Tools, Experts, Registry, Project,
                                    [backends([lexical])], ok(_)),
          tool_answer(Tools,
                      retrieval_request{need:concept,
                                        query_class:conceptual},
                      Conceptual),
          assertion(Conceptual.status == satisfied),
          assertion(Conceptual.selected_strategy == lexical),
          Conceptual.strategy_plan = [Step],
          assertion(Step.rule == vector_unavailable_lexical_fallback),
          assertion(memberchk(vector_backend_unavailable, Conceptual.gaps)),
          findall(Rule,
                  (member(Decision, Conceptual.explanation),
                   Rule = Decision.rule),
                  Rules),
          assertion(memberchk(vector_unavailable_lexical_fallback, Rules)),
          assertion(Conceptual.plan_fingerprint.backends == [lexical]),
          assertion(provider_call_count(Registry, Project, lexical, 1)),
          % Dependency route without external backend remains explicit.
          tool_answer(Tools,
                      retrieval_request{need:deps,
                                        query_class:dependency,
                                        file:'src/app.py'},
                      Dependency),
          assertion(Dependency.status == satisfied),
          assertion(Dependency.selected_strategy == graph),
          % Unknown project symbol with only lexical configured and no external:
          % project KB insufficient -> no strategy gap, not silent success.
          tool_answer(Tools,
                      retrieval_request{need:missing_symbol,
                                        query_class:identifier,
                                        symbol:no_such_symbol},
                      Missing),
          assertion(Missing.status \== satisfied),
          assertion(Missing.selected_strategy == none),
          assertion(memberchk(no_available_strategy(identifier), Missing.gaps)),
          assertion(memberchk(project_kb_unresolved(none), Missing.gaps))
        ),
        ( cleanup_project_providers(Registry, Project),
          expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

/* -------------------------------------------------------------------------
 * Weak source / independent corroboration / dependence collapse
 * ---------------------------------------------------------------------- */

test(weak_source_requires_independent_corroboration_and_collapses_origins) :-
    with_kb_registry(weak_source_requires_independent_corroboration_and_collapses_origins_).

weak_source_requires_independent_corroboration_and_collapses_origins_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_corroborate, [],
                       weak_corroboration_body).

weak_corroboration_body(Registry, Root, Tools, _Experts, Project, _Files) :-
    % One weak source: incomplete, requests independent corroboration.
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(weak1, weak_fact,
                                         vector_backend_a, vector,
                                         origin_a,
                                         [trust_class-weak], _)])),
    tool_answer(Tools,
                retrieval_request{need:weak_alone,
                                  query_class:conceptual},
                WeakAlone),
    assertion(WeakAlone.status == incomplete),
    assertion(WeakAlone.no_progress == false),
    evidence_of_kind(WeakAlone.evidence, retrieved_observation, [WeakRec]),
    assertion(WeakRec.trust_class == weak),
    assertions_weak_gap(WeakAlone, 2, 1, [origin_a]),
    obligation_status(WeakAlone.obligations, seek_independent_origin,
                      unsatisfied),
    assertion(evidence_of_kind(WeakAlone.evidence, corroborated, [])),
    % Retriever agreement from two backends on the same origin is NOT
    % independent corroboration.
    retrieval_attempt_reset(Registry, Project),
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(same_origin_1, fact_one,
                                         vector_backend_a, vector,
                                         origin_a,
                                         [trust_class-weak], _),
                              observation(same_origin_2, fact_two,
                                         vector_backend_b, vector,
                                         origin_a,
                                         [trust_class-weak], _)])),
    tool_answer(Tools,
                retrieval_request{need:same_origin_agreement,
                                  query_class:conceptual},
                SameOrigin),
    assertion(SameOrigin.status == incomplete),
    assertions_weak_gap(SameOrigin, 2, 1, [origin_a]),
    assertion(evidence_of_kind(SameOrigin.evidence, corroborated, [])),
    % Independent second origin satisfies corroboration and emits a
    % corroborated fact alongside the source observations.
    retrieval_attempt_reset(Registry, Project),
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(weak_indep_1, fact_one,
                                         vector_backend_a, vector,
                                         origin_a,
                                         [trust_class-weak], _),
                              observation(weak_indep_2, fact_one,
                                         vector_backend_b, vector,
                                         origin_b,
                                         [trust_class-observed], _)])),
    tool_answer(Tools,
                retrieval_request{need:independent_origins,
                                  query_class:conceptual},
                Independent),
    assertion(Independent.status == satisfied),
    obligation_status(Independent.obligations, seek_independent_origin,
                      satisfied),
    evidence_of_kind(Independent.evidence, corroborated, [Corroborated]),
    assertion(Corroborated.independent_origins == [origin_a, origin_b]),
    assertion(Corroborated.origin == corroborated([origin_a, origin_b])),
    assertion(Corroborated.source_class == synthesis),
    % Configured rule min_independent_origins=3 rejects two origins.
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(three_req_1, fact_one,
                                         vector_backend_a, vector,
                                         origin_a,
                                         [trust_class-weak], _),
                              observation(three_req_2, fact_one,
                                         vector_backend_b, vector,
                                         origin_b,
                                         [trust_class-observed], _)])),
    retrieval_attempt_reset(Registry, Project),
    tool_registry_create(Tools3),
    expert_registry_create([], Experts3),
    setup_call_cleanup(
        true,
        ( project_kb_expert_register(Tools3, Experts3, Registry, Project,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(Tools3, Experts3, Registry, Project,
                                    [min_independent_origins(3)], ok(_)),
          tool_answer(Tools3,
                      retrieval_request{need:configured_three_origins,
                                        query_class:conceptual,
                                        require_corroboration:true},
                      ThreeRequired),
          assertion(ThreeRequired.status == incomplete),
          assertions_weak_gap(ThreeRequired, 3, 2, [origin_a, origin_b]),
          obligation_status(ThreeRequired.obligations,
                            seek_independent_origin,
                            unsatisfied)
        ),
        ( expert_registry_destroy(Experts3),
          tool_registry_destroy(Tools3)
        )
    ).

assertions_weak_gap(Answer, Required, Found, Origins) :-
    gap_of_kind(Answer.gaps, requires_corroboration, [requires_corroboration(Detail)]),
    assertion(Detail.required == Required),
    assertion(Detail.found == Found),
    assertion(Detail.origins == Origins),
    assertion(Detail.independence_policy ==
               collapse_by_dependence_component).

/* -------------------------------------------------------------------------
 * Conflicts, opposition obligations, staleness, gaps, support closure
 * ---------------------------------------------------------------------- */

test(conflicting_evidence_is_preserved_not_collapsed) :-
    with_kb_registry(conflicting_evidence_is_preserved_not_collapsed_).

conflicting_evidence_is_preserved_not_collapsed_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_conflict, [],
                       conflict_body).

conflict_body(Registry, _Root, Tools, _Experts, Project, _Files) :-
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(support_1, value_one,
                                         vector_backend_a, vector,
                                         origin_a, [trust_class-observed], _),
                              observation(oppose_1, value_two,
                                         vector_backend_b, vector,
                                         origin_b,
                                         [trust_class-observed,
                                          stance-oppose,
                                          role-counterexample], _)])),
    tool_answer(Tools,
                retrieval_request{need:contested_value,
                                  query_class:conceptual,
                                  profile:verify},
                Conflict),
    assertion(Conflict.status == conflicting),
    assertion(Conflict.selected_strategy == vector),
    evidence_of_kind(Conflict.evidence, conflicting, Conflicting),
    assertion(length(Conflicting, 2)),
    findall(Stance,
            (member(Rec, Conflicting), Stance = Rec.stance),
            Stances),
    sort(Stances, SortedStances),
    assertion(SortedStances == [oppose, support]),
    findall(Claim0,
            (member(Rec, Conflicting), Claim0 = Rec.claim),
            Claims),
    sort(Claims, SortedClaims),
    assertion(SortedClaims == [value_one, value_two]),
    forall(member(Rec, Conflicting),
           ( assertion(Rec.conflict_group ==
                       conflict(Project, default,
                                contested_value)),
             assertion(Rec.authoritative == true)
           )),
    gap_of_kind(Conflict.gaps, conflicting_evidence, [ConflictingGap]),
    assertion(ConflictingGap == conflicting_evidence(
                                conflict(Project, default,
                                         contested_value))),
    obligation_status(Conflict.obligations, seek_refutation, satisfied),
    obligation_status(Conflict.obligations, seek_support, satisfied),
    assertion(Conflict.opposition_coverage == found),
    assertion(Conflict.receipt.counterevidence \== []),
    findall(Id,
            (member(Rec, Conflicting), Id = Rec.id),
            ConflictingIds),
    forall(member(CounterId, Conflict.receipt.counterevidence),
           assertion(memberchk(CounterId, ConflictingIds))),
    % Verify profile with only support does not claim no defeater exists.
    retrieval_attempt_reset(Registry, Project),
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(support_only, value_one,
                                         vector_backend_a, vector,
                                         origin_a, [trust_class-observed], _)])),
    tool_answer(Tools,
                retrieval_request{need:verify_support_only,
                                  query_class:conceptual,
                                  profile:verify},
                VerifyOnly),
    assertion(VerifyOnly.status == incomplete),
    obligation_status(VerifyOnly.obligations, seek_refutation, not_established),
    assertion(memberchk(obligation_not_satisfied(
                        seek_refutation, not_established,
                        opposition_not_established),
                        VerifyOnly.gaps)),
    assertion(VerifyOnly.opposition_coverage ==
               searched_bounded_none_found).

test(stale_evidence_cannot_satisfy_current_requirement) :-
    with_kb_registry(stale_evidence_cannot_satisfy_current_requirement_).

stale_evidence_cannot_satisfy_current_requirement_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_stale, [], stale_body).

stale_body(Registry, _Root, Tools, _Experts, Project, Files) :-
    % Stale sensor observation under default current requirement.
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(old_sensor_fact, old_claim,
                                         vector_index, vector,
                                         origin_v,
                                         [freshness-stale], _)])),
    tool_answer(Tools,
                retrieval_request{need:current_concept,
                                  query_class:conceptual,
                                  profile:current},
                StaleSensor),
    assertion(StaleSensor.status == stale),
    assertion(StaleSensor.no_progress == false),
    evidence_of_kind(StaleSensor.evidence, stale, [StaleRecord]),
    assertion(StaleRecord.freshness == stale),
    assertion(StaleRecord.authoritative == false),
    assertion(StaleRecord.claim == old_claim),
    assertion(memberchk(stale_evidence_cannot_satisfy, StaleSensor.gaps)),
    obligation_status(StaleSensor.obligations, seek_fresher_state,
                      unsatisfied),
    assertion(StaleSensor.support_closure == stale),
    % Stale project-KB snapshot cannot satisfy symbolic current need; its
    % snapshot reference is preserved.
    Coherence = partial(stale([source_file(Project, mid)]),
                        unindexed([]), pending([]), failed([])),
    install_snapshot(Registry, Project, r2, Coherence, Files),
    retrieval_attempt_reset(Registry, Project),
    tool_answer(Tools,
                retrieval_request{need:current_helper,
                                  query_class:identifier,
                                  symbol:helper},
                StaleProject),
    assertion(StaleProject.status == stale),
    assertion(StaleProject.project_kb_consultation.status == stale),
    assertion(StaleProject.project_kb_consultation.satisfied == false),
    assertion(StaleProject.project_kb_consultation.snapshot_revision == r2),
    evidence_of_kind(StaleProject.evidence, stale, [ProjectStale]),
    assertion(ProjectStale.snapshot_revision == r2),
    assertion(ProjectStale.freshness == stale),
    assertion(ProjectStale.authoritative == false),
    assertion(ProjectStale.provenance ==
               project_kb_snapshot_provenance{
                   project:Project,
                   revision:r2,
                   coherence:Coherence
               }),
    gap_of_kind(StaleProject.gaps, project_kb_stale,
                [project_kb_stale(Coherence)]),
    % A current observation alongside stale evidence still satisfies, while
    % preserving the stale record and gap (stale evidence not silently dropped).
    retrieval_attempt_reset(Registry, Project),
    install_snapshot(Registry, Project, r1, complete, Files),
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(current_ok, current_claim,
                                         vector_index, vector,
                                         origin_v, [freshness-current], _),
                              observation(old_again, old_claim,
                                         vector_index, vector,
                                         origin_v, [freshness-stale], _)])),
    tool_answer(Tools,
                retrieval_request{need:mixed_freshness,
                                  query_class:conceptual},
                Mixed),
    assertion(Mixed.status == satisfied),
    evidence_of_kind(Mixed.evidence, stale, [MixedStale]),
    assertion(MixedStale.claim == old_claim),
    evidence_of_kind(Mixed.evidence, retrieved_observation, [CurrentRec]),
    assertion(CurrentRec.claim == current_claim),
    assertion(memberchk(stale_evidence(MixedStale.id, stale), Mixed.gaps)).

test(freshness_any_admits_unknown_and_stale_consistently) :-
    with_kb_registry(freshness_any_admits_unknown_and_stale_consistently_).

freshness_any_admits_unknown_and_stale_consistently_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_freshness_any, [],
                       freshness_any_body).

freshness_any_body(Registry, _Root, Tools, _Experts, Project, _Files) :-
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(unknown_fresh_obs, unknown_claim,
                                         vector_index, vector,
                                         origin_unknown,
                                         [freshness-unknown], _)])),
    tool_answer(Tools,
                retrieval_request{need:unknown_current,
                                  query_class:conceptual},
                CurrentUnknown),
    assertion(CurrentUnknown.status == stale),
    assertion(memberchk(stale_evidence_cannot_satisfy,
                        CurrentUnknown.gaps)),
    evidence_of_kind(CurrentUnknown.evidence, stale, [StaleUnknown]),
    assertion(StaleUnknown.freshness == unknown),
    assertion(StaleUnknown.authoritative == false),
    % freshness:any imposes no currentness constraint: unknown freshness is
    % admitted without a stale_evidence gap in classification or obligations.
    retrieval_attempt_reset(Registry, Project),
    tool_answer(Tools,
                retrieval_request{need:unknown_any,
                                  query_class:conceptual,
                                  freshness:any},
                AnyUnknown),
    assertion(AnyUnknown.status == satisfied),
    evidence_of_kind(AnyUnknown.evidence, retrieved_observation, [UnknownRec]),
    assertion(UnknownRec.freshness == unknown),
    assertion(UnknownRec.authoritative == true),
    assertion(\+ memberchk(stale_evidence_cannot_satisfy,
                           AnyUnknown.gaps)),
    evidence_of_kind(AnyUnknown.evidence, stale, []),
    retrieval_attempt_reset(Registry, Project),
    tool_answer(Tools,
                retrieval_request{need:unknown_any_obligation,
                                  query_class:conceptual,
                                  freshness:any,
                                  profile:current},
                AnyUnknownCurrent),
    assertion(AnyUnknownCurrent.status == satisfied),
    obligation_status(AnyUnknownCurrent.obligations,
                      seek_fresher_state,
                      satisfied),
    assertion(\+ memberchk(stale_evidence_cannot_satisfy,
                           AnyUnknownCurrent.gaps)),
    % Stale observations remain admissible under freshness:any as well.
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(stale_any_obs, stale_any_claim,
                                         vector_index, vector,
                                         origin_stale_any,
                                         [freshness-stale], _)])),
    retrieval_attempt_reset(Registry, Project),
    tool_answer(Tools,
                retrieval_request{need:stale_any,
                                  query_class:conceptual,
                                  freshness:any,
                                  profile:current},
                AnyStale),
    assertion(AnyStale.status == satisfied),
    evidence_of_kind(AnyStale.evidence, retrieved_observation, [StaleAdmitted]),
    assertion(StaleAdmitted.freshness == stale),
    obligation_status(AnyStale.obligations, seek_fresher_state, satisfied),
    assertion(\+ memberchk(stale_evidence_cannot_satisfy, AnyStale.gaps)).

test(support_closure_coverage_and_backend_errors_are_explicit) :-
    with_kb_registry(support_closure_coverage_and_backend_errors_are_explicit_).

support_closure_coverage_and_backend_errors_are_explicit_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_support, [],
                       support_tree_body).

support_tree_body(Registry, _Root, Tools, _Experts, Project, _Files) :-
    % Mandatory support dependency missing -> partial closure, incomplete.
    install_sensor(Registry, Project, lexical,
                   sensor_ok([observation(dep_obs, dependent_claim,
                                         lexical_index, lexical,
                                         origin_l,
                                         [support_refs-[base_obs]], _)])),
    tool_answer(Tools,
                retrieval_request{need:needs_base,
                                  query_class:lexical},
                MissingSupport),
    assertion(MissingSupport.status == incomplete),
    assertion(MissingSupport.support_closure == partial),
    assertion(memberchk(unsupported_evidence(base_obs),
                        MissingSupport.gaps)),
    MissingSupport.receipt.mandatory_support_dependencies = [Dependency1],
    assertion(Dependency1.evidence ==
               retrieval_evidence(lexical, lexical_index, dep_obs)),
    assertion(Dependency1.refs == [base_obs]),
    assertion(Dependency1.missing == [base_obs]),
    % Adding the mandatory base observation closes support; support closure
    % is independent of bounded search coverage.
    retrieval_attempt_reset(Registry, Project),
    install_sensor(Registry, Project, lexical,
                   sensor_ok([observation(dep_obs, dependent_claim,
                                         lexical_index, lexical,
                                         origin_l,
                                         [support_refs-[base_obs]], _),
                              observation(base_obs, base_claim,
                                         lexical_index, lexical,
                                         origin_l, [], _)],
                             bounded_structural, [])),
    tool_answer(Tools,
                retrieval_request{need:with_base,
                                  query_class:lexical},
                ClosedSupport),
    assertion(ClosedSupport.status == satisfied),
    assertion(ClosedSupport.support_closure == closed),
    assertion(ClosedSupport.search_coverage == bounded_structural),
    assertion(ClosedSupport.receipt.mandatory_support_dependencies = [_]),
    % Suspicious integrity is candidate quarantine, never semantic false and
    % never counted as opposition or support.
    retrieval_attempt_reset(Registry, Project),
    install_sensor(Registry, Project, lexical,
                   sensor_ok([observation(poisoned, poisoned_claim,
                                         lexical_index, lexical,
                                         origin_p,
                                         [integrity-suspicious], _)])),
    tool_answer(Tools,
                retrieval_request{need:poisoned_source,
                                  query_class:lexical},
                Poisoned),
    assertion(Poisoned.status == candidate_only),
    evidence_of_kind(Poisoned.evidence, candidate, [Candidate]),
    assertion(Candidate.claim == poisoned_claim),
    assertion(Candidate.authoritative == false),
    assertion(memberchk(poisoning_suspicion(Candidate.id), Poisoned.gaps)),
    assertion(Poisoned.opposition_coverage ==
               searched_bounded_none_found),
    % Backend error is explicit degraded/partial evidence, not implicit LLM
    % fallback; no model calls.
    retrieval_attempt_reset(Registry, Project),
    install_sensor(Registry, Project, lexical,
                   sensor_ok([], heuristic, [backend_timeout(fixture)])),
    tool_answer(Tools,
                retrieval_request{need:backend_down,
                                  query_class:lexical},
                BackendDown),
    assertion(BackendDown.status == incomplete),
    assertion(BackendDown.search_coverage == partial_backend),
    assertion(BackendDown.support_closure == resource_limited),
    assertion(memberchk(backend_error(lexical, backend_timeout(fixture)),
                        BackendDown.gaps)),
    assertion(BackendDown.attempt.provider_invoked == true),
    % Invalid observation metadata can never self-set trust/pin/mandatory.
    retrieval_attempt_reset(Registry, Project),
    install_sensor(Registry, Project, lexical,
                   sensor_ok([_{id:bad_meta,
                                claim:evil,
                                source:lexical_index,
                                source_class:lexical,
                                origin:origin_e,
                                freshness:current,
                                pin:true,
                                mandatory:true}])),
    tool_answer(Tools,
                retrieval_request{need:self_set_metadata,
                                  query_class:lexical},
                SelfSet),
    assertion(SelfSet.status == incomplete),
    evidence_of_kind(SelfSet.evidence, retrieved_observation, []),
    findall(Gap,
            ( member(Gap, SelfSet.gaps),
              functor(Gap, invalid_observation, 3)
            ),
            [invalid_observation(lexical, 1, _)]).

/* -------------------------------------------------------------------------
 * Bounded exhausted / no-progress state and fingerprint epochs
 * ---------------------------------------------------------------------- */

test(repeated_failed_retrieval_is_bounded_and_reaches_exhausted) :-
    with_kb_registry(repeated_failed_retrieval_is_bounded_and_reaches_exhausted_).

repeated_failed_retrieval_is_bounded_and_reaches_exhausted_(Registry, Root) :-
    register_project(Registry, retr_bounded, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( seed_graph_project(Registry, Project, Files),
          install_snapshot(Registry, Project, r1, complete, Files),
          install_sensor_redirect(Registry, Project),
          install_sensor(Registry, Project, vector, sensor_ok([])),
          project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(Tools, Experts, Registry, Project,
                                    [max_attempts(2)], ok(_)),
          Query = retrieval_request{need:no_results,
                                    query_class:conceptual},
          tool_answer(Tools, Query, First),
          assertion(First.status == missing),
          assertion(First.no_progress == false),
          assertion(First.attempt.attempt_number == 1),
          assertion(First.attempt.prior_failures == 0),
          assertion(First.attempt.exhausted == false),
          assertion(First.attempt.provider_invoked == true),
          assertion(provider_call_count(Registry, Project, vector, 1)),
          evidence_of_kind(First.evidence, missing, [_]),
          assertion(memberchk(no_evidence, First.gaps)),
          tool_answer(Tools, Query, Second),
          assertion(Second.status == missing),
          assertion(Second.no_progress == true),
          assertion(Second.attempt.attempt_number == 2),
          assertion(Second.attempt.prior_failures == 1),
          assertion(Second.attempt.exhausted == false),
          assertion(provider_call_count(Registry, Project, vector, 2)),
          tool_answer(Tools, Query, Third),
          assertion(Third.status == exhausted),
          assertion(Third.no_progress == true),
          assertion(Third.attempt.attempt_number == 3),
          assertion(Third.attempt.prior_failures == 2),
          assertion(Third.attempt.exhausted == true),
          assertion(Third.attempt.provider_invoked == false),
          assertion(Third.reason == retrieval_budget_exhausted(2, 2)),
          assertion(provider_call_count(Registry, Project, vector, 2)),
          gap_of_kind(Third.gaps, retrieval_budget_exhausted,
                      [retrieval_budget_exhausted(2, 2)]),
          assertion(Third.support_closure == resource_limited),
          assertion(Third.search_coverage == unknown),
          assertion(Third.receipt.support_closure == resource_limited),
          assertion(Third.receipt.search_coverage == unknown),
          assertion(Third.receipt.opposition_coverage == not_sought),
          assertion(Third.receipt.unresolved_frontier == Third.gaps),
          assertion(Third.receipt.fingerprint == Third.plan_fingerprint),
          % Advisory strategy statistics are stored separately from evidence.
          retrieval_attempt_stats(Registry, Project, Stats),
          assertion(length(Stats, 1)),
          Stats = [Stat],
          assertion(Stat.failures == 2),
          assertion(Stat.last_status == missing),
          assertion(Stat.last_strategy == vector),
          % Snapshot revision belongs to the plan fingerprint: a new snapshot
          % epoch is a new attempt lineage.
          install_snapshot(Registry, Project, r2, complete, Files),
          tool_answer(Tools, Query, FreshEpoch),
          assertion(FreshEpoch.attempt.attempt_number == 1),
          assertion(FreshEpoch.attempt.prior_failures == 0),
          assertion(FreshEpoch.attempt.exhausted == false),
          assertion(FreshEpoch.plan_fingerprint.snapshot_revision == r2),
          assertion(provider_call_count(Registry, Project, vector, 3))
        ),
        ( cleanup_project_providers(Registry, Project),
          expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

test(attempt_ledger_is_shared_across_bindings_and_isolated_by_epoch) :-
    with_kb_registry(attempt_ledger_is_shared_across_bindings_and_isolated_by_epoch_).

attempt_ledger_is_shared_across_bindings_and_isolated_by_epoch_(Registry, Root) :-
    register_project(Registry, retr_ledger_a, ProjectA),
    register_project(Registry, retr_ledger_b, ProjectB),
    seed_graph_project(Registry, ProjectA, FilesA),
    seed_graph_project(Registry, ProjectB, FilesB),
    install_snapshot(Registry, ProjectA, rA1, complete, FilesA),
    install_snapshot(Registry, ProjectB, rB1, complete, FilesB),
    tool_registry_create(ToolsA1),
    expert_registry_create([], ExpertsA1),
    tool_registry_create(ToolsA2),
    expert_registry_create([], ExpertsA2),
    tool_registry_create(ToolsB),
    expert_registry_create([], ExpertsB),
    setup_call_cleanup(
        true,
        ( install_sensor_redirect(Registry, ProjectA),
          install_sensor_redirect(Registry, ProjectB),
          install_sensor(Registry, ProjectA, vector, sensor_ok([])),
          install_sensor(Registry, ProjectB, vector,
                         sensor_ok([observation(b_obs, b_claim,
                                               vector_b, vector,
                                               origin_b, [], _)])),
          project_kb_expert_register(ToolsA1, ExpertsA1, Registry, ProjectA,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(ToolsA1, ExpertsA1, Registry, ProjectA,
                                    [max_attempts(2)], ok(_)),
          project_kb_expert_register(ToolsA2, ExpertsA2, Registry, ProjectA,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(ToolsA2, ExpertsA2, Registry, ProjectA,
                                    [max_attempts(2)], ok(_)),
          project_kb_expert_register(ToolsB, ExpertsB, Registry, ProjectB,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(ToolsB, ExpertsB, Registry, ProjectB,
                                    [max_attempts(2)], ok(_)),
          Query = retrieval_request{need:shared_failure,
                                    query_class:conceptual},
          tool_answer(ToolsA1, Query, A1),
          assertion(A1.status == missing),
          assertion(A1.attempt.attempt_number == 1),
          assertion(A1.attempt.prior_failures == 0),
          assertion(A1.attempt.exhausted == false),
          assertion(provider_call_count(Registry, ProjectA, vector, 1)),
          % The advisory ledger is keyed by (Registry, Project, Fingerprint),
          % so a second expert binding for the same project shares failures.
          tool_answer(ToolsA2, Query, A2),
          assertion(A2.status == missing),
          assertion(A2.attempt.attempt_number == 2),
          assertion(A2.attempt.prior_failures == 1),
          assertion(A2.attempt.exhausted == false),
          assertion(A2.attempt.provider_invoked == true),
          tool_answer(ToolsA1, Query, A3),
          assertion(A3.status == exhausted),
          assertion(A3.attempt.attempt_number == 3),
          assertion(A3.attempt.prior_failures == 2),
          assertion(A3.attempt.exhausted == true),
          assertion(A3.attempt.provider_invoked == false),
          assertion(A3.reason == retrieval_budget_exhausted(2, 2)),
          assertion(A3.support_closure == resource_limited),
          assertion(A3.search_coverage == unknown),
          assertion(A3.receipt.support_closure == resource_limited),
          assertion(A3.receipt.search_coverage == unknown),
          assertion(A3.receipt.opposition_coverage == not_sought),
          assertion(A3.receipt.unresolved_frontier == A3.gaps),
          assertion(A3.receipt.fingerprint == A3.plan_fingerprint),
          assertion(provider_call_count(Registry, ProjectA, vector, 2)),
          retrieval_attempt_stats(Registry, ProjectA, StatsA),
          assertion(length(StatsA, 1)),
          StatsA = [StatA],
          assertion(StatA.failures == 2),
          assertion(StatA.last_status == missing),
          assertion(StatA.last_strategy == vector),
          % A different project is a different fingerprint epoch: the same
          % request succeeds without inheriting ProjectA exhaustion.
          tool_answer(ToolsB, Query, B1),
          assertion(B1.status == satisfied),
          assertion(B1.attempt.attempt_number == 1),
          assertion(B1.attempt.prior_failures == 0),
          assertion(B1.attempt.exhausted == false),
          assertion(B1.attempt.provider_invoked == true),
          assertion(B1.plan_fingerprint.project == ProjectB),
          assertion(B1.support_closure == closed),
          assertion(B1.search_coverage == heuristic),
          assertion(B1.receipt.support_closure == closed),
          assertion(B1.receipt.search_coverage == heuristic),
          evidence_of_kind(B1.evidence, retrieved_observation, [BRec]),
          assertion(BRec.claim == b_claim),
          assertion(provider_call_count(Registry, ProjectB, vector, 1)),
          retrieval_attempt_stats(Registry, ProjectB, []),
          % A new snapshot epoch on ProjectA also yields a fresh lineage and
          % permits a successful post-exhaustion retry with honest receipt.
          install_snapshot(Registry, ProjectA, rA2, complete, FilesA),
          install_sensor(Registry, ProjectA, vector,
                         sensor_ok([observation(a2_obs, a2_claim,
                                               vector_a2, vector,
                                               origin_a2, [], _)])),
          tool_answer(ToolsA1, Query, A4),
          assertion(A4.status == satisfied),
          assertion(A4.attempt.attempt_number == 1),
          assertion(A4.attempt.prior_failures == 0),
          assertion(A4.attempt.exhausted == false),
          assertion(A4.attempt.provider_invoked == true),
          assertion(A4.plan_fingerprint.snapshot_revision == rA2),
          assertion(A4.support_closure == closed),
          assertion(A4.search_coverage == heuristic),
          assertion(A4.receipt.support_closure == closed),
          assertion(A4.receipt.search_coverage == heuristic),
          evidence_of_kind(A4.evidence, retrieved_observation, [ARec]),
          assertion(ARec.claim == a2_claim),
          assertion(provider_call_count(Registry, ProjectA, vector, 3)),
          % Success clears only the matching fingerprint entry; the old
          % snapshot-epoch failure entry remains advisory until reset.
          retrieval_attempt_stats(Registry, ProjectA, StatsA4),
          assertion(length(StatsA4, 1)),
          StatsA4 = [StatAOld],
          assertion(StatAOld.failures == 2),
          assertion(StatAOld.fingerprint.snapshot_revision == rA1)
        ),
        ( cleanup_project_providers(Registry, ProjectA),
          cleanup_project_providers(Registry, ProjectB),
          expert_registry_destroy(ExpertsA1),
          tool_registry_destroy(ToolsA1),
          expert_registry_destroy(ExpertsA2),
          tool_registry_destroy(ToolsA2),
          expert_registry_destroy(ExpertsB),
          tool_registry_destroy(ToolsB)
        )
    ).

/* -------------------------------------------------------------------------
 * Optional model expansion: separately traced/metered, candidate only
 * ---------------------------------------------------------------------- */

test(optional_model_expansion_is_traced_metered_and_candidate_only) :-
    with_kb_registry(optional_model_expansion_is_traced_metered_and_candidate_only_).

optional_model_expansion_is_traced_metered_and_candidate_only_(Registry, Root) :-
    register_project(Registry, retr_expansion, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( seed_graph_project(Registry, Project, Files),
          install_snapshot(Registry, Project, r1, complete, Files),
          install_sensor_redirect(Registry, Project),
          install_sensor(Registry, Project, vector, sensor_ok([])),
          install_expansion(Registry, Project,
                            expansion_ok(
                                [_{id:exp1,
                                   claim:expanded_query,
                                   query:expanded_query,
                                   provenance:model_claim,
                                   detail:fallback}],
                                retrieval_usage{model_calls:1, cost:0.02},
                                expansion_trace_fixture)),
          project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(Tools, Experts, Registry, Project,
                                    [model_expansion(enabled)], ok(_)),
          tool_answer(Tools,
                      retrieval_request{need:missing_concept,
                                        query_class:conceptual},
                      Expanded),
          assertion(Expanded.status == candidate_only),
          assertion(Expanded.no_progress == false),
          assertion(Expanded.expansion_trace.enabled == true),
          assertion(Expanded.expansion_trace.invoked == true),
          assertion(Expanded.expansion_trace.reason == completed),
          assertion(Expanded.expansion_trace.candidate_only == true),
          assertion(Expanded.expansion_trace.usage.model_calls == 1),
          assertion(Expanded.expansion_trace.usage.cost =:= 0.02),
          assertion(Expanded.expansion_trace.trace == expansion_trace_fixture),
          assertion(expansion_call_count(Registry, Project, 1)),
          evidence_of_kind(Expanded.evidence, candidate, [ModelCandidate]),
          assertion(ModelCandidate.source_class == model_expansion),
          assertion(ModelCandidate.trust_class == candidate),
          assertion(ModelCandidate.authoritative == false),
          assertion(ModelCandidate.claim == expanded_query),
          assertion(ModelCandidate.provenance == model_claim),
          assertion(ModelCandidate.detail == fallback),
          evidence_of_kind(Expanded.evidence, corroborated, []),
          evidence_of_kind(Expanded.evidence, retrieved_observation, []),
          assertion(memberchk(model_expansion_candidate_only, Expanded.gaps)),
          % A satisfied project-KB need never invokes expansion even when enabled.
          tool_answer(Tools,
                      retrieval_request{need:helper,
                                        query_class:identifier,
                                        symbol:helper},
                      Satisfied),
          assertion(Satisfied.status == satisfied),
          assertion(Satisfied.expansion_trace.enabled == true),
          assertion(Satisfied.expansion_trace.invoked == false),
          assertion(Satisfied.expansion_trace.reason ==
                     authoritative_support_sufficient),
          assertion(Satisfied.expansion_trace.usage.model_calls == 0),
          assertion(expansion_call_count(Registry, Project, 1)),
          % Disabled by default: expansion provider is not called.
          retrieval_attempt_reset(Registry, Project),
          tool_registry_create(Tools2),
          expert_registry_create([], Experts2),
          project_kb_expert_register(Tools2, Experts2, Registry, Project,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(Tools2, Experts2, Registry, Project,
                                    [], ok(_)),
          tool_answer(Tools2,
                      retrieval_request{need:disabled_expansion,
                                        query_class:conceptual},
                      Disabled),
          assertion(Disabled.status == missing),
          assertion(Disabled.expansion_trace.enabled == false),
          assertion(Disabled.expansion_trace.invoked == false),
          assertion(Disabled.expansion_trace.reason == disabled),
          assertion(Disabled.expansion_trace.usage.model_calls == 0),
          assertion(expansion_call_count(Registry, Project, 1)),
          evidence_of_kind(Disabled.evidence, candidate, []),
          expert_registry_destroy(Experts2),
          tool_registry_destroy(Tools2)
        ),
        ( cleanup_project_providers(Registry, Project),
          expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

/* -------------------------------------------------------------------------
 * Backend-neutral seam, two-project/snapshot isolation, fail-closed input
 * ---------------------------------------------------------------------- */

test(sensor_seam_request_is_backend_neutral_and_preserves_backend_rank) :-
    with_kb_registry(sensor_seam_request_is_backend_neutral_and_preserves_backend_rank_).

sensor_seam_request_is_backend_neutral_and_preserves_backend_rank_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_seam, [],
                       sensor_seam_body).

sensor_seam_body(Registry, _Root, Tools, _Experts, Project, _Files) :-
    install_sensor(Registry, Project, vector,
                   sensor_ok([observation(ranked_obs, ranked_claim,
                                         backend_host, vector,
                                         origin_r,
                                         [backend_rank-_{backend:backend_host,
                                                         score:0.42}], _)],
                             heuristic, [])),
    tool_answer(Tools,
                retrieval_request{need:ranked,
                                  query_class:conceptual},
                Answer),
    assertion(Answer.status == satisfied),
    evidence_of_kind(Answer.evidence, retrieved_observation, [Record]),
    assertion(Record.backend_rank.backend == backend_host),
    assertion(Record.backend_rank.score =:= 0.42),
    % Backend rank is preserved as selection provenance, never warrant.
    assertion(Answer.receipt.selection_integrity.ranking_is_warrant == false),
    assertion(Answer.receipt.selection_integrity.fusion_is_warrant == false),
    assertion(Answer.receipt.selection_integrity
              .backend_disagreement_preserved == true),
    assertion(Record.rank_features.backend_rank.backend == backend_host),
    assertion(Record.rank_features.backend_rank.score =:= 0.42).

test(two_projects_and_snapshots_are_isolated) :-
    with_kb_registry(two_projects_and_snapshots_are_isolated_).

two_projects_and_snapshots_are_isolated_(Registry, Root) :-
    register_project(Registry, retr_a, ProjectA),
    register_project(Registry, retr_b, ProjectB),
    seed_file(Registry, ProjectA, file_a, "src/a.py",
              [definition(alpha, function, 0, 20)], FileA),
    seed_file(Registry, ProjectB, file_b, "src/b.py",
              [definition(beta, function, 0, 20)], FileB),
    install_snapshot(Registry, ProjectA, rA, complete, [FileA]),
    install_snapshot(Registry, ProjectB, rB, complete, [FileB]),
    tool_registry_create(ToolsA),
    expert_registry_create([], ExpertsA),
    tool_registry_create(ToolsB),
    expert_registry_create([], ExpertsB),
    setup_call_cleanup(
        true,
        ( install_sensor_redirect(Registry, ProjectA),
          install_sensor_redirect(Registry, ProjectB),
          install_sensor(Registry, ProjectA, vector,
                         sensor_ok([observation(obs_a, claim_a,
                                               vector_a, vector,
                                               origin_a, [], _)])),
          install_sensor(Registry, ProjectB, vector,
                         sensor_ok([observation(obs_b, claim_b,
                                               vector_b, vector,
                                               origin_b, [], _)])),
          project_kb_expert_register(ToolsA, ExpertsA, Registry, ProjectA,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(ToolsA, ExpertsA, Registry, ProjectA,
                                    [], ok(_)),
          project_kb_expert_register(ToolsB, ExpertsB, Registry, ProjectB,
                                     [root(Root)], ok(_)),
          retrieval_expert_register(ToolsB, ExpertsB, Registry, ProjectB,
                                    [], ok(_)),
          % Project KB isolation.
          tool_answer(ToolsA,
                      retrieval_request{need:alpha,
                                        query_class:identifier,
                                        symbol:alpha},
                      AExact),
          assertion(AExact.status == satisfied),
          assertion(AExact.world_model_cut.project == ProjectA),
          assertion(AExact.world_model_cut.snapshot_revision == rA),
          tool_answer(ToolsA,
                      retrieval_request{need:beta,
                                        query_class:identifier,
                                        symbol:beta},
                      CrossA),
          assertion(CrossA.project_kb_consultation.status == unresolved),
          % Sensor seam keyed by exact (Registry, Project) returns isolated data.
          tool_answer(ToolsA,
                      retrieval_request{need:a_concept,
                                        query_class:conceptual},
                      AVector),
          evidence_of_kind(AVector.evidence, retrieved_observation, [ARec]),
          assertion(ARec.claim == claim_a),
          assertion(ARec.snapshot_revision == none),
          assertion(AVector.world_model_cut.snapshot_revision == rA),
          tool_answer(ToolsB,
                      retrieval_request{need:b_concept,
                                        query_class:conceptual},
                      BVector),
          evidence_of_kind(BVector.evidence, retrieved_observation, [BRec]),
          assertion(BRec.claim == claim_b),
          assertion(BVector.world_model_cut.snapshot_revision == rB),
          % Cross-project snapshot rejected by project-KB expert; retrieval
          % preserves blocked consultation and does not silently answer.
          retractall(rlm_project_kb_expert:snapshot_provider(Registry,
                                                             ProjectA,
                                                             _)),
          snapshot_record(ProjectB, rWrong, complete, [FileB], SnapshotB),
          assertz(rlm_project_kb_expert:snapshot_provider(Registry,
                                                          ProjectA,
                                                          ok(SnapshotB))),
          tool_answer(ToolsA,
                      retrieval_request{need:alpha,
                                        query_class:identifier,
                                        symbol:alpha},
                      Mismatch),
          assertion(Mismatch.status \== satisfied),
          assertion(Mismatch.project_kb_consultation.status == blocked),
          assertion(Mismatch.project_kb_consultation.satisfied == false),
          assertion(memberchk(project_kb_blocked(project_mismatch),
                              Mismatch.gaps)),
          assertion(Mismatch.world_model_cut.snapshot_revision == none)
        ),
        ( cleanup_project_providers(Registry, ProjectA),
          cleanup_project_providers(Registry, ProjectB),
          expert_registry_destroy(ExpertsA),
          tool_registry_destroy(ToolsA),
          expert_registry_destroy(ExpertsB),
          tool_registry_destroy(ToolsB)
        )
    ).

test(model_input_is_closed_and_handler_revalidates) :-
    with_kb_registry(model_input_is_closed_and_handler_revalidates_).

model_input_is_closed_and_handler_revalidates_(Registry, Root) :-
    with_graph_binding(Registry, Root, retr_closed, [],
                       model_input_closed_body).

model_input_closed_body(_Registry, _Root, Tools, Experts, _Project, _Files) :-
    Query = retrieval_request{need:helper,
                              query_class:identifier,
                              symbol:helper},
    tool_invoke_execute(Tools,
                        [tool(retrieval_query)],
                        retrieval_query,
                        json{arguments:[Query], handler:evil},
                        [],
                        Result1),
    Result1.outcome = error(Error1),
    assertion(Error1.kind == schema_validation_failed),
    tool_invoke_execute(Tools,
                        [tool(retrieval_query)],
                        retrieval_query,
                        json{arguments:[retrieval_request{
                                            need:helper,
                                            query_class:identifier,
                                            symbol:helper,
                                            root:'/etc'}]},
                        [],
                        Result2),
    Result2.outcome = error(Error2),
    assertion(Error2.kind == schema_validation_failed),
    tool_invoke_execute(Tools,
                        [tool(retrieval_query)],
                        retrieval_query,
                        json{arguments:[retrieval_request{
                                            need:helper,
                                            query_class:identifier,
                                            symbol:helper,
                                            pin:true}]},
                        [],
                        Result3),
    Result3.outcome = error(Error3),
    assertion(Error3.kind == schema_validation_failed),
    % Handler itself re-validates closed data on direct expert invocation.
    expert_invoke(Experts,
                  retrieval_evidence,
                  retrieval_query(retrieval_request{
                      need:helper,
                      query_class:identifier,
                      symbol:helper,
                      root:'/etc'}),
                  expert_context{capabilities:[]},
                  Outcome4),
    Outcome4.status == succeeded,
    Answer4 = Outcome4.result,
    assertion(Answer4.status == blocked),
    assertion(Answer4.reason == invalid_request(unknown_fields([root]))),
    assertion(Answer4.request == none),
    expert_invoke(Experts,
                  retrieval_evidence,
                  retrieval_query(retrieval_request{
                      need:helper,
                      query_class:identifier}),
                  expert_context{capabilities:[]},
                  Outcome5),
    Outcome5.status == succeeded,
    Answer5 = Outcome5.result,
    assertion(Answer5.status == blocked),
    assertion(Answer5.reason ==
               invalid_request(missing_field(identifier, symbol))),
    assertion(Answer5.request == none),
    expert_invoke(Experts,
                  retrieval_evidence,
                  retrieval_query(retrieval_request{
                      need:helper,
                      query_class:eval}),
                  expert_context{capabilities:[]},
                  Outcome6),
    Outcome6.status == succeeded,
    Answer6 = Outcome6.result,
    assertion(Answer6.status == blocked),
    assertion(Answer6.reason == invalid_request(invalid_query_class(eval))),
    assertion(Answer6.request == none),
    % Unbound static handler and exception-path answers also never echo raw
    % model input into answer.request.
    rlm_retrieval_expert:retrieval_handler(
        retrieval_query(retrieval_request{need:helper,
                                          query_class:identifier,
                                          symbol:helper,
                                          root:'/etc'}),
        expert_context{capabilities:[]},
        UnboundOutcome),
    UnboundOutcome = succeeded(UnboundAnswer, []),
    assertion(UnboundAnswer.status == blocked),
    assertion(UnboundAnswer.reason == no_project_binding),
    assertion(UnboundAnswer.request == none),
    rlm_retrieval_expert:retrieval_handler(
        retrieval_binding(none, none, broken_policy),
        retrieval_query(Query),
        expert_context{capabilities:[]},
        ExceptionOutcome),
    ExceptionOutcome = succeeded(ExceptionAnswer, []),
    assertion(ExceptionAnswer.status == error),
    assertion(ExceptionAnswer.request == none),
    assertion(ExceptionAnswer.reason = internal_exception(_)).

test(missing_project_kb_expert_fails_closed_before_retrieval) :-
    with_kb_registry(missing_project_kb_expert_fails_closed_before_retrieval_).

missing_project_kb_expert_fails_closed_before_retrieval_(Registry, _Root) :-
    register_project(Registry, retr_no_kb, Project),
    seed_graph_project(Registry, Project, Files),
    install_snapshot(Registry, Project, r1, complete, Files),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( install_sensor_redirect(Registry, Project),
          install_sensor(Registry, Project, vector,
                         sensor_ok([observation(should_not_run, never,
                                               vector_index, vector,
                                               origin_v, [], _)])),
          retrieval_expert_register(Tools, Experts, Registry, Project,
                                    [], ok(_)),
          tool_answer(Tools,
                      retrieval_request{need:concept,
                                        query_class:conceptual},
                      Answer),
          assertion(Answer.status == blocked),
          assertion(Answer.reason ==
                     project_kb_unavailable(project_kb_not_registered)),
          assertion(provider_call_count(Registry, Project, vector, 0)),
          assertion(Answer.evidence == [])
        ),
        ( cleanup_project_providers(Registry, Project),
          expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

:- end_tests(rlm_retrieval_expert).
