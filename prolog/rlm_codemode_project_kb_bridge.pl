:- module(rlm_codemode_project_kb_bridge,
          [ codemode_project_kb_request/3
          ]).

/** <module> Thin Code Mode adapter for the canonical project-KB APIs

This module is the Code Mode package seam onto the frozen project-KB public
contracts. It owns no parser, index, Project model, expert, tool registry,
scheduler, or source reader. Its only jobs are:

1. require `tool(project_kb_query)` in the caller's exact capabilities;
2. pin one snapshot revision per request from the canonical
   `project_kb_snapshot/3` provider (default `rlm_project_snapshot`);
3. adapt closed `project_kb_request{op:snapshot}` and
   `project_kb_request{op:query, query:project_query{...}}` requests onto the
   canonical `project_kb_query` tool through `rlm_tool:tool_invoke_execute/6`;
4. return upstream provenance, freshness, coherence, stale/partial answers and
   errors unchanged.

The host builds the trusted `codemode_project_kb_context{...}`. Model or
untrusted data never supplies tools, capabilities, project registry, project
identity, invocation options, or the snapshot API module.
*/

:- use_module(library(lists), [member/2, memberchk/2]).

:- use_module(rlm_closed_data, [closed_data_normalize/2]).
:- use_module(rlm_tool,
              [ capabilities_normalize/2,
                tool_invoke_execute/6
              ]).

default_snapshot_api(rlm_project_snapshot).

/* -------------------------------------------------------------------------
 * Entry point
 * ---------------------------------------------------------------------- */

codemode_project_kb_request(Context0, Request0, Outcome) :-
    validate_context(Context0, ContextOutcome),
    (   ContextOutcome = ok(Context)
    ->  run_context_request(Context, Request0, Outcome)
    ;   Outcome = ContextOutcome
    ).

run_context_request(Context, Request0, Outcome) :-
    validate_request(Request0, RequestOutcome),
    (   RequestOutcome = ok(Request)
    ->  run_validated_request(Context, Request, Outcome)
    ;   Outcome = RequestOutcome
    ).

run_validated_request(Context, Request, Outcome) :-
    require_project_kb_query_capability(Context, CapabilityOutcome),
    (   CapabilityOutcome = ok(Capabilities)
    ->  pin_snapshot(Context, SnapshotOutcome),
        (   SnapshotOutcome = ok(Snapshot)
        ->  snapshot_revision(Snapshot, RevisionOutcome),
            (   RevisionOutcome = ok(Revision)
            ->  dispatch_request(Request, Context, Capabilities,
                                 Snapshot, Revision, Outcome)
            ;   Outcome = RevisionOutcome
            )
        ;   Outcome = SnapshotOutcome
        )
    ;   Outcome = CapabilityOutcome
    ).

/* -------------------------------------------------------------------------
 * Trusted host context
 * ---------------------------------------------------------------------- */

validate_context(Context0, Outcome) :-
    (   is_dict(Context0)
    ->  dict_pairs(Context0, Tag, Pairs),
        (   context_tag_ok(Tag)
        ->  validate_context_pairs(Pairs, Outcome)
        ;   Outcome = error(codemode_project_kb_error{
                            kind:invalid_context,
                            detail:invalid_context_tag(Tag),
                            message:"project-KB context must be a codemode_project_kb_context dict"
                        })
        )
    ;   Outcome = error(codemode_project_kb_error{
                        kind:invalid_context,
                        detail:not_a_dict(Context0),
                        message:"project-KB context must be a dict"
                    })
    ).

context_tag_ok(Tag) :-
    var(Tag),
    !.
context_tag_ok(codemode_project_kb_context).

validate_context_pairs(Pairs, Outcome) :-
    dict_pair_keys(Pairs, Keys),
    first_extra_key(Keys,
                    [ tools,
                      capabilities,
                      project_registry,
                      project,
                      options,
                      snapshot_api
                    ],
                    BadKey),
    (   BadKey == none
    ->  dict_pairs(Context0, codemode_project_kb_context, Pairs),
        context_missing_key(Context0, Missing),
        (   Missing == none
        ->  context_options(Context0, OptionsOutcome),
            (   OptionsOutcome = ok(Options)
            ->  context_snapshot_api(Context0, ApiOutcome),
                (   ApiOutcome = ok(Api)
                ->  Outcome = ok(codemode_project_kb_context{
                                     tools: Context0.tools,
                                     capabilities: Context0.capabilities,
                                     project_registry: Context0.project_registry,
                                     project: Context0.project,
                                     options: Options,
                                     snapshot_api: Api
                                 })
                ;   Outcome = ApiOutcome
                )
            ;   Outcome = OptionsOutcome
            )
        ;   Outcome = error(codemode_project_kb_error{
                            kind:missing_context_field,
                            field:Missing,
                            message:"project-KB context is missing a required field"
                        })
        )
    ;   Outcome = error(codemode_project_kb_error{
                        kind:unknown_context_field,
                        field:BadKey,
                        message:"project-KB context contains an unknown field"
                    })
    ).

context_missing_key(Context, Missing) :-
    findall(Key,
            ( member(Key, [tools, capabilities, project_registry, project]),
              \+ get_dict(Key, Context, _)
            ),
            Missing0),
    sort(Missing0, Missing1),
    (   Missing1 = [Missing|_]
    ->  true
    ;   Missing = none
    ).

context_options(Context, Outcome) :-
    (   get_dict(options, Context, Options)
    ->  true
    ;   Options = []
    ),
    (   is_list(Options)
    ->  Outcome = ok(Options)
    ;   Outcome = error(codemode_project_kb_error{
                        kind:invalid_context,
                        field:options,
                        detail:Options,
                        message:"project-KB invocation options must be a list"
                    })
    ).

context_snapshot_api(Context, Outcome) :-
    (   get_dict(snapshot_api, Context, Api0)
    ->  Api = Api0
    ;   default_snapshot_api(Api)
    ),
    (   atom(Api),
        Api \== ''
    ->  Outcome = ok(Api)
    ;   Outcome = error(codemode_project_kb_error{
                        kind:invalid_context,
                        field:snapshot_api,
                        detail:Api,
                        message:"snapshot_api must name a module exporting project_kb_snapshot/3"
                    })
    ).

/* -------------------------------------------------------------------------
 * Closed request validation
 * ---------------------------------------------------------------------- */

validate_request(Request0, Outcome) :-
    catch(( closed_data_normalize(Request0, Request),
            validate_closed_request(Request, Outcome)
          ),
          rlm_closed_data_fault(Fault),
          Outcome = error(codemode_project_kb_error{
                              kind:invalid_request,
                              detail:Fault,
                              message:"project-KB request must be closed ground data"
                          })).

validate_closed_request(Request, Outcome) :-
    (   is_dict(Request)
    ->  dict_pairs(Request, Tag, _),
        (   Tag == project_kb_request
        ->  validate_tagged_request(Request, Outcome)
        ;   Outcome = error(codemode_project_kb_error{
                            kind:invalid_request,
                            detail:invalid_request_tag(Tag),
                            message:"project-KB request must use the project_kb_request tag"
                        })
        )
    ;   Outcome = error(codemode_project_kb_error{
                        kind:invalid_request,
                        detail:not_a_dict(Request),
                        message:"project-KB request must be a dict"
                    })
    ).

validate_tagged_request(Request, Outcome) :-
    (   get_dict(op, Request, Op)
    ->  validate_request_op(Op, Request, Outcome)
    ;   Outcome = error(codemode_project_kb_error{
                        kind:missing_request_field,
                        field:op,
                        message:"project-KB request is missing op"
                    })
    ).

validate_request_op(Op, Request, Outcome) :-
    (   Op == snapshot
    ->  validate_snapshot_request(Request, Outcome)
    ;   Op == query
    ->  validate_query_request(Request, Outcome)
    ;   raw_read_op(Op)
    ->  Outcome = error(codemode_project_kb_error{
                        kind:raw_read_forbidden,
                        op:Op,
                        message:"raw source reads cannot substitute for the project_kb_query contract"
                    })
    ;   Outcome = error(codemode_project_kb_error{
                        kind:unsupported_operation,
                        op:Op,
                        message:"unsupported project-KB request operation"
                    })
    ).

raw_read_op(read).
raw_read_op(raw_read).
raw_read_op(read_file).
raw_read_op(project_read).
raw_read_op(file_read).
raw_read_op(raw_file_read).

validate_snapshot_request(Request, Outcome) :-
    dict_keys(Request, Keys),
    first_extra_key(Keys, [op], BadKey),
    (   BadKey == none
    ->  Outcome = ok(codemode_project_kb_request{op: snapshot})
    ;   Outcome = error(codemode_project_kb_error{
                        kind:unknown_request_field,
                        field:BadKey,
                        message:"snapshot request contains an unknown field"
                    })
    ).

validate_query_request(Request, Outcome) :-
    dict_keys(Request, Keys),
    first_extra_key(Keys, [op, query], BadKey),
    (   BadKey == none
    ->  (   get_dict(query, Request, Query)
        ->  validate_query(Query, QueryOutcome),
            (   QueryOutcome = ok(NormalizedQuery)
            ->  Outcome = ok(codemode_project_kb_request{
                                op: query,
                                query: NormalizedQuery
                            })
            ;   Outcome = QueryOutcome
            )
        ;   Outcome = error(codemode_project_kb_error{
                            kind:missing_request_field,
                            field:query,
                            message:"query request is missing query"
                        })
        )
    ;   Outcome = error(codemode_project_kb_error{
                        kind:unknown_request_field,
                        field:BadKey,
                        message:"query request contains an unknown field"
                    })
    ).

validate_query(Query, Outcome) :-
    (   is_dict(Query)
    ->  dict_pairs(Query, Tag, _),
        (   Tag == project_query
        ->  Outcome = ok(Query)
        ;   Outcome = error(codemode_project_kb_error{
                            kind:invalid_query,
                            detail:invalid_query_tag(Tag),
                            message:"query must use the project_query tag"
                        })
        )
    ;   Outcome = error(codemode_project_kb_error{
                        kind:invalid_query,
                        detail:not_a_dict(Query),
                        message:"query must be a project_query dict"
                    })
    ).

/* -------------------------------------------------------------------------
 * Capability and snapshot pinning
 * ---------------------------------------------------------------------- */

require_project_kb_query_capability(Context, Outcome) :-
    capabilities_normalize(Context.capabilities, NormalizedOutcome),
    (   NormalizedOutcome = ok(Capabilities),
        memberchk(tool(project_kb_query), Capabilities)
    ->  Outcome = ok(Capabilities)
    ;   NormalizedOutcome = ok(_)
    ->  Outcome = error(codemode_project_kb_error{
                        kind:capability_denied,
                        capability:tool(project_kb_query),
                        message:"project-KB requests require tool(project_kb_query)"
                    })
    ;   NormalizedOutcome = error(Cause)
    ->  Outcome = error(codemode_project_kb_error{
                        kind:invalid_capabilities,
                        cause:Cause,
                        message:"project-KB request capabilities are invalid"
                    })
    ).

pin_snapshot(Context, Outcome) :-
    call_snapshot_api(Context.snapshot_api,
                      Context.project_registry,
                      Context.project,
                      Outcome).

call_snapshot_api(Module, Registry, Project, Outcome) :-
    catch(
        (   Module:project_kb_snapshot(Registry, Project, RawOutcome)
        ->  validate_snapshot_outcome(RawOutcome, Outcome)
        ;   Outcome = error(codemode_project_kb_error{
                            kind:upstream_failure,
                            api: Module:project_kb_snapshot/3,
                            detail: failed,
                            message:"canonical project-KB snapshot API failed"
                        })
        ),
        Error,
        snapshot_api_error(Module, Error, Outcome)).

snapshot_api_error(Module, Error, Outcome) :-
    (   snapshot_api_missing(Module, Error)
    ->  Outcome = error(codemode_project_kb_error{
                        kind:missing_upstream_api,
                        api: Module:project_kb_snapshot/3,
                        detail: Error,
                        message:"canonical project-KB snapshot API is unavailable"
                    })
    ;   Outcome = error(codemode_project_kb_error{
                        kind:upstream_failure,
                        api: Module:project_kb_snapshot/3,
                        detail: Error,
                        message:"canonical project-KB snapshot API raised an exception"
                    })
    ).

validate_snapshot_outcome(RawOutcome, Outcome) :-
    (   nonvar(RawOutcome),
        RawOutcome = ok(Snapshot)
    ->  (   snapshot_dict_ok(Snapshot)
        ->  Outcome = ok(Snapshot)
        ;   Outcome = error(codemode_project_kb_error{
                            kind:invalid_snapshot_contract,
                            detail:Snapshot,
                            message:"project_kb_snapshot/3 returned an invalid snapshot payload"
                        })
        )
    ;   nonvar(RawOutcome),
        RawOutcome = error(SnapshotError)
    ->  (   snapshot_error_dict_ok(SnapshotError)
        ->  Outcome = error(SnapshotError)
        ;   Outcome = error(codemode_project_kb_error{
                            kind:invalid_snapshot_contract,
                            detail:SnapshotError,
                            message:"project_kb_snapshot/3 returned an invalid snapshot error payload"
                        })
        )
    ;   outcome_detail(RawOutcome, Detail),
        Outcome = error(codemode_project_kb_error{
                            kind:invalid_upstream_outcome,
                            detail:Detail,
                            message:"project_kb_snapshot/3 returned an outcome that is neither ok/1 nor error/1"
                        })
    ).

snapshot_dict_ok(Snapshot) :-
    is_dict(Snapshot),
    dict_pairs(Snapshot, Tag, _),
    Tag == project_snapshot.

snapshot_error_dict_ok(SnapshotError) :-
    is_dict(SnapshotError),
    dict_pairs(SnapshotError, Tag, _),
    Tag == project_snapshot_error.

snapshot_api_missing(Module,
                     error(existence_error(procedure, PI), _)) :-
    PI == Module:project_kb_snapshot/3.
snapshot_api_missing(Module,
                     error(permission_error(access, private_procedure, PI), _)) :-
    PI == Module:project_kb_snapshot/3.

snapshot_revision(Snapshot, Outcome) :-
    (   snapshot_dict_ok(Snapshot),
        get_dict(revision, Snapshot, Revision),
        nonvar(Revision),
        ground(Revision)
    ->  Outcome = ok(Revision)
    ;   Outcome = error(codemode_project_kb_error{
                        kind:invalid_snapshot_contract,
                        detail:Snapshot,
                        message:"project_kb_snapshot/3 returned a snapshot without a pinned revision"
                    })
    ).

outcome_detail(Value, Value) :-
    nonvar(Value),
    !.
outcome_detail(_, unbound).

/* -------------------------------------------------------------------------
 * Request dispatch
 * ---------------------------------------------------------------------- */

dispatch_request(codemode_project_kb_request{op: snapshot},
                 _Context,
                 _Capabilities,
                 Snapshot,
                 Revision,
                 Outcome) :-
    !,
    Outcome = ok(codemode_project_kb_result{
                     op: snapshot,
                     pinned_revision: Revision,
                     snapshot: Snapshot,
                     tool_outcome: none,
                     tool_trace: none
                 }).
dispatch_request(codemode_project_kb_request{op: query, query: Query},
                 Context,
                 Capabilities,
                 Snapshot,
                 Revision,
                 Outcome) :-
    Args = _{arguments: [Query]},
    catch(
        (   tool_invoke_execute(Context.tools,
                                Capabilities,
                                project_kb_query,
                                Args,
                                Context.options,
                                ToolResult),
            handle_tool_result(ToolResult, Snapshot, Revision, Outcome)
        ),
        Error,
        (   Outcome = error(codemode_project_kb_error{
                                kind:upstream_failure,
                                tool: project_kb_query,
                                detail: Error,
                                message:"canonical project_kb_query tool invocation faulted"
                            })
        )
    ).

handle_tool_result(ToolResult, Snapshot, Revision, Outcome) :-
    (   nonvar(ToolResult),
        ToolResult = tool_async_result{outcome: ToolOutcome, trace: Trace}
    ->  handle_tool_outcome(ToolOutcome, Trace, Snapshot, Revision, Outcome)
    ;   outcome_detail(ToolResult, Detail),
        Outcome = error(codemode_project_kb_error{
                            kind:invalid_upstream_outcome,
                            tool: project_kb_query,
                            detail: Detail,
                            message:"canonical tool runtime returned an unexpected result shape"
                        })
    ).

handle_tool_outcome(ToolOutcome, Trace, Snapshot, Revision, Outcome) :-
    (   nonvar(ToolOutcome),
        ToolOutcome = ok(_)
    ->  Outcome = ok(codemode_project_kb_result{
                         op: query,
                         pinned_revision: Revision,
                         snapshot: Snapshot,
                         tool_outcome: ToolOutcome,
                         tool_trace: Trace
                     })
    ;   nonvar(ToolOutcome),
        ToolOutcome = error(Error)
    ->  Outcome = error(Error)
    ;   nonvar(ToolOutcome),
        ToolOutcome = approval_required(Pending)
    ->  Outcome = approval_required(Pending)
    ;   outcome_detail(ToolOutcome, Detail),
        Outcome = error(codemode_project_kb_error{
                            kind:invalid_upstream_outcome,
                            tool: project_kb_query,
                            detail: Detail,
                            message:"canonical tool runtime returned an unexpected outcome"
                        })
    ).

/* -------------------------------------------------------------------------
 * Small key helpers
 * ---------------------------------------------------------------------- */

dict_keys(Dict, Keys) :-
    dict_pairs(Dict, _, Pairs),
    dict_pair_keys(Pairs, Keys).

dict_pair_keys([], []).
dict_pair_keys([Key-_|Pairs], [Key|Keys]) :-
    dict_pair_keys(Pairs, Keys).

first_extra_key(Keys, Allowed, Key) :-
    findall(Extra,
            ( member(Candidate, Keys),
              \+ memberchk(Candidate, Allowed),
              Extra = Candidate
            ),
            Extra0),
    sort(Extra0, Extra1),
    (   Extra1 = [Key|_]
    ->  true
    ;   Key = none
    ).
