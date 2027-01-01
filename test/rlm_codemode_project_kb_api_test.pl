:- begin_tests(rlm_codemode_project_kb_api).

:- use_module(library(filesex), [directory_file_path/3]).
:- use_module(library(readutil), [read_file_to_string/3]).

:- use_module('../prolog/rlm_codemode_project_kb_bridge').
:- use_module('../prolog/rlm_effect').
:- use_module('../prolog/rlm_expert').
:- use_module('../prolog/rlm_expert_tool').
:- use_module('../prolog/rlm_tool').

:- dynamic fixture_snapshot_outcome/3.
:- dynamic fixture_snapshot_calls/1.
:- dynamic fixture_query_outcome/2.
:- dynamic fixture_tool_calls/1.
:- dynamic fixture_received_query/1.
:- dynamic fixture_raw_read_calls/1.

:- prolog_load_context(directory, TestDirectory),
   assertz(codemode_test_directory(TestDirectory)).

/* -------------------------------------------------------------------------
 * Contract fixtures (declared in this test file, no upstream files)
 * ---------------------------------------------------------------------- */

ensure_fixture_snapshot_module :-
    (   current_predicate(codemode_project_kb_snapshot_fixture:project_kb_snapshot/3)
    ->  true
    ;   assertz((codemode_project_kb_snapshot_fixture:project_kb_snapshot(Registry, Project, Outcome) :-
                    plunit_rlm_codemode_project_kb_api:fixture_snapshot_call(
                        Registry, Project, Outcome))),
        export(codemode_project_kb_snapshot_fixture:project_kb_snapshot/3)
    ).

fixture_snapshot_call(Registry, Project, Outcome) :-
    retract(fixture_snapshot_calls(N0)),
    N is N0 + 1,
    assertz(fixture_snapshot_calls(N)),
    (   fixture_snapshot_outcome(Registry, Project, Outcome0)
    ->  (   Outcome0 = fixture_fault(Error)
        ->  throw(Error)
        ;   Outcome0 == fixture_failure
        ->  fail
        ;   Outcome = Outcome0
        )
    ;   Outcome = error(project_snapshot_error{
                          kind:no_fixture_snapshot,
                          registry:Registry,
                          project:Project
                      })
    ).

fixture_project_kb_handler(project_kb(Query), _Context, Outcome) :-
    retract(fixture_tool_calls(N0)),
    N is N0 + 1,
    assertz(fixture_tool_calls(N)),
    assertz(fixture_received_query(Query)),
    fixture_query_outcome(Query, Result),
    (   Result = fixture_fault(Error)
    ->  throw(Error)
    ;   Outcome = Result
    ).

fixture_raw_read_handler(Args, Result) :-
    retract(fixture_raw_read_calls(N0)),
    N is N0 + 1,
    assertz(fixture_raw_read_calls(N)),
    Result = json{path:Args.path,
                  content:"raw fixture content",
                  bytes:19,
                  truncated:false}.

reset_fixture_state :-
    ensure_fixture_snapshot_module,
    retractall(fixture_snapshot_outcome(_, _, _)),
    retractall(fixture_snapshot_calls(_)),
    assertz(fixture_snapshot_calls(0)),
    retractall(fixture_query_outcome(_, _)),
    retractall(fixture_tool_calls(_)),
    assertz(fixture_tool_calls(0)),
    retractall(fixture_received_query(_)),
    retractall(fixture_raw_read_calls(_)),
    assertz(fixture_raw_read_calls(0)).

fixture_expert_contract(Contract) :-
    Contract = expert_contract{
                   id: project_knowledge,
                   version: 1,
                   accepts: [project_kb/1],
                   produces: value,
                   specialties: [contract_test],
                   requires: [],
                   observations: [],
                   effects: [],
                   fallback: none,
                   child_policy: never,
                   limits: expert_limits{},
                   handler: plunit_rlm_codemode_project_kb_api:fixture_project_kb_handler
               }.

fixture_projection(Projection) :-
    Projection = expert_tool{
                     name: project_kb_query,
                     goal: project_kb/1,
                     description: "Fixture project-KB query tool",
                     limits: limits{time_limit: 1.0,
                                    max_output_bytes: 65536,
                                    inferences: 100000}
                 }.

register_fixture_project_kb_tool(Tools, Experts) :-
    expert_registry_create([], Experts),
    tool_registry_create(Tools),
    fixture_expert_contract(Contract),
    expert_register(Experts, Contract, ok(_)),
    fixture_projection(Projection),
    expert_tool_register(Tools, Experts, project_knowledge, Projection, ok(_)).

raw_read_schema(Schema) :-
    Schema = tool_schema{
                 name: project_read,
                 description: "Fixture raw read tool",
                 capability: tool(project_read),
                 effect: read,
                 arguments: _{type: object,
                              required: [path],
                              additional_properties: false,
                              properties: _{path: _{type: string}}},
                 result: _{type: any},
                 limits: tool_limits{time_limit: 1.0,
                                     max_output_bytes: 4096}
             }.

register_fixture_raw_read_tool(Tools) :-
    raw_read_schema(Schema),
    tool_register(Tools, Schema,
                  plunit_rlm_codemode_project_kb_api:fixture_raw_read_handler,
                  ok(_)).

query_tool_schema(Effect, Schema) :-
    Schema = tool_schema{
                 name: project_kb_query,
                 description: "Fixture project-KB query tool",
                 capability: tool(project_kb_query),
                 effect: Effect,
                 arguments: _{type: object,
                              required: [arguments],
                              additional_properties: false,
                              properties: _{arguments: _{type: array,
                                                         items: _{type: any}}}},
                 result: _{type: any},
                 limits: _{time_limit: 1.0, max_output_bytes: 4096}
             }.

fixture_approval_tool(_Args, json{ok: true}) :-
    retract(fixture_tool_calls(N0)),
    N is N0 + 1,
    assertz(fixture_tool_calls(N)).

fixture_failing_query_tool(_Args, _Value) :-
    fail.

with_test_effect_store(Goal) :-
    (   catch(rlm_effect_store_id(_), _, fail)
    ->  call(Goal)
    ;   tmp_file(rlm_codemode_project_kb_api_effect, File),
        setup_call_cleanup(
            rlm_effect_store_open(File),
            call(Goal),
            ( catch(rlm_effect_store_close, _, true),
              catch(delete_file(File), _, true)
            )
        )
    ).

with_failing_query_fixture(SnapshotOutcome, Goal) :-
    reset_fixture_state,
    assertz(fixture_snapshot_outcome(project_registry_fixture,
                                     project(demo),
                                     SnapshotOutcome)),
    setup_call_cleanup(
        ( tool_registry_create(Tools),
          query_tool_schema(read, Schema),
          tool_register(
              Tools,
              Schema,
              plunit_rlm_codemode_project_kb_api:fixture_failing_query_tool,
              ok(_))
        ),
        call(Goal, Tools),
        tool_registry_destroy(Tools)
    ).

with_approval_fixture(SnapshotOutcome, Goal) :-
    reset_fixture_state,
    assertz(fixture_snapshot_outcome(project_registry_fixture,
                                     project(demo),
                                     SnapshotOutcome)),
    with_test_effect_store(
        setup_call_cleanup(
            ( tool_registry_create(Tools),
              query_tool_schema(write, Schema),
              tool_register(Tools, Schema,
                            plunit_rlm_codemode_project_kb_api:fixture_approval_tool,
                            ok(_))
            ),
            call(Goal, Tools),
            tool_registry_destroy(Tools)
        )
    ).

with_contract_fixture(SnapshotOutcome, QueryOutcome, Goal) :-
    reset_fixture_state,
    assertz(fixture_snapshot_outcome(project_registry_fixture,
                                     project(demo),
                                     SnapshotOutcome)),
    (   QueryOutcome == none
    ->  true
    ;   assertz(fixture_query_outcome(_, QueryOutcome))
    ),
    register_fixture_project_kb_tool(Tools, Experts),
    register_fixture_raw_read_tool(Tools),
    setup_call_cleanup(
        true,
        call(Goal, Tools, Experts),
        ( expert_registry_destroy(Experts),
          tool_registry_destroy(Tools)
        )
    ).

make_context(Tools, Capabilities, Context) :-
    Context = codemode_project_kb_context{
                  tools: Tools,
                  capabilities: Capabilities,
                  project_registry: project_registry_fixture,
                  project: project(demo),
                  options: [],
                  snapshot_api: codemode_project_kb_snapshot_fixture
              }.

snapshot_fixture(Revision, Coherence, Snapshot) :-
    Snapshot = project_snapshot{
                   project: project(demo),
                   revision: Revision,
                   source_digest: digest_fixture,
                   parser_set: parser_set_fixture,
                   grammar_set: grammar_set_fixture,
                   pack_versions: pack_versions_fixture,
                   normalization_version: normalization_v1,
                   coherence: Coherence,
                   files: [source_file(project(demo), main)],
                   created_at: 1735689600
               }.

make_answer(Query, SnapshotRevision, Status, Freshness, Coherence, Answer) :-
    Answer = project_kb_answer{
                 query: Query,
                 status: Status,
                 matches: [project_match{name: foo,
                                         provenance: prov(fixture, 1)}],
                 provenance_path: [prov(fixture, path(1))],
                 snapshot: SnapshotRevision,
                 freshness: Freshness,
                 coherence: Coherence,
                 truncated: false
             }.

/* -------------------------------------------------------------------------
 * Snapshot pinning and contract pass-through
 * ---------------------------------------------------------------------- */

test(snapshot_request_pins_revision_and_preserves_partial_coherence, []) :-
    Coherence = partial(stale([source_file(project(demo), main)]),
                        unindexed([source_file(project(demo), util)]),
                        pending([source_file(project(demo), pending)]),
                        failed([source_file(project(demo), broken)])),
    snapshot_fixture(rev_snapshot_42, Coherence, Snapshot),
    with_contract_fixture(ok(Snapshot), none,
                          snapshot_body(Snapshot, Coherence)).

snapshot_body(Snapshot, Coherence, Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    Request = project_kb_request{op: snapshot},
    codemode_project_kb_request(Context, Request, Outcome),
    Outcome = ok(Result),
    assertion(Result.op == snapshot),
    assertion(Result.pinned_revision == rev_snapshot_42),
    assertion(Result.snapshot == Snapshot),
    assertion(Result.snapshot.coherence == Coherence),
    assertion(Result.tool_outcome == none),
    assertion(Result.tool_trace == none),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(query_pins_snapshot_and_preserves_provenance_freshness_coherence, []) :-
    snapshot_fixture(rev_query_7, complete, Snapshot),
    Query = project_query{op: definitions, symbol: foo},
    make_answer(Query, rev_query_7, resolved, current, complete, Answer),
    with_contract_fixture(ok(Snapshot),
                          succeeded(Answer, [prov(fixture, 1)]),
                          query_body(Snapshot, Query, Answer)).

query_body(Snapshot, Query, Answer, Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    Request = project_kb_request{op: query, query: Query},
    codemode_project_kb_request(Context, Request, Outcome),
    Outcome = ok(Result),
    assertion(Result.op == query),
    assertion(Result.pinned_revision == rev_query_7),
    assertion(Result.snapshot == Snapshot),
    Result.tool_outcome = ok(tool_execution{value: ExpertOutcome, trace: Trace}),
    assertion(ExpertOutcome.status == succeeded),
    assertion(ExpertOutcome.expert_id == project_knowledge),
    assertion(ExpertOutcome.result == Answer),
    assertion(ExpertOutcome.evidence == [prov(fixture, 1)]),
    assertion(ExpertOutcome.usage.model_calls == 0),
    assertion(Result.tool_trace == Trace),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(1)),
    assertion(fixture_received_query(Query)),
    assertion(fixture_raw_read_calls(0)).

test(stale_and_partial_outcomes_surface_unchanged, []) :-
    Coherence = partial(stale([source_file(project(demo), main)]),
                        unindexed([]),
                        pending([]),
                        failed([])),
    snapshot_fixture(rev_pinned_9, Coherence, Snapshot),
    Query = project_query{op: references, symbol: foo},
    make_answer(Query, rev_answer_stale, stale, stale, Coherence, Answer),
    with_contract_fixture(ok(Snapshot),
                          succeeded(Answer, [prov(fixture, stale)]),
                          stale_body(Snapshot, Coherence, Answer)).

stale_body(Snapshot, Coherence, Answer, Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    Request = project_kb_request{op: query, query: Answer.query},
    codemode_project_kb_request(Context, Request, Outcome),
    Outcome = ok(Result),
    assertion(Result.pinned_revision == rev_pinned_9),
    assertion(Result.snapshot == Snapshot),
    assertion(Result.snapshot.coherence == Coherence),
    Result.tool_outcome = ok(tool_execution{value: ExpertOutcome, trace: _}),
    assertion(ExpertOutcome.result == Answer),
    assertion(ExpertOutcome.result.status == stale),
    assertion(ExpertOutcome.result.freshness == stale),
    assertion(ExpertOutcome.result.coherence == Coherence),
    assertion(ExpertOutcome.result.snapshot == rev_answer_stale),
    assertion(ExpertOutcome.evidence == [prov(fixture, stale)]),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(1)),
    assertion(fixture_raw_read_calls(0)).

test(incomplete_outcome_surfaces_unchanged, []) :-
    Coherence = partial(stale([]),
                        unindexed([source_file(project(demo), util)]),
                        pending([]),
                        failed([])),
    snapshot_fixture(rev_pinned_11, Coherence, Snapshot),
    Query = project_query{op: state},
    make_answer(Query, rev_pinned_11, incomplete, stale, Coherence, Answer),
    with_contract_fixture(ok(Snapshot),
                          succeeded(Answer, [prov(fixture, incomplete)]),
                          incomplete_body(Snapshot, Coherence, Answer)).

incomplete_body(Snapshot, Coherence, Answer, Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    Request = project_kb_request{op: query, query: Answer.query},
    codemode_project_kb_request(Context, Request, Outcome),
    Outcome = ok(Result),
    assertion(Result.snapshot == Snapshot),
    assertion(Result.snapshot.coherence == Coherence),
    Result.tool_outcome = ok(tool_execution{value: ExpertOutcome, trace: _}),
    assertion(ExpertOutcome.result == Answer),
    assertion(ExpertOutcome.result.status == incomplete),
    assertion(ExpertOutcome.result.freshness == stale),
    assertion(ExpertOutcome.result.coherence == Coherence),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(1)).

/* -------------------------------------------------------------------------
 * Capability, raw-read substitution and closed request validation
 * ---------------------------------------------------------------------- */

test(query_requires_tool_project_kb_query_capability, []) :-
    snapshot_fixture(rev_cap, complete, Snapshot),
    Query = project_query{op: state},
    make_answer(Query, rev_cap, resolved, current, complete, Answer),
    with_contract_fixture(ok(Snapshot),
                          succeeded(Answer, [prov(fixture, cap)]),
                          capability_body(Snapshot, Query)).

capability_body(_Snapshot, Query, Tools, _Experts) :-
    Request = project_kb_request{op: query, query: Query},
    make_context(Tools, [], EmptyContext),
    codemode_project_kb_request(EmptyContext, Request, EmptyOutcome),
    EmptyOutcome = error(EmptyError),
    assertion(EmptyError.kind == capability_denied),
    assertion(EmptyError.capability == tool(project_kb_query)),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)),
    make_context(Tools, [tool(project_read)], RawContext),
    codemode_project_kb_request(RawContext, Request, RawOutcome),
    RawOutcome = error(RawError),
    assertion(RawError.kind == capability_denied),
    assertion(RawError.capability == tool(project_kb_query)),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)),
    make_context(Tools, [tool(project_kb_query)], GoodContext),
    codemode_project_kb_request(GoodContext, Request, GoodOutcome),
    GoodOutcome = ok(_),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(1)),
    assertion(fixture_raw_read_calls(0)).

test(raw_read_substitution_is_rejected, []) :-
    snapshot_fixture(rev_raw, complete, Snapshot),
    Query = project_query{op: state},
    make_answer(Query, rev_raw, resolved, current, complete, Answer),
    with_contract_fixture(ok(Snapshot),
                          succeeded(Answer, [prov(fixture, raw)]),
                          raw_read_body(Query)).

raw_read_body(Query, Tools, _Experts) :-
    make_context(Tools, [tool(project_read)], RawOnlyContext),
    QueryRequest = project_kb_request{op: query, query: Query},
    codemode_project_kb_request(RawOnlyContext, QueryRequest, RawOnlyOutcome),
    RawOnlyOutcome = error(RawOnlyError),
    assertion(RawOnlyError.kind == capability_denied),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)),
    make_context(Tools, [tool(project_kb_query)], Context),
    RawRequest = project_kb_request{op: raw_read, path: "src/main.py"},
    codemode_project_kb_request(Context, RawRequest, RawOutcome),
    RawOutcome = error(RawError),
    assertion(RawError.kind == raw_read_forbidden),
    assertion(RawError.op == raw_read),
    ReadFileRequest = project_kb_request{op: read_file, path: "src/main.py"},
    codemode_project_kb_request(Context, ReadFileRequest, ReadFileOutcome),
    ReadFileOutcome = error(ReadFileError),
    assertion(ReadFileError.kind == raw_read_forbidden),
    PathFieldRequest = project_kb_request{op: query,
                                          query: Query,
                                          path: "src/main.py"},
    codemode_project_kb_request(Context, PathFieldRequest, PathOutcome),
    PathOutcome = error(PathError),
    assertion(PathError.kind == unknown_request_field),
    assertion(PathError.field == path),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(unknown_request_fields_and_invalid_queries_are_rejected, []) :-
    snapshot_fixture(rev_invalid, complete, Snapshot),
    with_contract_fixture(ok(Snapshot), none, invalid_request_body).

invalid_request_body(Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    codemode_project_kb_request(Context,
                                project_kb_request{op: snapshot, root: "/"},
                                SnapshotRootOutcome),
    SnapshotRootOutcome = error(SnapshotRootError),
    assertion(SnapshotRootError.kind == unknown_request_field),
    assertion(SnapshotRootError.field == root),
    codemode_project_kb_request(Context,
                                project_kb_request{op: query,
                                                   query: project_query{op: state},
                                                   handler: evil},
                                HandlerOutcome),
    HandlerOutcome = error(HandlerError),
    assertion(HandlerError.kind == unknown_request_field),
    assertion(HandlerError.field == handler),
    codemode_project_kb_request(Context,
                                project_kb_request{op: query},
                                MissingQueryOutcome),
    MissingQueryOutcome = error(MissingQueryError),
    assertion(MissingQueryError.kind == missing_request_field),
    assertion(MissingQueryError.field == query),
    codemode_project_kb_request(Context,
                                project_kb_request{op: query,
                                                   query: "src/main.py"},
                                StringQueryOutcome),
    StringQueryOutcome = error(StringQueryError),
    assertion(StringQueryError.kind == invalid_query),
    codemode_project_kb_request(Context,
                                project_kb_request{op: delete},
                                DeleteOutcome),
    DeleteOutcome = error(DeleteError),
    assertion(DeleteError.kind == unsupported_operation),
    assertion(DeleteError.op == delete),
    codemode_project_kb_request(Context,
                                project_kb_request{op: snapshot,
                                                   extra: _Unbound},
                                NonGroundOutcome),
    NonGroundOutcome = error(NonGroundError),
    assertion(NonGroundError.kind == invalid_request),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

/* -------------------------------------------------------------------------
 * Context, capability and snapshot contract errors
 * ---------------------------------------------------------------------- */

test(context_contract_errors_fail_closed, []) :-
    snapshot_fixture(rev_context_errors, complete, Snapshot),
    with_contract_fixture(ok(Snapshot), none, context_error_body).

context_error_body(Tools, _Experts) :-
    Request = project_kb_request{op: snapshot},
    codemode_project_kb_request(not_a_dict, Request, NotDictOutcome),
    NotDictOutcome = error(NotDictError),
    assertion(NotDictError.kind == invalid_context),
    codemode_project_kb_request(wrong_context{foo: bar}, Request, TagOutcome),
    TagOutcome = error(TagError),
    assertion(TagError.kind == invalid_context),
    make_context(Tools, [tool(project_kb_query)], GoodContext),
    put_dict(extra, GoodContext, evil, UnknownContext),
    codemode_project_kb_request(UnknownContext, Request, UnknownOutcome),
    UnknownOutcome = error(UnknownError),
    assertion(UnknownError.kind == unknown_context_field),
    assertion(UnknownError.field == extra),
    MissingContext = codemode_project_kb_context{
                         tools: Tools,
                         capabilities: [tool(project_kb_query)],
                         project_registry: project_registry_fixture
                     },
    codemode_project_kb_request(MissingContext, Request, MissingOutcome),
    MissingOutcome = error(MissingError),
    assertion(MissingError.kind == missing_context_field),
    assertion(MissingError.field == project),
    InvalidOptionsContext = codemode_project_kb_context{
                                tools: Tools,
                                capabilities: [tool(project_kb_query)],
                                project_registry: project_registry_fixture,
                                project: project(demo),
                                options: not_a_list,
                                snapshot_api:
                                    codemode_project_kb_snapshot_fixture
                            },
    codemode_project_kb_request(InvalidOptionsContext, Request,
                                OptionsOutcome),
    OptionsOutcome = error(OptionsError),
    assertion(OptionsError.kind == invalid_context),
    assertion(OptionsError.field == options),
    InvalidApiContext = codemode_project_kb_context{
                            tools: Tools,
                            capabilities: [tool(project_kb_query)],
                            project_registry: project_registry_fixture,
                            project: project(demo),
                            options: [],
                            snapshot_api: 123
                        },
    codemode_project_kb_request(InvalidApiContext, Request, ApiOutcome),
    ApiOutcome = error(ApiError),
    assertion(ApiError.kind == invalid_context),
    assertion(ApiError.field == snapshot_api),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(invalid_capabilities_fail_closed, []) :-
    snapshot_fixture(rev_bad_caps, complete, Snapshot),
    with_contract_fixture(ok(Snapshot), none, invalid_capabilities_body).

invalid_capabilities_body(Tools, _Experts) :-
    Request = project_kb_request{op: query, query: project_query{op: state}},
    make_context(Tools, not_a_list, ListContext),
    codemode_project_kb_request(ListContext, Request, ListOutcome),
    ListOutcome = error(ListError),
    assertion(ListError.kind == invalid_capabilities),
    make_context(Tools, [not_a_capability], ShapeContext),
    codemode_project_kb_request(ShapeContext, Request, ShapeOutcome),
    ShapeOutcome = error(ShapeError),
    assertion(ShapeError.kind == invalid_capabilities),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(snapshot_without_pinned_revision_is_rejected, []) :-
    snapshot_fixture(UnboundRevision, complete, Snapshot),
    assertion(var(UnboundRevision)),
    with_contract_fixture(ok(Snapshot), none,
                          expect_snapshot_outcome_error(
                              invalid_snapshot_contract, Snapshot)).

test(snapshot_ok_payload_wrong_tag_is_rejected, []) :-
    with_contract_fixture(ok(not_a_snapshot), none,
                          expect_snapshot_outcome_error(
                              invalid_snapshot_contract, not_a_snapshot)).

test(snapshot_error_payload_wrong_tag_is_rejected, []) :-
    with_contract_fixture(error(not_a_snapshot_error), none,
                          expect_snapshot_outcome_error(
                              invalid_snapshot_contract,
                              not_a_snapshot_error)).

test(snapshot_unexpected_outcome_shape_is_rejected, []) :-
    with_contract_fixture(foo, none,
                          expect_snapshot_outcome_error(
                              invalid_upstream_outcome, foo)).

expect_snapshot_outcome_error(ExpectedKind, ExpectedDetail, Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    codemode_project_kb_request(Context,
                                project_kb_request{op: snapshot},
                                Outcome),
    Outcome = error(Error),
    assertion(Error.kind == ExpectedKind),
    assertion(Error.detail =@= ExpectedDetail),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(snapshot_provider_fault_is_structured_error, []) :-
    with_contract_fixture(fixture_fault(snapshot_provider_boom), none,
                          snapshot_provider_fault_body).

snapshot_provider_fault_body(Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    codemode_project_kb_request(Context,
                                project_kb_request{
                                    op: query,
                                    query: project_query{op: state}
                                },
                                Outcome),
    Outcome = error(Error),
    assertion(Error.kind == upstream_failure),
    assertion(Error.api ==
               (codemode_project_kb_snapshot_fixture:project_kb_snapshot/3)),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(snapshot_provider_failure_is_structured_error, []) :-
    with_contract_fixture(fixture_failure, none,
                          snapshot_provider_fault_body).

test(tool_fault_is_structured_error, []) :-
    snapshot_fixture(rev_tool_fault, complete, Snapshot),
    with_contract_fixture(
        ok(Snapshot),
        fixture_fault(cancelled(fixture_tool_fault)),
        tool_fault_body).

tool_fault_body(Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    codemode_project_kb_request(Context,
                                project_kb_request{
                                    op: query,
                                    query: project_query{op: state}
                                },
                                Outcome),
    Outcome = error(Error),
    assertion(Error.kind == upstream_failure),
    assertion(Error.tool == project_kb_query),
    assertion(Error.detail == cancelled(fixture_tool_fault)),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(1)),
    assertion(fixture_raw_read_calls(0)).

test(query_tool_error_passthrough, []) :-
    snapshot_fixture(rev_tool_error, complete, Snapshot),
    with_failing_query_fixture(ok(Snapshot), tool_error_body(Snapshot)).

tool_error_body(_Snapshot, Tools) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    codemode_project_kb_request(Context,
                                project_kb_request{
                                    op: query,
                                    query: project_query{op: state}
                                },
                                Outcome),
    Outcome = error(Error),
    assertion(is_dict(Error)),
    assertion(Error.phase == invoke),
    assertion(Error.kind == handler_failed),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(approval_required_passthrough, []) :-
    snapshot_fixture(rev_approval, complete, Snapshot),
    with_approval_fixture(ok(Snapshot), approval_body(Snapshot)).

approval_body(_Snapshot, Tools) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    codemode_project_kb_request(Context,
                                project_kb_request{
                                    op: query,
                                    query: project_query{op: state}
                                },
                                Outcome),
    Outcome = approval_required(Pending),
    assertion(is_dict(Pending)),
    assertion(Pending.name == project_kb_query),
    assertion(fixture_snapshot_calls(1)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

/* -------------------------------------------------------------------------
 * Upstream errors and missing APIs fail closed unchanged
 * ---------------------------------------------------------------------- */

test(snapshot_errors_surface_unchanged, []) :-
    ExpectedError = error(project_snapshot_error{kind: kb_unavailable,
                                                 project: project(demo),
                                                 detail: no_registered_root}),
    with_contract_fixture(ExpectedError, none,
                          snapshot_error_body(ExpectedError)).

snapshot_error_body(ExpectedError, Tools, _Experts) :-
    make_context(Tools, [tool(project_kb_query)], Context),
    codemode_project_kb_request(Context,
                                project_kb_request{op: snapshot},
                                SnapshotOutcome),
    assertion(SnapshotOutcome == ExpectedError),
    codemode_project_kb_request(Context,
                                project_kb_request{op: query,
                                                   query: project_query{op: state}},
                                QueryOutcome),
    assertion(QueryOutcome == ExpectedError),
    assertion(fixture_snapshot_calls(2)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

test(missing_snapshot_api_is_reported_not_substituted, []) :-
    snapshot_fixture(rev_missing, complete, Snapshot),
    with_contract_fixture(ok(Snapshot), none,
                          missing_api_body).

missing_api_body(Tools, _Experts) :-
    MissingApi = codemode_project_kb_absent_snapshot_api,
    Context = codemode_project_kb_context{
                  tools: Tools,
                  capabilities: [tool(project_kb_query)],
                  project_registry: project_registry_fixture,
                  project: project(demo),
                  options: [],
                  snapshot_api: MissingApi
              },
    codemode_project_kb_request(Context,
                                project_kb_request{op: query,
                                                   query: project_query{op: state}},
                                Outcome),
    Outcome = error(Error),
    assertion(Error.kind == missing_upstream_api),
    assertion(Error.api == (MissingApi:project_kb_snapshot/3)),
    assertion(fixture_snapshot_calls(0)),
    assertion(fixture_tool_calls(0)),
    assertion(fixture_raw_read_calls(0)).

/* -------------------------------------------------------------------------
 * Public API boundary contract
 * ---------------------------------------------------------------------- */

test(bridge_consumes_only_public_project_kb_apis, []) :-
    codemode_test_directory(TestDirectory),
    directory_file_path(TestDirectory, '../prolog/rlm_codemode_project_kb_bridge.pl',
                        BridgePath),
    read_file_to_string(BridgePath, Source, []),
    forall(member(Forbidden,
                  ["rlm_project_query",
                   "rlm_project_semantic",
                   "rlm_project_source",
                   "rlm_project_syntax",
                   "rlm_project_grammar",
                   "rlm_project_kb_expert",
                   "rlm_expert_tool",
                   "rlm_expert",
                   "rlm_async",
                   "rlm_authority",
                   "rlm_effect",
                   "load_files",
                   "current_predicate",
                   "module_property",
                   "open(",
                   "read_string(",
                   "process_create(",
                   "shell("
                  ]),
           ( sub_string(Source, _, _, _, Forbidden) -> fail
           ; true
           )),
    bridge_imports(BridgePath, ImportedModules),
    forall(member(ImportedModule, ImportedModules),
           assertion(allowed_bridge_import(ImportedModule))),
    assertion(ImportedModules == [library(lists),
                                  rlm_closed_data,
                                  rlm_tool]),
    assertion(sub_string(Source, _, _, _, "default_snapshot_api(rlm_project_snapshot)")),
    assertion(sub_string(Source, _, _, _, "tool(project_kb_query)")),
    assertion(sub_string(Source, _, _, _, "project_kb_query")),
    assertion(sub_string(Source, _, _, _, "tool_invoke_execute(")),
    ensure_fixture_snapshot_module,
    (   module_property(codemode_project_kb_snapshot_fixture, exports(Exports))
    ->  assertion(Exports == [project_kb_snapshot/3])
    ;   assertion(fail)
    ).

allowed_bridge_import(library(lists)).
allowed_bridge_import(rlm_closed_data).
allowed_bridge_import(rlm_tool).

bridge_imports(Path, Modules) :-
    setup_call_cleanup(
        open(Path, read, Stream),
        read_bridge_imports(Stream, Modules),
        close(Stream)
    ).

read_bridge_imports(Stream, Modules) :-
    read_term(Stream, Term, []),
    (   Term == end_of_file
    ->  Modules = []
    ;   Term = (:- use_module(Spec, _))
    ->  import_spec_module(Spec, Module),
        Modules = [Module|Rest],
        read_bridge_imports(Stream, Rest)
    ;   Term = (:- use_module(Spec))
    ->  import_spec_module(Spec, Module),
        Modules = [Module|Rest],
        read_bridge_imports(Stream, Rest)
    ;   read_bridge_imports(Stream, Modules)
    ).

import_spec_module(Spec, Module) :-
    (   Spec = library(Name)
    ->  Module = library(Name)
    ;   Module = Spec
    ).

:- end_tests(rlm_codemode_project_kb_api).
