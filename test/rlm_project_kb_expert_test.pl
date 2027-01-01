:- begin_tests(rlm_project_kb_expert).

:- use_module('../prolog/rlm_project_kb_expert').
:- use_module('../prolog/rlm_closed_data').
:- use_module('../prolog/rlm_expert').
:- use_module('../prolog/rlm_expert_tool').
:- use_module('../prolog/rlm_tool').
:- use_module('../prolog/rlm_plan').
:- use_module('../prolog/rlm_project_source').
:- use_module('../prolog/rlm_project_semantic').

/* -------------------------------------------------------------------------
 * Native-free fixture helpers
 *
 * The expert consumes the public #98 semantic query surface and the frozen
 * #99 snapshot seam.  These fixtures seed closed semantic observations for a
 * registered project and install a coherent snapshot provider, so the test
 * exercises the expert contract without requiring Tree-sitter grammars or a
 * second parser/index.
 * ---------------------------------------------------------------------- */

with_kb_registry(Goal) :-
    tmp_file(project_kb_expert, Root),
    make_directory_path(Root),
    project_source_registry_create(Registry),
    setup_call_cleanup(
        true,
        call(Goal, Registry, Root),
        ( retractall(rlm_project_kb_expert:snapshot_provider(Registry, _, _)),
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
    seed_specs(Specs,
               1,
               RegId,
               File,
               Project,
               FileRecord,
               Extraction).

seed_specs([], _, _, _, _, _, _).
seed_specs([Spec|Specs],
           Seq,
           RegId,
           File,
           Project,
           FileRecord,
           Extraction) :-
    seed_spec(Spec, Seq, RegId, File, Project, FileRecord, Extraction),
    Next is Seq + 1,
    seed_specs(Specs, Next, RegId, File, Project, FileRecord, Extraction).

seed_spec(definition(Name, Kind, Start, End),
          Seq,
          RegId,
          File,
          Project,
          FileRecord,
          Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    Symbol = project_symbol(Project, Name, Kind, Id),
    synthetic_provenance(FileRecord,
                                      File,
                                      Extraction,
                                      Start,
                                      End,
                                      definitions,
                                      Seq,
                                      Provenance),
    Observation = project_semantic_definition{
                      id:Id,
                      symbol:Symbol,
                      name:Name,
                      kind:Kind,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start,
                      end_byte:End,
                      start_point:point(0, Start),
                      end_point:point(0, End),
                      extraction:Extraction,
                      provenance:Provenance
                  },
    assertz(rlm_project_semantic:semantic_observation(RegId,
                                                      File,
                                                      Extraction,
                                                      Observation)).
seed_spec(reference(Name, Start, End),
          Seq,
          RegId,
          File,
          _Project,
          FileRecord,
          Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord,
                                      File,
                                      Extraction,
                                      Start,
                                      End,
                                      references,
                                      Seq,
                                      Provenance),
    Observation = project_semantic_reference{
                      id:Id,
                      name:Name,
                      kind:none,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start,
                      end_byte:End,
                      start_point:point(0, Start),
                      end_point:point(0, End),
                      extraction:Extraction,
                      provenance:Provenance
                  },
    assertz(rlm_project_semantic:semantic_observation(RegId,
                                                      File,
                                                      Extraction,
                                                      Observation)).
seed_spec(call(Callee, Start, End),
          Seq,
          RegId,
          File,
          _Project,
          FileRecord,
          Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord,
                                      File,
                                      Extraction,
                                      Start,
                                      End,
                                      calls,
                                      Seq,
                                      Provenance),
    Observation = project_semantic_call{
                      id:Id,
                      callee:Callee,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start,
                      end_byte:End,
                      start_point:point(0, Start),
                      end_point:point(0, End),
                      extraction:Extraction,
                      provenance:Provenance
                  },
    assertz(rlm_project_semantic:semantic_observation(RegId,
                                                      File,
                                                      Extraction,
                                                      Observation)).
seed_spec(import(Target, Alias, Start, End),
          Seq,
          RegId,
          File,
          _Project,
          FileRecord,
          Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord,
                                      File,
                                      Extraction,
                                      Start,
                                      End,
                                      imports,
                                      Seq,
                                      Provenance),
    Observation = project_semantic_import{
                      id:Id,
                      target:Target,
                      alias:Alias,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start,
                      end_byte:End,
                      start_point:point(0, Start),
                      end_point:point(0, End),
                      extraction:Extraction,
                      provenance:Provenance
                  },
    assertz(rlm_project_semantic:semantic_observation(RegId,
                                                      File,
                                                      Extraction,
                                                      Observation)).
seed_spec(export(Name, Start, End),
          Seq,
          RegId,
          File,
          _Project,
          FileRecord,
          Extraction) :-
    Id = semantic_observation(Extraction, Seq),
    synthetic_provenance(FileRecord,
                                      File,
                                      Extraction,
                                      Start,
                                      End,
                                      exports,
                                      Seq,
                                      Provenance),
    Observation = project_semantic_export{
                      id:Id,
                      name:Name,
                      node:syntax_node(Extraction, [Seq]),
                      start_byte:Start,
                      end_byte:End,
                      start_point:point(0, Start),
                      end_point:point(0, End),
                      extraction:Extraction,
                      provenance:Provenance
                  },
    assertz(rlm_project_semantic:semantic_observation(RegId,
                                                      File,
                                                      Extraction,
                                                      Observation)).

synthetic_provenance(FileRecord,
                     File,
                     Extraction,
                     Start,
                     End,
                     Purpose,
                     Seq,
                     Provenance) :-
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

install_snapshot_error(Registry, Project, Error) :-
    retractall(rlm_project_kb_expert:snapshot_provider(Registry, Project, _)),
    assertz(rlm_project_kb_expert:snapshot_provider(Registry,
                                                    Project,
                                                    error(Error))).

with_graph_binding(Registry, Root, ProjectId, Goal) :-
    register_project(Registry, ProjectId, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( seed_graph_project(Registry, Project, Files),
          install_snapshot(Registry, Project, r1, complete, Files),
          project_kb_expert_register(Tools,
                                     Experts,
                                     Registry,
                                     Project,
                                     [root(Root)],
                                     ok(_)),
          call(Goal, Registry, Root, Tools, Experts, Project, Files)
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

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

invoke_tool(Tools, Capabilities, Query, Outcome) :-
    tool_invoke_execute(Tools,
                        Capabilities,
                        project_kb_query,
                        json{arguments:[Query]},
                        [],
                        Result),
    Outcome = Result.outcome.

tool_answer(Tools, Query, Answer) :-
    invoke_tool(Tools, [tool(project_kb_query)], Query, ok(Execution)),
    Value = Execution.value,
    get_dict(status, Value, succeeded),
    get_dict(result, Value, Answer),
    get_dict(usage, Value, Usage),
    Usage.model_calls =:= 0.

/* -------------------------------------------------------------------------
 * Contract, registration, schema
 * ---------------------------------------------------------------------- */

test(contract_is_deterministic_read_only_project_knowledge) :-
    expert_contract(Contract),
    assertion(Contract.id == project_knowledge),
    assertion(Contract.accepts == [project_kb/1]),
    assertion(Contract.effects == []),
    assertion(Contract.fallback == none),
    assertion(Contract.requires == []),
    assertion(Contract.child_policy == never),
    assertion(callable(Contract.handler)),
    assertion(\+ predicate_property(rlm_project_kb_expert:_,
                                    imported_from(rlm_chain))),
    assertion(\+ predicate_property(rlm_project_kb_expert:_,
                                    imported_from(rlm_completion))),
    assertion(\+ predicate_property(rlm_project_kb_expert:_,
                                    imported_from(rlm_openai_compatible))).

test(registration_projects_closed_tool_schema) :-
    with_kb_registry(registration_projects_closed_tool_schema_).

registration_projects_closed_tool_schema_(Registry, Root) :-
    register_project(Registry, kb_schema, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(_)),
          tool_discover(Tools, [Schema]),
          assertion(Schema.name == project_kb_query),
          assertion(Schema.effect == read),
          assertion(Schema.capability == tool(project_kb_query)),
          assertion(Schema.requires == []),
          ArgumentSchema = Schema.arguments,
          assertion(ArgumentSchema.additional_properties == false),
          assertion(ArgumentSchema.required == [arguments]),
          ArraySchema = ArgumentSchema.properties.arguments,
          ItemSchema = ArraySchema.items,
          assertion(ItemSchema.additional_properties == false),
          assertion(ItemSchema.required == [op]),
          project_kb_query_ops(Ops),
          assertion(ItemSchema.properties.op.enum == Ops),
          forall(member(Field,
                        [symbol, kind, file, caller, target, requirement,
                         limit, cursor]),
                 assertion(get_dict(Field, ItemSchema.properties, _))),
          assertion(\+ get_dict(handler, Schema, _)),
          assertion(\+ get_dict(root, ItemSchema.properties, _)),
          assertion(\+ get_dict(registry, ItemSchema.properties, _)),
          assertion(\+ get_dict(capability, ItemSchema.properties, _))
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

test(registration_binds_root_and_rejects_invalid_options) :-
    with_kb_registry(registration_binds_root_and_rejects_invalid_options_).

registration_binds_root_and_rejects_invalid_options_(Registry, Root) :-
    register_project(Registry, kb_reg_opts, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(Registration)),
          assertion(Registration.root == Root),
          assertion(Registration.project == Project),
          assertion(Registration.tool == project_kb_query),
          tool_registry_create(Tools2),
          expert_registry_create([], Experts2),
          project_kb_expert_register(Tools2, Experts2, Registry, Project,
                                     [bogus(option)],
                                     error(Error1)),
          assertion(Error1.kind == registration_failed),
          assertion(Error1.detail == invalid_option(bogus(option))),
          project_kb_expert_register(Tools2, Experts2, Registry, Project,
                                     [root(Root), root(Root)],
                                     error(Error2)),
          assertion(Error2.detail == duplicate_option(root)),
          tool_registry_destroy(Tools2),
          expert_registry_destroy(Experts2),
          project_source_project_register(Registry,
                                          project(kb_reg_meta_root),
                                          _{origin:test, project_root:Root},
                                          ok(project(MetaProject))),
          tool_registry_create(Tools3),
          expert_registry_create([], Experts3),
          project_kb_expert_register(Tools3, Experts3, Registry, MetaProject,
                                     [], ok(MetaRegistration)),
          assertion(MetaRegistration.root == Root),
          tool_registry_destroy(Tools3),
          expert_registry_destroy(Experts3)
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

echo_contract(Handler, Contract) :-
    Contract = expert_contract{id:echo,
                               version:1,
                               accepts:[echo/1],
                               produces:value,
                               specialties:[test],
                               requires:[],
                               observations:[],
                               effects:[],
                               fallback:none,
                               child_policy:never,
                               limits:expert_limits{},
                               handler:Handler}.

echo_handler(echo(X), _, succeeded(X, [])).

test(tool_projection_failure_preflights_without_bumping_generation) :-
    with_kb_registry(tool_projection_failure_preflights_without_bumping_generation_).

tool_projection_failure_preflights_without_bumping_generation_(Registry, Root) :-
    register_project(Registry, kb_dup_tool, Project),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( echo_contract(plunit_rlm_project_kb_expert:echo_handler, SiblingContract),
          expert_register(Experts, SiblingContract, ok(_)),
          SiblingProjection = expert_tool{
                                 name:project_kb_query,
                                 goal:echo/1,
                                 description:"Sibling projected tool",
                                 limits:limits{}
                             },
          expert_tool_register(Tools,
                               Experts,
                               echo,
                               SiblingProjection,
                               ok(_)),
          expert_registry_generation(Experts, GenerationBefore),
          project_kb_expert_register(Tools,
                                     Experts,
                                     Registry,
                                     Project,
                                     [root(Root)],
                                     error(Error)),
          assertion(Error.kind == tool_registration_failed),
          expert_registry_generation(Experts, GenerationAfter),
          assertion(GenerationAfter =:= GenerationBefore),
          expert_lookup(Experts, project_knowledge, LookupOutcome),
          get_dict(status, LookupOutcome, error),
          get_dict(error, LookupOutcome, not_registered(project_knowledge)),
          tool_invoke_execute(Tools,
                              [tool(project_kb_query)],
                              project_kb_query,
                              json{arguments:[hello]},
                              [],
                              Result),
          Result.outcome = ok(Execution),
          get_dict(status, Execution.value, succeeded),
          assertion(Execution.value.result == hello)
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

test(arguments_schema_supplied_is_published_verbatim) :-
    expert_registry_create([], Experts),
    tool_registry_create(Tools),
    setup_call_cleanup(
        true,
        ( echo_contract(plunit_rlm_project_kb_expert:echo_handler, Contract),
          expert_register(Experts, Contract, ok(_)),
          Supplied = _{type:object,
                       required:[arguments],
                       additional_properties:false,
                       properties:_{
                           arguments:_{
                               type:array,
                               description:"Verbatim echo arguments",
                               items:_{
                                   type:object,
                                   additional_properties:false,
                                   required:[value],
                                   properties:_{
                                       value:_{type:string}
                                   },
                                   title:"EchoArgument"
                               }
                           }
                       }},
          Projection = expert_tool{
                           name:echo_schema_tool,
                           goal:echo/1,
                           description:"Echo with supplied schema",
                           arguments_schema:Supplied,
                           limits:limits{}
                       },
          closed_data_normalize(Supplied, NormalizedSupplied),
          expert_tool_register(Tools, Experts, echo, Projection, ok(_)),
          tool_lookup(Tools, echo_schema_tool, ok(ToolSchema)),
          assertion(ToolSchema.arguments == NormalizedSupplied),
          tool_discover(Tools, [Discovered]),
          assertion(Discovered.arguments == NormalizedSupplied)
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

test(arguments_schema_non_dict_fails_closed) :-
    expert_registry_create([], Experts),
    tool_registry_create(Tools),
    setup_call_cleanup(
        true,
        ( echo_contract(plunit_rlm_project_kb_expert:echo_handler, Contract),
          expert_register(Experts, Contract, ok(_)),
          Projection = expert_tool{
                           name:echo_bad_schema_tool,
                           goal:echo/1,
                           description:"Echo with invalid schema",
                           arguments_schema:[not_a_dict],
                           limits:limits{}
                       },
          expert_tool_register(Tools, Experts, echo, Projection, error(Error)),
          assertion(Error.kind == invalid_projection),
          tool_discover(Tools, [])
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

/* -------------------------------------------------------------------------
 * Model-tool invocation: direct and typed-plan paths
 * ---------------------------------------------------------------------- */

test(direct_tool_invocation_resolves_symbol_with_zero_model_calls) :-
    with_kb_registry(direct_tool_invocation_resolves_symbol_with_zero_model_calls_).

direct_tool_invocation_resolves_symbol_with_zero_model_calls_(Registry, Root) :-
    with_graph_binding(Registry, Root, kb_resolve,
                       direct_tool_invocation_body).

direct_tool_invocation_body(_Registry, _Root, Tools, Experts, _Project, _Files) :-
    tool_answer(Tools,
                project_query{op:resolve_symbol, symbol:helper},
                Answer),
    assertion(Answer.status == resolved),
    assertion(Answer.freshness == current),
    assertion(Answer.coherence == complete),
    assertion(Answer.snapshot_revision == r1),
    assertion(Answer.truncated == false),
    Answer.matches = [Match],
    assertion(Match.name == helper),
    assertion(Match.kind == function),
    assertion(Match.path == 'src/mid.py'),
    assertion(Match.span == source_span{file:'src/mid.py',
                                        start_byte:0,
                                        end_byte:40}),
    assertion(Match.symbol_ref == symbol_ref{name:helper,
                                              kind:function,
                                              occurrence:definition}),
    assertion(Match.provenance.pack_purpose == definitions),
    assertion(Match.provenance.content_hash == fixture_content_hash),
    expert_invocations(Experts, Events),
    findall(Status,
            ( member(Event, Events),
              get_dict(status, Event, Status)
            ),
            Statuses),
    assertion(memberchk(succeeded, Statuses)).

test(typed_plan_tool_path_preserves_result_contract) :-
    with_kb_registry(typed_plan_tool_path_preserves_result_contract_).

typed_plan_tool_path_preserves_result_contract_(Registry, Root) :-
    with_graph_binding(Registry, Root, kb_plan,
                       typed_plan_tool_path_preserves_result_contract_body).

typed_plan_tool_path_preserves_result_contract_body(_Registry,
                                                    _Root,
                                                    Tools,
                                                    Experts,
                                                    _Project,
                                                    _Files) :-
    tool_registry_runtime_tools(Tools,
                                [tool(project_kb_query)],
                                [tool(project_kb_query, Handler)]),
    Query = project_query{op:dependencies, file:'src/app.py'},
    Plan = plan([tool(project_kb_query,
                      literal(json{arguments:[Query]}),
                      answer),
                 final(var(answer))]),
    Options = [tools([tool(project_kb_query, Handler)])],
    plan_run(Plan,
             [tool(project_kb_query)],
             Options,
             _{},
             ok(Result)),
    Envelope = Result.value,
    get_dict(value, Envelope, Execution),
    get_dict(status, Execution, succeeded),
    get_dict(result, Execution, Answer),
    get_dict(usage, Execution, Usage),
    assertion(Usage.model_calls =:= 0),
    assertion(Answer.status == resolved),
    assertion(Answer.snapshot_revision == r1),
    assertion(Answer.freshness == current),
    assertion(Answer.coherence == complete),
    findall(Target,
            ( member(Rec, Answer.dependency_path),
              Target = Rec.to_path
            ),
            Targets),
    assertion(memberchk('src/mid.py', Targets)),
    assertion(memberchk('src/leaf.py', Targets)),
    expert_invocations(Experts, Events),
    assertion(Events \== []).

/* -------------------------------------------------------------------------
 * Resolution states and freshness
 * ---------------------------------------------------------------------- */

test(ambiguous_unresolved_external_and_incomplete_remain_explicit) :-
    with_kb_registry(ambiguous_unresolved_external_and_incomplete_remain_explicit_).

ambiguous_unresolved_external_and_incomplete_remain_explicit_(Registry, Root) :-
    with_graph_binding(Registry,
                       Root,
                       kb_states,
                       ambiguous_unresolved_external_and_incomplete_body).

ambiguous_unresolved_external_and_incomplete_body(Registry,
                                                  _Root,
                                                  Tools,
                                                  _Experts,
                                                  Project,
                                                  Files) :-
    tool_answer(Tools,
                project_query{op:resolve_symbol, symbol:dup},
                Ambiguous),
    assertion(Ambiguous.status == ambiguous),
    assertion(length(Ambiguous.matches, 2)),
    tool_answer(Tools,
                project_query{op:resolve_symbol, symbol:missing},
                Unresolved),
    assertion(Unresolved.status == unresolved),
    assertion(Unresolved.matches == []),
    tool_answer(Tools,
                project_query{op:imports, target:'os'},
                External),
    assertion(External.status == external),
    External.matches = [ExternalImport],
    assertion(ExternalImport.target == os),
    assertion(ExternalImport.resolution == external),
    tool_answer(Tools,
                project_query{op:imports, target:'./src/mid.py'},
                Internal),
    assertion(Internal.status == resolved),
    Internal.matches = [InternalImport],
    assertion(InternalImport.resolution == resolved),
    register_file(Registry, Project, pending, "src/pending.py", PendingFile),
    tool_answer(Tools,
                project_query{op:resolve_symbol, symbol:still_missing},
                Incomplete),
    assertion(Incomplete.status == incomplete),
    assertion(Incomplete.matches == []),
    assertion(Incomplete.reason == missing_files([PendingFile])),
    tool_answer(Tools,
                project_query{op:resolve_symbol, symbol:helper},
                StillResolved),
    assertion(StillResolved.status == resolved),
    length(Files, 3).

test(stale_partial_missing_snapshot_never_answers_current_queries) :-
    with_kb_registry(stale_partial_missing_snapshot_never_answers_current_queries_).

stale_partial_missing_snapshot_never_answers_current_queries_(Registry, Root) :-
    with_graph_binding(Registry,
                       Root,
                       kb_stale,
                       stale_partial_missing_snapshot_body).

stale_partial_missing_snapshot_body(Registry, _Root, Tools, _Experts, Project, Files) :-
    StaleCoherence = partial(stale([source_file(Project, mid)]),
                             unindexed([]),
                             pending([]),
                             failed([])),
    install_snapshot(Registry, Project, r2, StaleCoherence, Files),
    tool_answer(Tools,
                project_query{op:resolve_symbol, symbol:helper},
                Stale),
    assertion(Stale.status == stale),
    assertion(Stale.matches == []),
    assertion(Stale.freshness == stale),
    assertion(Stale.snapshot_revision == r2),
    assertion(Stale.coherence == StaleCoherence),
    PartialCoherence = partial(stale([]),
                               unindexed([source_file(Project, mid)]),
                               pending([]),
                               failed([])),
    install_snapshot(Registry, Project, r3, PartialCoherence, Files),
    tool_answer(Tools,
                project_query{op:definitions, symbol:helper},
                Incomplete),
    assertion(Incomplete.status == incomplete),
    assertion(Incomplete.definitions == []),
    assertion(Incomplete.freshness == incomplete),
    assertion(Incomplete.snapshot_revision == r3),
    assertion(Incomplete.coherence == PartialCoherence),
    retractall(rlm_project_kb_expert:snapshot_provider(Registry, Project, _)),
    tool_answer(Tools, project_query{op:state}, Blocked),
    assertion(Blocked.status == blocked),
    assertion(Blocked.matches == []),
    assertion(Blocked.freshness == unknown),
    assertion(Blocked.coherence == unknown),
    assertion(Blocked.snapshot_revision == none),
    Blocked.reason = snapshot_unavailable(BlockedSnapshotError),
    assertion(BlockedSnapshotError.kind == no_snapshot_provider),
    install_snapshot_error(Registry,
                           Project,
                           project_snapshot_error{kind:snapshot_io_error,
                                                  project:Project,
                                                  detail:fixture}),
    tool_answer(Tools,
                project_query{op:definitions, symbol:helper},
                Deferred),
    assertion(Deferred.status == blocked),
    assertion(Deferred.definitions == []),
    Deferred.reason = snapshot_unavailable(DeferredSnapshotError),
    assertion(DeferredSnapshotError.kind == snapshot_io_error),
    install_snapshot(Registry, Project, r2, StaleCoherence, Files),
    tool_answer(Tools, project_query{op:state}, StaleState),
    assertion(StaleState.status == stale),
    StaleState.matches = [StateRecord],
    assertion(StateRecord.revision == r2),
    assertion(StateRecord.coherence == StaleCoherence),
    assertion(StateRecord.file_count == 3).

/* -------------------------------------------------------------------------
 * Closed model input and fail-closed validation
 * ---------------------------------------------------------------------- */

test(model_input_is_closed_and_handler_revalidates) :-
    with_kb_registry(model_input_is_closed_and_handler_revalidates_).

model_input_is_closed_and_handler_revalidates_(Registry, Root) :-
    with_graph_binding(Registry,
                       Root,
                       kb_closed,
                       model_input_is_closed_and_handler_revalidates_body).

model_input_is_closed_and_handler_revalidates_body(_Registry,
                                                   _Root,
                                                   Tools,
                                                   Experts,
                                                   _Project,
                                                   _Files) :-
    Query = project_query{op:state},
    tool_invoke_execute(Tools,
                        [tool(project_kb_query)],
                        project_kb_query,
                        json{arguments:[Query], handler:evil},
                        [],
                        Result1),
    Result1.outcome = error(Error1),
    assertion(Error1.kind == schema_validation_failed),
    tool_invoke_execute(Tools,
                        [tool(project_kb_query)],
                        project_kb_query,
                        json{arguments:[project_query{op:state,
                                                      root:'/etc'}]},
                        [],
                        Result2),
    Result2.outcome = error(Error2),
    assertion(Error2.kind == schema_validation_failed),
    expert_invocations(Experts, []),
    expert_invoke(Experts,
                  project_knowledge,
                  project_kb(project_query{op:state, root:'/etc'}),
                  expert_context{capabilities:[]},
                  Outcome3),
    get_dict(status, Outcome3, Status3),
    get_dict(result, Outcome3, Answer3),
    assertion(Status3 == succeeded),
    assertion(Answer3.status == blocked),
    assertion(Answer3.reason == invalid_query(unknown_fields([root]))),
    expert_invoke(Experts,
                  project_knowledge,
                  project_kb(project_query{op:eval}),
                  expert_context{capabilities:[]},
                  Outcome4),
    get_dict(status, Outcome4, Status4),
    get_dict(result, Outcome4, Answer4),
    assertion(Status4 == succeeded),
    assertion(Answer4.status == blocked),
    assertion(Answer4.reason == invalid_query(unknown_op(eval))),
    expert_invoke(Experts,
                  project_knowledge,
                  project_kb(project_query{op:state, symbol:helper}),
                  expert_context{capabilities:[]},
                  Outcome5),
    get_dict(status, Outcome5, Status5),
    get_dict(result, Outcome5, Answer5),
    assertion(Status5 == succeeded),
    assertion(Answer5.status == blocked),
    assertion(Answer5.reason ==
               invalid_query(fields_not_allowed(state, [symbol]))),
    expert_invoke(Experts,
                  project_knowledge,
                  project_kb(project_query{op:resolve_symbol}),
                  expert_context{capabilities:[]},
                  Outcome6),
    get_dict(status, Outcome6, Status6),
    get_dict(result, Outcome6, Answer6),
    assertion(Status6 == succeeded),
    assertion(Answer6.status == blocked),
    assertion(Answer6.reason ==
               invalid_query(missing_field(resolve_symbol, symbol))),
    expert_invoke(Experts,
                  project_knowledge,
                  project_kb(project_query{op:why,
                                           symbol:helper,
                                           file:'src/mid.py'}),
                  expert_context{capabilities:[]},
                  Outcome7),
    get_dict(status, Outcome7, Status7),
    get_dict(result, Outcome7, Answer7),
    assertion(Status7 == succeeded),
    assertion(Answer7.status == blocked),
    assertion(Answer7.reason ==
               invalid_query(fields_not_allowed(why, [file]))).

/* -------------------------------------------------------------------------
 * Provenance, why, evidence, dependency closure, impact
 * ---------------------------------------------------------------------- */

test(provenance_why_evidence_dependency_closure_and_impact) :-
    with_kb_registry(provenance_why_evidence_dependency_closure_and_impact_).

provenance_why_evidence_dependency_closure_and_impact_(Registry, Root) :-
    with_graph_binding(Registry,
                       Root,
                       kb_prov,
                       provenance_why_evidence_dependency_closure_and_impact_body).

provenance_why_evidence_dependency_closure_and_impact_body(_Registry,
                                                           _Root,
                                                           Tools,
                                                           _Experts,
                                                           Project,
                                                           _Files) :-
    tool_answer(Tools,
                project_query{op:dependencies, file:'src/app.py'},
                Deps),
    assertion(Deps.status == resolved),
    assertion(Deps.dependency_path \== []),
    findall(Rec,
            ( member(Rec, Deps.dependency_path),
              Rec.to_path == 'src/leaf.py'
            ),
            LeafPaths),
    LeafPaths = [LeafPath],
    assertion(LeafPath.files == [source_file(Project, app),
                                 source_file(Project, mid),
                                 source_file(Project, leaf)]),
    assertion(LeafPath.paths == ['src/app.py', 'src/mid.py', 'src/leaf.py']),
    assertion(length(LeafPath.steps, 2)),
    forall(member(Step, LeafPath.steps),
           ( Support = Step.support,
             is_dict(Support),
             get_dict(target, Support, _),
             get_dict(observation, Support, _),
             assertion(Step.provenance.pack_purpose == imports),
             assertion(Step.from_path \== Step.to_path)
           )),
    tool_answer(Tools,
                project_query{op:why, symbol:helper},
                Why),
    assertion(Why.status == resolved),
    Why.provenance_path = [WhyDef, WhyProv, WhySnap],
    assertion(WhyDef.step_kind == definition),
    assertion(WhyDef.path == 'src/mid.py'),
    assertion(WhyDef.observation = semantic_observation(query_extraction(_, _), _)),
    assertion(WhyProv.step_kind == source_provenance),
    assertion(WhyProv.provenance.pack_purpose == definitions),
    assertion(WhySnap.step_kind == snapshot),
    assertion(WhySnap.revision == r1),
    assertion(WhySnap.source_digest == r1),
    Why.evidence = [WhyEvidence],
    assertion(WhyEvidence.kind == definition),
    assertion(WhyEvidence.snapshot_revision == r1),
    tool_answer(Tools,
                project_query{op:evidence,
                              symbol:helper,
                              requirement:req_helper},
                EvidenceAnswer),
    assertion(EvidenceAnswer.status == resolved),
    findall(Kind,
            ( member(Record, EvidenceAnswer.evidence),
              Kind = Record.kind
            ),
            EvidenceKinds),
    assertion(memberchk(definition, EvidenceKinds)),
    assertion(memberchk(reference, EvidenceKinds)),
    assertion(memberchk(call, EvidenceKinds)),
    forall(member(Record, EvidenceAnswer.evidence),
           ( assertion(Record.requirement == req_helper),
             assertion(Record.snapshot_revision == r1),
             assertion(Record.freshness == current),
             assertion(Record.provenance.pack_purpose \== none)
           )),
    tool_answer(Tools,
                project_query{op:exports, symbol:util},
                Exports),
    assertion(Exports.status == resolved),
    Exports.matches = [ExportMatch],
    assertion(ExportMatch.name == util),
    assertion(ExportMatch.path == 'src/leaf.py'),
    tool_answer(Tools,
                project_query{op:calls, symbol:helper},
                Calls),
    assertion(Calls.status == resolved),
    Calls.matches = [CallMatch],
    assertion(CallMatch.callee == helper),
    assertion(CallMatch.caller == relay),
    assertion(CallMatch.path == 'src/app.py'),
    tool_answer(Tools,
                project_query{op:impact, symbol:helper},
                Impact),
    assertion(Impact.status == resolved),
    findall(Kind,
            ( member(Match, Impact.matches),
              Kind = Match.impact_kind
            ),
            ImpactKinds),
    assertion(memberchk(target, ImpactKinds)),
    assertion(memberchk(reference, ImpactKinds)),
    assertion(memberchk(call, ImpactKinds)),
    assertion(memberchk(transitive_caller, ImpactKinds)),
    assertion(memberchk(importer, ImpactKinds)),
    findall(Chain,
            ( member(Match, Impact.matches),
              Match.impact_kind == transitive_caller,
              Chain = Match.chain
            ),
            Chains),
    assertion(Chains == [[answer, relay, helper]]),
    findall(Importer,
            ( member(Match, Impact.matches),
              Match.impact_kind == importer,
              Importer = Match.dependency_path
            ),
            Importers),
    Importers = [ImporterPath],
    assertion(ImporterPath.from_path == 'src/app.py'),
    assertion(ImporterPath.to_path == 'src/mid.py'),
    tool_answer(Tools, project_query{op:state}, State),
    assertion(State.status == resolved),
    State.matches = [StateRecord],
    assertion(StateRecord.project == Project),
    assertion(StateRecord.revision == r1),
    assertion(StateRecord.coherence == complete),
    assertion(StateRecord.file_count == 3).

test(bounded_results_report_truncation_and_cursor) :-
    with_kb_registry(bounded_results_report_truncation_and_cursor_).

bounded_results_report_truncation_and_cursor_(Registry, Root) :-
    with_graph_binding(Registry, Root, kb_page, bounded_results_body).

bounded_results_body(_Registry, _Root, Tools, _Experts, _Project, _Files) :-
    tool_answer(Tools,
                project_query{op:definitions, limit:2, cursor:0},
                Page1),
    assertion(Page1.status == resolved),
    assertion(Page1.truncated == true),
    assertion(Page1.next_cursor == 2),
    assertion(length(Page1.definitions, 2)),
    tool_answer(Tools,
                project_query{op:definitions, limit:2, cursor:2},
                Page2),
    assertion(Page2.truncated == true),
    assertion(Page2.next_cursor == 4),
    assertion(length(Page2.definitions, 2)),
    findall(Name,
            ( member(P, [Page1, Page2]),
              member(Def, P.definitions),
              Name = Def.name
            ),
            Names1,
            []),
    tool_answer(Tools,
                project_query{op:definitions, limit:200, cursor:0},
                Full),
    assertion(Full.truncated == false),
    assertion(\+ get_dict(next_cursor, Full, _)),
    assertion(length(Names1, 4)),
    assertion(length(Full.definitions, 6)).

/* -------------------------------------------------------------------------
 * Two-project isolation and deterministic supersession
 * ---------------------------------------------------------------------- */

test(two_projects_cannot_leak_facts) :-
    with_kb_registry(two_projects_cannot_leak_facts_).

two_projects_cannot_leak_facts_(Registry, Root) :-
    register_project(Registry, kb_a, ProjectA),
    register_project(Registry, kb_b, ProjectB),
    seed_file(Registry, ProjectA, dup_a, "src/dup_a.py",
              [definition(helper, function, 0, 20),
               definition(only_a, function, 30, 50)],
              FileA),
    seed_file(Registry, ProjectB, dup_b, "src/dup_b.py",
              [definition(helper, function, 0, 15),
               definition(only_b, function, 20, 40)],
              FileB),
    install_snapshot(Registry, ProjectA, rA, complete, [FileA]),
    install_snapshot(Registry, ProjectB, rB, complete, [FileB]),
    tool_registry_create(ToolsA),
    expert_registry_create([], ExpertsA),
    tool_registry_create(ToolsB),
    expert_registry_create([], ExpertsB),
    setup_call_cleanup(
        true,
        ( project_kb_expert_register(ToolsA, ExpertsA, Registry, ProjectA,
                                     [root(Root)], ok(_)),
          project_kb_expert_register(ToolsB, ExpertsB, Registry, ProjectB,
                                     [root(Root)], ok(_)),
          tool_answer(ToolsA,
                      project_query{op:definitions, symbol:helper},
                      DefsA),
          DefsA.definitions = [DefA],
          assertion(DefA.path == 'src/dup_a.py'),
          assertion(DefA.span.start_byte == 0),
          tool_answer(ToolsB,
                      project_query{op:definitions, symbol:helper},
                      DefsB),
          DefsB.definitions = [DefB],
          assertion(DefB.path == 'src/dup_b.py'),
          assertion(DefB.span.start_byte == 0),
          tool_answer(ToolsA,
                      project_query{op:resolve_symbol, symbol:only_b},
                      CrossA),
          assertion(CrossA.status == unresolved),
          tool_answer(ToolsA, project_query{op:state}, StateA),
          StateA.matches = [StateRecA],
          assertion(StateRecA.revision == rA),
          tool_answer(ToolsB, project_query{op:state}, StateB),
          StateB.matches = [StateRecB],
          assertion(StateRecB.revision == rB),
          retractall(rlm_project_kb_expert:snapshot_provider(Registry,
                                                             ProjectA,
                                                             _)),
          snapshot_record(ProjectB, rWrong, complete, [FileB], SnapshotB),
          assertz(rlm_project_kb_expert:snapshot_provider(Registry,
                                                          ProjectA,
                                                          ok(SnapshotB))),
          tool_answer(ToolsA, project_query{op:state}, Mismatch),
          assertion(Mismatch.status == blocked),
          assertion(Mismatch.matches == []),
          assertion(Mismatch.reason == project_mismatch),
          assertion(Mismatch.snapshot_revision == none)
        ),
        ( expert_registry_destroy(ExpertsA),
          tool_registry_destroy(ToolsA),
          expert_registry_destroy(ExpertsB),
          tool_registry_destroy(ToolsB)
        )
    ).

test(source_change_supersedes_affected_knowledge_deterministically) :-
    with_kb_registry(source_change_supersedes_affected_knowledge_deterministically_).

source_change_supersedes_affected_knowledge_deterministically_(Registry, Root) :-
    register_project(Registry, kb_change, Project),
    seed_file(Registry, Project, leaf, "src/leaf.py",
              [definition(helper, function, 0, 10)],
              LeafFile),
    install_snapshot(Registry, Project, r1, complete, [LeafFile]),
    tool_registry_create(Tools),
    expert_registry_create([], Experts),
    setup_call_cleanup(
        true,
        ( project_kb_expert_register(Tools, Experts, Registry, Project,
                                     [root(Root)], ok(_)),
          tool_answer(Tools,
                      project_query{op:resolve_symbol, symbol:helper},
                      Before),
          assertion(Before.status == resolved),
          Before.matches = [OldMatch],
          assertion(OldMatch.span.start_byte == 0),
          assertion(OldMatch.span.end_byte == 10),
          seed_extraction_version(Registry,
                                  LeafFile,
                                  2,
                                  [definition(helper, function, 20, 45)]),
          install_snapshot(Registry, Project, r2, complete, [LeafFile]),
          tool_answer(Tools,
                      project_query{op:resolve_symbol, symbol:helper},
                      After),
          assertion(After.status == resolved),
          assertion(After.snapshot_revision == r2),
          After.matches = [NewMatch],
          assertion(NewMatch.span.start_byte == 20),
          assertion(NewMatch.span.end_byte == 45),
          assertion(NewMatch.observation =
                     semantic_observation(query_extraction(LeafFile, 2), _))
        ),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

:- end_tests(rlm_project_kb_expert).
