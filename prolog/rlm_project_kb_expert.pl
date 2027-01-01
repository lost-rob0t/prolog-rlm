:- module(rlm_project_kb_expert,
          [ rlm_project_kb_expert_ready/0,
            expert_contract/1,
            project_kb_expert_register/6,
            project_kb_handler/3,
            project_kb_handler/4,
            project_kb_query_ops/1,
            snapshot_provider/3
          ]).

/** <module> Deterministic read-only Project symbolic knowledge expert

Thin deterministic consumer of the existing #95/#97/#98 source/query/semantic
APIs and the #99 coherent project snapshot contract.  It does not parse source,
build a parallel index, call a model, or grant filesystem/tool/process
authority.

Frozen public surface:

  * expert_contract/1 describes the `project_knowledge` expert contract
    (id project_knowledge, accepts project_kb/1, effects [], fallback none).
  * project_kb_expert_register/6 binds a host-fixed project/source registry/
    root, registers the expert and projects the canonical tool
    `project_kb_query` through rlm_expert_tool:expert_tool_register/5.
  * The model-facing tool takes only one closed `project_query{...}` value in
    its `arguments:[...]` vector.  Unknown fields and unknown ops fail closed;
    no handler, root, registry, project identity, or capability can come from
    model data.
  * Answers requiring current state are gated on a coherent complete project
    snapshot.  Stale/incomplete/missing snapshots return explicit
    stale/incomplete/blocked answer statuses instead of silently answering.

The coherent snapshot reader is the frozen #99 seam
`rlm_project_snapshot:project_kb_snapshot/3`.  A trusted host (or test
fixture) may also install a `snapshot_provider/3` clause in this module; this
keeps the expert independently testable while the freshness slice lands.
*/

:- use_module(library(lists),
              [ append/3,
                member/2,
                memberchk/2,
                reverse/2,
                subtract/3
              ]).
:- use_module(library(pairs), [pairs_values/2]).
:- use_module(rlm_closed_data).
:- use_module(rlm_expert).
:- use_module(rlm_expert_tool).
:- use_module(rlm_project_source).
:- use_module(rlm_project_semantic).
:- use_module(rlm_tool).

:- dynamic snapshot_provider/3.
:- discontiguous run_op_answer/6.

rlm_project_kb_expert_ready.

/* -------------------------------------------------------------------------
 * Public contract and registration
 * ---------------------------------------------------------------------- */

expert_contract(Contract) :-
    Contract = expert_contract{
                   id:project_knowledge,
                   version:1,
                   accepts:[project_kb/1],
                   produces:project_kb_answer,
                   specialties:[project_knowledge,
                                source,
                                symbols,
                                dependencies,
                                provenance],
                   applicability:none,
                   priority:0,
                   requires:[],
                   observations:[project_snapshot,
                                 project_definition,
                                 project_reference,
                                 project_call,
                                 project_import,
                                 project_export],
                   effects:[],
                   fallback:none,
                   child_policy:never,
                   limits:expert_limits{max_depth:4,
                                        max_invocations:16},
                   handler:rlm_project_kb_expert:project_kb_handler
               }.

project_kb_query_ops([resolve_symbol,
                      definitions,
                      references,
                      calls,
                      imports,
                      exports,
                      dependencies,
                      impact,
                      evidence,
                      state,
                      why]).

symbol_kinds([function,
              method,
              constructor,
              predicate,
              rule,
              macro,
              operator,
              class,
              field,
              property,
              type,
              module,
              annotation]).

project_kb_expert_register(Tools, Experts, Registry, Project, Options, Outcome) :-
    catch(project_kb_expert_register_(Tools,
                                      Experts,
                                      Registry,
                                      Project,
                                      Options,
                                      Outcome),
          Exception,
          registration_exception(Exception, Outcome)).

project_kb_expert_register_(Tools, Experts, Registry, Project, Options, Outcome) :-
    normalize_registration_options(Options, OptionDict),
    project_source_project(Registry, Project, Meta),
    resolve_binding_root(OptionDict, Meta, Project, Root),
    expert_contract(Template),
    Binding = binding(Registry, Project, Root),
    BoundHandler = rlm_project_kb_expert:project_kb_handler(Binding),
    put_dict(handler, Template, BoundHandler, Contract),
    project_kb_tool_preflight(Tools, ToolPreflight),
    (   ToolPreflight == ok
    ->  (   expert_register(Experts, Contract, RegOutcome)
        ->  true
        ;   throw(project_kb_expert_fault(invalid_expert_registry(RegOutcome)))
        ),
        (   RegOutcome = ok(_)
        ->  project_kb_projection(Projection),
            (   expert_tool_register(Tools,
                                     Experts,
                                     project_knowledge,
                                     Projection,
                                     ToolOutcome)
            ->  true
            ;   throw(project_kb_expert_fault(invalid_tool_registry(ToolOutcome)))
            ),
            (   ToolOutcome = ok(Schema)
            ->  Outcome = ok(project_kb_expert{
                                 expert_id:project_knowledge,
                                 tool:project_kb_query,
                                 project:Project,
                                 root:Root,
                                 schema:Schema
                             })
            ;   expert_unregister(Experts, project_knowledge, _),
                Outcome = error(project_kb_expert_error{
                                    kind:tool_registration_failed,
                                    detail:ToolOutcome,
                                    message:"project_kb_query tool projection failed"
                                })
            )
        ;   Outcome = error(project_kb_expert_error{
                                kind:expert_registration_failed,
                                detail:RegOutcome,
                                message:"project_knowledge expert registration failed"
                            })
        )
    ;   ToolPreflight = error(ToolDetail),
        Outcome = error(project_kb_expert_error{
                            kind:tool_registration_failed,
                            detail:ToolDetail,
                            message:"project_kb_query tool projection failed"
                        })
    ).

project_kb_tool_preflight(Tools, Outcome) :-
    tool_lookup(Tools, project_kb_query, Lookup),
    (   Lookup = error(Error),
        is_dict(Error),
        get_dict(kind, Error, unknown_tool)
    ->  Outcome = ok
    ;   Lookup = ok(_)
    ->  Outcome = error(error(tool_error{phase:register,
                                         kind:duplicate_tool,
                                         tool:project_kb_query,
                                         message:"tool name is already registered"}))
    ;   Outcome = error(Lookup)
    ).

project_kb_projection(Projection) :-
    project_kb_argument_schema(ArgumentSchema),
    Projection = expert_tool{
                     name:project_kb_query,
                     goal:project_kb/1,
                     description:"Deterministic read-only Project-KB query: resolve symbols, list definitions/references/calls/imports/exports, traverse dependency/impact closure, explain provenance, or inspect snapshot state. Requires a coherent complete project snapshot for current answers.",
                     arguments_schema:ArgumentSchema,
                     limits:limits{time_limit:2.0,
                                   max_output_bytes:65536,
                                   inferences:200000}
                 }.

project_kb_argument_schema(Schema) :-
    project_kb_query_ops(Ops),
    symbol_kinds(Kinds),
    Schema = _{
                 type:object,
                 required:[arguments],
                 additional_properties:false,
                 properties:_{
                     arguments:_{
                         type:array,
                         description:"Exactly one closed project_query{op:..., ...} dict; no handler, root, registry, project or capability fields are accepted.",
                         items:_{
                             type:object,
                             required:[op],
                             additional_properties:false,
                             properties:_{
                                 op:_{
                                     type:string,
                                     enum:Ops,
                                     description:"Closed op vocabulary: resolve_symbol, definitions, references, calls, imports, exports, dependencies, impact, evidence, state, why."
                                 },
                                 symbol:_{
                                     type:string,
                                     description:"Symbol name (required for resolve_symbol/references/why; optional filter elsewhere; start symbol for dependencies/impact)."
                                 },
                                 kind:_{
                                     type:string,
                                     enum:Kinds,
                                     description:"Optional symbol kind filter."
                                 },
                                 file:_{
                                     type:string,
                                     description:"Optional registered project-relative file path filter (or start file for dependencies/impact); not accepted for resolve_symbol, state, or why."
                                 },
                                 caller:_{
                                     type:string,
                                     description:"Optional caller symbol filter for calls."
                                 },
                                 target:_{
                                     type:string,
                                     description:"Optional import target filter for imports."
                                 },
                                 requirement:_{
                                     type:string,
                                     description:"Optional requirement label carried on evidence results."
                                 },
                                 limit:_{
                                     type:integer,
                                     minimum:1,
                                     maximum:200,
                                     description:"Optional result page size (default 50, max 200)."
                                 },
                                 cursor:_{
                                     type:integer,
                                     minimum:0,
                                     description:"Optional zero-based result cursor (default 0)."
                                 }
                             }
                         }
                     }
                 }
             }.

/* Registration option normalization ------------------------------------- */

normalize_registration_options(Options0, OptionDict) :-
    (   Options0 == []
    ->  root_option(none, none, OptionDict)
    ;   is_dict(Options0)
    ->  registration_dict_options(Options0, OptionDict)
    ;   is_list(Options0)
    ->  registration_list_options(Options0, OptionDict)
    ;   throw(project_kb_expert_fault(invalid_options(Options0)))
    ).

registration_dict_options(Options0, OptionDict) :-
    dict_keys(Options0, Keys),
    subtract(Keys, [root, project_root], Unknown),
    (   Unknown == []
    ->  true
    ;   throw(project_kb_expert_fault(unknown_options(Unknown)))
    ),
    ( get_dict(root, Options0, Root0) -> Root = Root0 ; Root = none ),
    ( get_dict(project_root, Options0, ProjectRoot0) -> ProjectRoot = ProjectRoot0 ; ProjectRoot = none ),
    root_option(Root, ProjectRoot, OptionDict).

registration_list_options(Options, OptionDict) :-
    list_options(Options, none, none, Root, ProjectRoot),
    root_option(Root, ProjectRoot, OptionDict).

list_options([], Root, ProjectRoot, Root, ProjectRoot).
list_options([Option|Options], Root0, ProjectRoot0, Root, ProjectRoot) :-
    (   nonvar(Option),
        Option = root(Value)
    ->  ( Root0 == none
        -> Root1 = Value
        ;  throw(project_kb_expert_fault(duplicate_option(root)))
        ),
        ProjectRoot1 = ProjectRoot0
    ;   nonvar(Option),
        Option = project_root(Value)
    ->  ( ProjectRoot0 == none
        -> ProjectRoot1 = Value
        ;  throw(project_kb_expert_fault(duplicate_option(project_root)))
        ),
        Root1 = Root0
    ;   throw(project_kb_expert_fault(invalid_option(Option)))
    ),
    list_options(Options, Root1, ProjectRoot1, Root, ProjectRoot).

root_option(Root, ProjectRoot, OptionDict) :-
    (   Root \== none,
        ProjectRoot \== none
    ->  throw(project_kb_expert_fault(both_root_and_project_root))
    ;   Root \== none
    ->  normalize_root(Root, Normalized),
        OptionDict = registration_options{root:Normalized}
    ;   ProjectRoot \== none
    ->  normalize_root(ProjectRoot, Normalized),
        OptionDict = registration_options{root:Normalized}
    ;   OptionDict = registration_options{root:none}
    ).

resolve_binding_root(OptionDict, Meta, Project, Root) :-
    (   OptionDict.root \== none
    ->  Root = OptionDict.root
    ;   is_dict(Meta),
        get_dict(project_root, Meta, MetaRoot)
    ->  normalize_root(MetaRoot, Root)
    ;   throw(project_kb_expert_fault(missing_project_root(Project)))
    ).

normalize_root(Value0, Root) :-
    (   atom(Value0),
        Value0 \== ''
    ->  Root = Value0
    ;   string(Value0),
        Value0 \== ""
    ->  atom_string(Root, Value0)
    ;   throw(project_kb_expert_fault(invalid_root(Value0)))
    ).

registration_exception(Exception, Outcome) :-
    (   control_exception(Exception)
    ->  throw(Exception)
    ;   Exception = project_kb_expert_fault(Fault)
    ->  Outcome = error(project_kb_expert_error{
                            kind:registration_failed,
                            detail:Fault,
                            message:"project knowledge expert registration failed"
                        })
    ;   Exception = project_source_error{kind:Kind}
    ->  Outcome = error(project_kb_expert_error{
                            kind:registration_failed,
                            detail:project_source(Kind),
                            message:"project knowledge expert registration failed"
                        })
    ;   safe_exception_value(Exception, Safe),
        Outcome = error(project_kb_expert_error{
                            kind:registration_failed,
                            detail:Safe,
                            message:"project knowledge expert registration failed"
                        })
    ).

/* -------------------------------------------------------------------------
 * Handler entry points
 * ---------------------------------------------------------------------- */

/* Bound handler installed in the registered contract. */
project_kb_handler(Binding, Goal, _Context, RawOutcome) :-
    dispatch_binding(Binding, Goal, RawOutcome).

/* Static contract handler: only usable when a trusted host supplies the
 * binding in the expert context; model/tool invocation uses the bound form. */
project_kb_handler(Goal, Context, RawOutcome) :-
    (   is_dict(Context),
        get_dict(project_kb_binding, Context, Binding)
    ->  dispatch_binding(Binding, Goal, RawOutcome)
    ;   unbound_handler_answer(Goal, Answer),
        RawOutcome = succeeded(Answer, [])
    ).

dispatch_binding(Binding, Goal, RawOutcome) :-
    (   Goal = project_kb(Query0)
    ->  true
    ;   Query0 = invalid_goal(Goal)
    ),
    catch(handle_binding_query(Binding, Query0, Answer, Evidence),
          Exception,
          handle_query_exception(Query0, Exception, Answer, Evidence)),
    RawOutcome = succeeded(Answer, Evidence).

handle_query_exception(Query0, Exception, Answer, Evidence) :-
    (   control_exception(Exception)
    ->  throw(Exception)
    ;   safe_exception_value(Exception, Safe),
        closed_query_echo(Query0, Echo),
        empty_eval(Eval),
        make_answer(Echo,
                    error,
                    Eval,
                    false,
                    [reason-internal_exception(Safe)],
                    Answer),
        Evidence = []
    ).

handle_binding_query(Binding, Query0, Answer, Evidence) :-
    Binding = binding(Registry, Project, _Root),
    normalize_query(Query0, QueryOutcome),
    (   QueryOutcome = ok(Query)
    ->  read_snapshot_eval(Registry, Project, Eval),
        handle_valid_query(Query, Eval, Registry, Project, Answer, Evidence)
    ;   QueryOutcome = error(Fault),
        closed_query_echo(Query0, Echo),
        empty_eval(Eval),
        make_answer(Echo,
                    blocked,
                    Eval,
                    false,
                    [reason-invalid_query(Fault)],
                    Answer),
        Evidence = []
    ).

handle_valid_query(Query, Eval, _Registry, _Project, Answer, Evidence) :-
    Query.op == state,
    !,
    run_state(Query, Eval, Answer, Evidence).
handle_valid_query(Query, Eval, Registry, Project, Answer, Evidence) :-
    Eval.gate_status == resolved,
    !,
    run_op_answer(Query.op, Query, Eval, Registry, Project, Answer),
    answer_evidence(Answer, Evidence).
handle_valid_query(Query, Eval, _Registry, _Project, Answer, Evidence) :-
    gated_answer(Query, Eval, Answer),
    Evidence = [].

unbound_handler_answer(Goal, Answer) :-
    ( Goal = project_kb(Query0) -> true ; Query0 = invalid_goal(Goal) ),
    closed_query_echo(Query0, Echo),
    empty_eval(Eval),
    make_answer(Echo,
                blocked,
                Eval,
                false,
                [reason-no_project_binding],
                Answer).

empty_eval(snapshot_eval{revision:none,
                         freshness:unknown,
                         coherence:unknown,
                         snapshot:none,
                         gate_status:blocked,
                         gate_reason:none}).

/* -------------------------------------------------------------------------
 * Closed query normalization
 * ---------------------------------------------------------------------- */

normalize_query(Query0, Outcome) :-
    catch(( closed_data_normalize(Query0, Normalized),
            normalize_query_closed(Normalized, Query),
            Outcome = ok(Query)
          ),
          Exception,
          query_normalize_exception(Exception, Outcome)).

query_normalize_exception(project_kb_query_fault(Fault), error(Fault)).
query_normalize_exception(rlm_closed_data_fault(Reason), error(not_closed_data(Reason))).
query_normalize_exception(Exception, error(normalize_exception(Safe))) :-
    safe_exception_value(Exception, Safe).

normalize_query_closed(Normalized, Query) :-
    (   is_dict(Normalized)
    ->  true
    ;   throw(project_kb_query_fault(expected_dict))
    ),
    dict_keys(Normalized, Keys),
    query_allowed_fields(Allowed),
    subtract(Keys, Allowed, UnknownKeys),
    (   UnknownKeys == []
    ->  true
    ;   throw(project_kb_query_fault(unknown_fields(UnknownKeys)))
    ),
    (   get_dict(op, Normalized, OpRaw)
    ->  true
    ;   throw(project_kb_query_fault(missing_field(op)))
    ),
    normalize_query_op(OpRaw, Op),
    op_allowed_fields(Op, OpFields),
    subtract(Keys, OpFields, ExtraKeys),
    (   ExtraKeys == []
    ->  true
    ;   throw(project_kb_query_fault(fields_not_allowed(Op, ExtraKeys)))
    ),
    findall(Key-Value,
            ( member(Key, Keys),
              Key \== op,
              get_dict(Key, Normalized, RawValue),
              normalize_query_field(Key, RawValue, Value)
            ),
            FieldPairs0),
    op_required_fields(Op, Required),
    forall(member(Field, Required),
           (   memberchk(Field, Keys)
           ->  true
           ;   throw(project_kb_query_fault(missing_field(Op, Field)))
           )),
    (   memberchk(Op, [dependencies, impact]),
        \+ memberchk(file, Keys),
        \+ memberchk(symbol, Keys)
    ->  throw(project_kb_query_fault(missing_field(Op, file_or_symbol)))
    ;   true
    ),
    add_query_defaults(Op, OpFields, FieldPairs0, FieldPairs),
    keysort([op-Op|FieldPairs], SortedPairs),
    dict_pairs(Query, project_query, SortedPairs).

query_allowed_fields([op,
                      symbol,
                      kind,
                      file,
                      caller,
                      target,
                      requirement,
                      limit,
                      cursor]).

op_allowed_fields(state, [op]).
op_allowed_fields(resolve_symbol, [op, symbol, kind, limit, cursor]).
op_allowed_fields(definitions, [op, symbol, kind, file, limit, cursor]).
op_allowed_fields(references, [op, symbol, file, limit, cursor]).
op_allowed_fields(calls, [op, symbol, caller, file, limit, cursor]).
op_allowed_fields(imports, [op, file, target, limit, cursor]).
op_allowed_fields(exports, [op, symbol, file, limit, cursor]).
op_allowed_fields(dependencies, [op, file, symbol, limit, cursor]).
op_allowed_fields(impact, [op, symbol, file, limit, cursor]).
op_allowed_fields(evidence, [op, symbol, file, requirement, limit, cursor]).
op_allowed_fields(why, [op, symbol, kind]).

op_required_fields(resolve_symbol, [symbol]).
op_required_fields(references, [symbol]).
op_required_fields(why, [symbol]).
op_required_fields(_, []).

add_query_defaults(state, _, Pairs, Pairs) :- !.
add_query_defaults(_Op, Fields, Pairs0, Pairs) :-
    add_field_default(limit, 50, Fields, Pairs0, Pairs1),
    add_field_default(cursor, 0, Fields, Pairs1, Pairs).

add_field_default(Key, Default, Fields, Pairs0, Pairs) :-
    (   memberchk(Key, Fields),
        \+ member(Key-_, Pairs0)
    ->  append(Pairs0, [Key-Default], Pairs)
    ;   Pairs = Pairs0
    ).

normalize_query_op(Raw, Op) :-
    normalize_text_atom(op, Raw, Op),
    project_kb_query_ops(Ops),
    (   memberchk(Op, Ops)
    ->  true
    ;   throw(project_kb_query_fault(unknown_op(Op)))
    ).

normalize_query_field(symbol, Raw, Atom) :-
    normalize_text_atom(symbol, Raw, Atom).
normalize_query_field(kind, Raw, Kind) :-
    normalize_text_atom(kind, Raw, Kind),
    symbol_kinds(Kinds),
    (   memberchk(Kind, Kinds)
    ->  true
    ;   throw(project_kb_query_fault(invalid_kind(Kind)))
    ).
normalize_query_field(file, Raw, Atom) :-
    normalize_text_atom(file, Raw, Atom).
normalize_query_field(caller, Raw, Atom) :-
    normalize_text_atom(caller, Raw, Atom).
normalize_query_field(target, Raw, Atom) :-
    normalize_text_atom(target, Raw, Atom).
normalize_query_field(requirement, Raw, Atom) :-
    normalize_text_atom(requirement, Raw, Atom).
normalize_query_field(limit, Raw, Limit) :-
    (   integer(Raw),
        Raw >= 1,
        Raw =< 200
    ->  Limit = Raw
    ;   throw(project_kb_query_fault(invalid_limit(Raw)))
    ).
normalize_query_field(cursor, Raw, Cursor) :-
    (   integer(Raw),
        Raw >= 0
    ->  Cursor = Raw
    ;   throw(project_kb_query_fault(invalid_cursor(Raw)))
    ).

normalize_text_atom(_Label, Value, Atom) :-
    atom(Value),
    Value \== '',
    !,
    Atom = Value.
normalize_text_atom(_Label, Value, Atom) :-
    string(Value),
    Value \== "",
    !,
    atom_string(Atom, Value).
normalize_text_atom(Label, Value, _) :-
    throw(project_kb_query_fault(invalid_text(Label, Value))).

closed_query_echo(Query0, Echo) :-
    catch(( closed_data_normalize(Query0, Normalized),
            ( is_dict(Normalized) -> Echo = Normalized ; Echo = none )
          ),
          _,
          Echo = none).

/* -------------------------------------------------------------------------
 * Snapshot seam and freshness gate
 * ---------------------------------------------------------------------- */

snapshot_read_outcome(Registry, Project, Outcome) :-
    catch(raw_snapshot_outcome(Registry, Project, Raw),
          Exception,
          Raw = error(project_snapshot_error{
                          kind:exception,
                          project:Project,
                          detail:safe_exception_value(Exception)
                      })),
    normalize_snapshot_outcome(Raw, Project, Outcome).

raw_snapshot_outcome(Registry, Project, Outcome) :-
    (   snapshot_provider(Registry, Project, ProviderOutcome)
    ->  Outcome = ProviderOutcome
    ;   raw_canonical_snapshot(Registry, Project, Outcome)
    ).

raw_canonical_snapshot(Registry, Project, Outcome) :-
    current_predicate(rlm_project_snapshot:project_kb_snapshot/3),
    !,
    rlm_project_snapshot:project_kb_snapshot(Registry, Project, Outcome).
raw_canonical_snapshot(_, Project,
                       error(project_snapshot_error{
                                 kind:no_snapshot_provider,
                                 project:Project,
                                 message:"no coherent project snapshot provider is available"
                             })).

normalize_snapshot_outcome(ok(Snapshot0), Project, Outcome) :-
    !,
    catch(( closed_data_normalize(Snapshot0, Snapshot),
            Outcome = ok(Snapshot)
          ),
          _,
          Outcome = error(project_snapshot_error{
                              kind:invalid_snapshot_data,
                              project:Project
                          })).
normalize_snapshot_outcome(error(Error0), Project, Outcome) :-
    !,
    catch(( closed_data_normalize(Error0, Error),
            Outcome = error(Error)
          ),
          _,
          Outcome = error(project_snapshot_error{
                              kind:invalid_snapshot_error,
                              project:Project
                          })).
normalize_snapshot_outcome(Other, Project, Outcome) :-
    safe_closed_value(Other, Safe),
    Outcome = error(project_snapshot_error{
                        kind:invalid_snapshot_outcome,
                        project:Project,
                        detail:Safe
                    }).

read_snapshot_eval(Registry, Project, Eval) :-
    snapshot_read_outcome(Registry, Project, Outcome),
    evaluate_snapshot_outcome(Outcome, Project, Eval).

evaluate_snapshot_outcome(ok(Snapshot), Project, Eval) :-
    (   is_dict(Snapshot),
        get_dict(project, Snapshot, SnapshotProject),
        get_dict(revision, Snapshot, Revision),
        get_dict(coherence, Snapshot, Coherence)
    ->  (   SnapshotProject == Project
        ->  coherence_condition(Coherence,
                                Freshness,
                                GateStatus,
                                GateReason),
            Eval = snapshot_eval{revision:Revision,
                                 freshness:Freshness,
                                 coherence:Coherence,
                                 snapshot:Snapshot,
                                 gate_status:GateStatus,
                                 gate_reason:GateReason}
        ;   Eval = snapshot_eval{revision:none,
                                 freshness:unknown,
                                 coherence:unknown,
                                 snapshot:none,
                                 gate_status:blocked,
                                 gate_reason:project_mismatch}
        )
    ;   Eval = snapshot_eval{revision:none,
                             freshness:unknown,
                             coherence:unknown,
                             snapshot:none,
                             gate_status:blocked,
                             gate_reason:invalid_snapshot}
    ).
evaluate_snapshot_outcome(error(Error), _Project, Eval) :-
    Eval = snapshot_eval{revision:none,
                         freshness:unknown,
                         coherence:unknown,
                         snapshot:none,
                         gate_status:blocked,
                         gate_reason:snapshot_unavailable(Error)}.

coherence_condition(complete, current, resolved, none) :- !.
coherence_condition(Coherence, Freshness, GateStatus, GateReason) :-
    nonvar(Coherence),
    compound(Coherence),
    functor(Coherence, partial, Arity),
    Arity >= 1,
    !,
    coherence_parts(Coherence, Stale, Unindexed, Pending, Failed),
    GateReason = partial(stale(Stale),
                         unindexed(Unindexed),
                         pending(Pending),
                         failed(Failed)),
    (   Stale \== []
    ->  Freshness = stale,
        GateStatus = stale
    ;   Freshness = incomplete,
        GateStatus = incomplete
    ).
coherence_condition(Coherence, unknown, blocked, invalid_coherence(Coherence)).

coherence_parts(Coherence, Stale, Unindexed, Pending, Failed) :-
    Coherence =.. [partial|Args],
    component_list(Args, stale, Stale),
    component_list(Args, unindexed, Unindexed),
    component_list(Args, pending, Pending),
    component_list(Args, failed, Failed).

component_list(Args, Name, Value) :-
    (   member(Arg, Args),
        nonvar(Arg),
        compound(Arg),
        functor(Arg, Name, 1),
        arg(1, Arg, Found),
        is_list(Found)
    ->  Value = Found
    ;   Value = []
    ).

/* -------------------------------------------------------------------------
 * Answer construction
 * ---------------------------------------------------------------------- */

make_answer(Query, Status, Eval, Truncated, Extra, Answer) :-
    append(Extra,
           [query-Query,
            status-Status,
            snapshot_revision-Eval.revision,
            freshness-Eval.freshness,
            coherence-Eval.coherence,
            truncated-Truncated
           ],
           Pairs),
    dict_pairs(Answer, project_kb_answer, Pairs).

gated_answer(Query, Eval, Answer) :-
    op_primary_keys(Query.op, Keys),
    empty_key_pairs(Keys, EmptyPairs),
    reason_extra(Eval.gate_reason, ReasonPairs),
    append(EmptyPairs, ReasonPairs, Extra),
    make_answer(Query, Eval.gate_status, Eval, false, Extra, Answer).

op_primary_keys(resolve_symbol, [matches]).
op_primary_keys(definitions, [definitions]).
op_primary_keys(references, [matches]).
op_primary_keys(calls, [matches]).
op_primary_keys(imports, [matches]).
op_primary_keys(exports, [matches]).
op_primary_keys(dependencies, [dependency_path]).
op_primary_keys(impact, [matches]).
op_primary_keys(evidence, [evidence]).
op_primary_keys(why, [matches, provenance_path, evidence]).
op_primary_keys(state, [matches]).

empty_key_pairs([], []).
empty_key_pairs([Key|Keys], [Key-[]|Pairs]) :-
    empty_key_pairs(Keys, Pairs).

reason_extra(none, []) :- !.
reason_extra(Reason, [reason-Reason]).

paged_answer(Query, Status, Eval, Key, Items, Extra0, Answer) :-
    query_limit_cursor(Query, Limit, Cursor),
    paginate(Items, Limit, Cursor, Page, Truncated, NextExtra),
    append(Extra0, [Key-Page|NextExtra], Extra),
    make_answer(Query, Status, Eval, Truncated, Extra, Answer).

query_limit_cursor(Query, Limit, Cursor) :-
    ( get_dict(limit, Query, L) -> Limit = L ; Limit = 50 ),
    ( get_dict(cursor, Query, C) -> Cursor = C ; Cursor = 0 ).

paginate(Items, Limit, Cursor, Page, Truncated, Extra) :-
    drop_n(Cursor, Items, Rest),
    take_n(Limit, Rest, Page, Remainder),
    (   Remainder == []
    ->  Truncated = false,
        Extra = []
    ;   Truncated = true,
        Next is Cursor + Limit,
        Extra = [next_cursor-Next]
    ).

drop_n(0, List, List) :- !.
drop_n(_, [], []) :- !.
drop_n(N, [_|Tail], Rest) :-
    N > 0,
    N1 is N - 1,
    drop_n(N1, Tail, Rest).

take_n(0, List, [], List) :- !.
take_n(_, [], [], []) :- !.
take_n(N, [Head|Tail], [Head|Taken], Rest) :-
    N > 0,
    N1 is N - 1,
    take_n(N1, Tail, Taken, Rest).

answer_evidence(Answer, Evidence) :-
    ( is_dict(Answer), get_dict(evidence, Answer, List), is_list(List)
    ->  Evidence = List
    ;   Evidence = []
    ).

/* -------------------------------------------------------------------------
 * Project file and observation helpers
 * ---------------------------------------------------------------------- */

project_files(Registry, Project, Files) :-
    findall(File, project_source_project_file(Registry, Project, File), Files0),
    sort(Files0, Files).

file_path(Registry, File, Path) :-
    project_source_file(Registry, File, Record),
    (   atom(Record.path)
    ->  Path = Record.path
    ;   string(Record.path)
    ->  atom_string(Path, Record.path)
    ;   Path = Record.path
    ).

resolve_file(Registry, Project, Path, File) :-
    project_files(Registry, Project, Files),
    member(File, Files),
    file_path(Registry, File, FilePath),
    FilePath == Path,
    !.

selected_files(Registry, Project, Query, Outcome) :-
    (   get_dict(file, Query, Path)
    ->  (   resolve_file(Registry, Project, Path, File)
        ->  Outcome = ok([File])
        ;   Outcome = error(unknown_file(Path))
        )
    ;   project_files(Registry, Project, Files),
        Outcome = ok(Files)
    ).

query_opt(Query, Key, Value) :-
    (   get_dict(Key, Query, Found)
    ->  Value = Found
    ;   Value = none
    ).

opt_match(none, _) :- !.
opt_match(Value, Value).

definition_descriptor(Registry, File, Definition, Descriptor) :-
    file_path(Registry, File, Path),
    Span = source_span{file:Path,
                       start_byte:Definition.start_byte,
                       end_byte:Definition.end_byte},
    SymbolRef = symbol_ref{name:Definition.name,
                           kind:Definition.kind,
                           occurrence:definition},
    Descriptor = project_definition{
                     id:Definition.id,
                     symbol:Definition.symbol,
                     symbol_ref:SymbolRef,
                     name:Definition.name,
                     kind:Definition.kind,
                     file:File,
                     path:Path,
                     span:Span,
                     start_byte:Definition.start_byte,
                     end_byte:Definition.end_byte,
                     start_point:Definition.start_point,
                     end_point:Definition.end_point,
                     extraction:Definition.extraction,
                     provenance:Definition.provenance
                 }.

reference_descriptor(Registry, File, Reference, Descriptor) :-
    file_path(Registry, File, Path),
    Span = source_span{file:Path,
                       start_byte:Reference.start_byte,
                       end_byte:Reference.end_byte},
    Descriptor = project_reference{
                     id:Reference.id,
                     name:Reference.name,
                     kind:Reference.kind,
                     file:File,
                     path:Path,
                     span:Span,
                     start_byte:Reference.start_byte,
                     end_byte:Reference.end_byte,
                     start_point:Reference.start_point,
                     end_point:Reference.end_point,
                     extraction:Reference.extraction,
                     provenance:Reference.provenance
                 }.

call_descriptor(Registry, File, Call, CallerName, CallerId, Descriptor) :-
    file_path(Registry, File, Path),
    Span = source_span{file:Path,
                       start_byte:Call.start_byte,
                       end_byte:Call.end_byte},
    Descriptor = project_call{
                     id:Call.id,
                     callee:Call.callee,
                     caller:CallerName,
                     caller_id:CallerId,
                     file:File,
                     path:Path,
                     span:Span,
                     start_byte:Call.start_byte,
                     end_byte:Call.end_byte,
                     start_point:Call.start_point,
                     end_point:Call.end_point,
                     extraction:Call.extraction,
                     provenance:Call.provenance
                 }.

import_descriptor(Registry, File, Import, Resolution, Descriptor) :-
    file_path(Registry, File, Path),
    Span = source_span{file:Path,
                       start_byte:Import.start_byte,
                       end_byte:Import.end_byte},
    Descriptor = project_import{
                     id:Import.id,
                     target:Import.target,
                     alias:Import.alias,
                     resolution:Resolution,
                     file:File,
                     path:Path,
                     span:Span,
                     start_byte:Import.start_byte,
                     end_byte:Import.end_byte,
                     start_point:Import.start_point,
                     end_point:Import.end_point,
                     extraction:Import.extraction,
                     provenance:Import.provenance
                 }.

export_descriptor(Registry, File, Export, Descriptor) :-
    file_path(Registry, File, Path),
    Span = source_span{file:Path,
                       start_byte:Export.start_byte,
                       end_byte:Export.end_byte},
    Descriptor = project_export{
                     id:Export.id,
                     name:Export.name,
                     file:File,
                     path:Path,
                     span:Span,
                     start_byte:Export.start_byte,
                     end_byte:Export.end_byte,
                     start_point:Export.start_point,
                     end_point:Export.end_point,
                     extraction:Export.extraction,
                     provenance:Export.provenance
                 }.

collect_definitions(Registry, Files, SymbolOpt, KindOpt, Descriptors) :-
    findall(Key-Descriptor,
            ( member(File, Files),
              project_semantic_definitions(Registry, File, none, Definition),
              opt_match(SymbolOpt, Definition.name),
              opt_match(KindOpt, Definition.kind),
              definition_descriptor(Registry, File, Definition, Descriptor),
              Key = k(Descriptor.path,
                      Descriptor.start_byte,
                      Descriptor.end_byte,
                      Descriptor.name,
                      Descriptor.kind,
                      Descriptor.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Descriptors).

collect_references(Registry, Files, Symbol, Descriptors) :-
    findall(Key-Descriptor,
            ( member(File, Files),
              project_semantic_references(Registry, File, none, Reference),
              Reference.name == Symbol,
              reference_descriptor(Registry, File, Reference, Descriptor),
              Key = k(Descriptor.path,
                      Descriptor.start_byte,
                      Descriptor.end_byte,
                      Descriptor.name,
                      Descriptor.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Descriptors).

collect_calls(Registry, Files, SymbolOpt, CallerOpt, Descriptors) :-
    findall(Key-Descriptor,
            ( member(File, Files),
              file_definition_descriptors(Registry, File, FileDefs),
              project_semantic_calls(Registry, File, none, Call),
              opt_match(SymbolOpt, Call.callee),
              call_caller(FileDefs, Call, CallerName, CallerId),
              opt_match(CallerOpt, CallerName),
              call_descriptor(Registry,
                              File,
                              Call,
                              CallerName,
                              CallerId,
                              Descriptor),
              Key = k(Descriptor.path,
                      Descriptor.start_byte,
                      Descriptor.end_byte,
                      Descriptor.callee,
                      Descriptor.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Descriptors).

file_definition_descriptors(Registry, File, Descriptors) :-
    findall(Key-Descriptor,
            ( project_semantic_definitions(Registry, File, none, Definition),
              definition_descriptor(Registry, File, Definition, Descriptor),
              Key = k(Descriptor.start_byte,
                      Descriptor.end_byte,
                      Descriptor.name,
                      Descriptor.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Descriptors).

call_caller(FileDefs, Call, CallerName, CallerId) :-
    findall(Size-Descriptor,
            ( member(Descriptor, FileDefs),
              Descriptor.start_byte =< Call.start_byte,
              Call.end_byte =< Descriptor.end_byte,
              Size is Descriptor.end_byte - Descriptor.start_byte
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    (   Pairs = [_-Descriptor|_]
    ->  CallerName = Descriptor.name,
        CallerId = Descriptor.id
    ;   CallerName = none,
        CallerId = none
    ).

collect_imports(Registry, Project, Files, TargetOpt, Descriptors) :-
    findall(Key-Descriptor,
            ( member(File, Files),
              project_semantic_imports(Registry, File, none, Import),
              opt_match(TargetOpt, Import.target),
              import_resolution_status(Registry, Project, Import, Resolution),
              import_descriptor(Registry,
                                File,
                                Import,
                                Resolution,
                                Descriptor),
              Key = k(Descriptor.path,
                      Descriptor.start_byte,
                      Descriptor.end_byte,
                      Descriptor.target,
                      Descriptor.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Descriptors).

collect_exports(Registry, Files, SymbolOpt, Descriptors) :-
    findall(Key-Descriptor,
            ( member(File, Files),
              project_semantic_exports(Registry, File, none, Export),
              opt_match(SymbolOpt, Export.name),
              export_descriptor(Registry, File, Export, Descriptor),
              Key = k(Descriptor.path,
                      Descriptor.start_byte,
                      Descriptor.end_byte,
                      Descriptor.name,
                      Descriptor.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Descriptors).

/* Resolution ----------------------------------------------------------- */

resolve_symbol_status(Registry, Project, Symbol, Kind, Status, Matches, Reason) :-
    Request = symbol_ref{name:Symbol, kind:Kind},
    project_semantic_resolve(Registry, Project, Request, Outcome),
    resolution_outcome(Registry, Project, Outcome, Status, Matches, Reason).

resolution_outcome(Registry, Project, ok(resolved(Symbol)), resolved, [Match], none) :-
    !,
    symbol_match_descriptor(Registry, Project, Symbol, Match).
resolution_outcome(Registry, Project, ok(ambiguous(Symbols)), ambiguous, Matches, none) :-
    !,
    findall(Match,
            ( member(Symbol, Symbols),
              symbol_match_descriptor(Registry, Project, Symbol, Match)
            ),
            Matches0),
    sort(Matches0, Matches).
resolution_outcome(_, _, ok(unresolved), unresolved, [], none) :- !.
resolution_outcome(_, _, ok(external), external, [], none) :- !.
resolution_outcome(Registry,
                   Project,
                   ok(incomplete(Inner, Missing)),
                   incomplete,
                   Matches,
                   Reason) :-
    !,
    inner_resolution_matches(Registry, Project, Inner, Matches),
    (   nonvar(Missing),
        compound(Missing),
        functor(Missing, missing, 1),
        arg(1, Missing, MissingFiles)
    ->  Reason = missing_files(MissingFiles)
    ;   Reason = missing_files(Missing)
    ).
resolution_outcome(_, _,
                   error(Error),
                   Status,
                   [],
                   Reason) :-
    (   is_dict(Error),
        get_dict(kind, Error, stale_knowledge)
    ->  Status = stale,
        Reason = stale_knowledge(Error)
    ;   Status = error,
        Reason = semantic_error(Error)
    ).
resolution_outcome(_, _, ok(Other), error, [], invalid_resolution(Other)).

inner_resolution_matches(Registry, Project, ambiguous(Symbols), Matches) :-
    !,
    findall(Match,
            ( member(Symbol, Symbols),
              symbol_match_descriptor(Registry, Project, Symbol, Match)
            ),
            Matches0),
    sort(Matches0, Matches).
inner_resolution_matches(_, _, resolved(Symbol), [Match]) :-
    !,
    symbol_match_descriptor_from_symbol(Symbol, Match).
inner_resolution_matches(_, _, _, []).

symbol_match_descriptor(Registry, Project, Symbol, Match) :-
    Symbol = project_symbol(_SymbolProject, Name, Kind, DefId),
    (   symbol_definition(Registry, Project, DefId, File, Definition)
    ->  file_path(Registry, File, Path),
        Span = source_span{file:Path,
                           start_byte:Definition.start_byte,
                           end_byte:Definition.end_byte},
        Match = project_symbol_match{
                    symbol:Symbol,
                    observation:Definition.id,
                    name:Name,
                    kind:Kind,
                    file:File,
                    path:Path,
                    span:Span,
                    symbol_ref:symbol_ref{name:Name,
                                          kind:Kind,
                                          occurrence:definition},
                    provenance:Definition.provenance
                }
    ;   Match = project_symbol_match{
                    symbol:Symbol,
                    observation:none,
                    name:Name,
                    kind:Kind,
                    file:none,
                    path:none,
                    span:none,
                    symbol_ref:symbol_ref{name:Name,
                                          kind:Kind,
                                          occurrence:definition},
                    provenance:none
                }
    ).

symbol_match_descriptor_from_symbol(Symbol, Match) :-
    Symbol = project_symbol(_, Name, Kind, DefId),
    Match = project_symbol_match{symbol:Symbol,
                                 observation:DefId,
                                 name:Name,
                                 kind:Kind,
                                 file:none,
                                 path:none,
                                 span:none,
                                 symbol_ref:symbol_ref{name:Name,
                                                       kind:Kind,
                                                       occurrence:definition},
                                 provenance:none}.

symbol_definition(Registry, Project, DefId, File, Definition) :-
    project_files(Registry, Project, Files),
    member(File, Files),
    project_semantic_definitions(Registry, File, none, Definition),
    Definition.id == DefId,
    !.

definition_by_id(Registry, Project, DefId, File, Definition) :-
    symbol_definition(Registry, Project, DefId, File, Definition).

import_resolution_status(Registry, Project, Import, Status) :-
    project_semantic_resolve(Registry, Project, import(Import), Outcome),
    import_resolution_outcome(Outcome, Status).

import_resolution_outcome(ok(resolved(file(_))), resolved) :- !.
import_resolution_outcome(ok(ambiguous(_)), ambiguous) :- !.
import_resolution_outcome(ok(external), external) :- !.
import_resolution_outcome(ok(unresolved), unresolved) :- !.
import_resolution_outcome(ok(incomplete(_, _)), incomplete) :- !.
import_resolution_outcome(error(Error), Status) :-
    ( is_dict(Error), get_dict(kind, Error, stale_knowledge)
    -> Status = stale
    ;  Status = error
    ).

/* -------------------------------------------------------------------------
 * Op execution
 * ---------------------------------------------------------------------- */

run_op_answer(resolve_symbol, Query, Eval, Registry, Project, Answer) :-
    !,
    Query.symbol = Symbol,
    query_opt(Query, kind, KindOpt),
    ( KindOpt == none -> Kind = none ; Kind = KindOpt ),
    resolve_symbol_status(Registry, Project, Symbol, Kind, Status, Matches, Reason),
    reason_extra(Reason, ReasonExtra),
    paged_answer(Query, Status, Eval, matches, Matches, ReasonExtra, Answer).

run_op_answer(definitions, Query, Eval, Registry, Project, Answer) :-
    !,
    selected_files(Registry, Project, Query, FileOutcome),
    (   FileOutcome = error(unknown_file(Path))
    ->  make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [definitions-[], reason-unknown_file(Path)],
                    Answer)
    ;   FileOutcome = ok(Files),
        query_opt(Query, symbol, SymbolOpt),
        query_opt(Query, kind, KindOpt),
        collect_definitions(Registry, Files, SymbolOpt, KindOpt, Descriptors),
        definition_list_status(SymbolOpt, Descriptors, Status, Reason),
        reason_extra(Reason, ReasonExtra),
        paged_answer(Query,
                     Status,
                     Eval,
                     definitions,
                     Descriptors,
                     ReasonExtra,
                     Answer)
    ).

definition_list_status(none, _Descriptors, resolved, none) :- !.
definition_list_status(_Symbol, Descriptors, Status, none) :-
    length(Descriptors, Count),
    (   Count =:= 0 -> Status = unresolved
    ;   Count =:= 1 -> Status = resolved
    ;   Status = ambiguous
    ).

run_op_answer(references, Query, Eval, Registry, Project, Answer) :-
    !,
    Query.symbol = Symbol,
    selected_files(Registry, Project, Query, FileOutcome),
    (   FileOutcome = error(unknown_file(Path))
    ->  make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [matches-[], reason-unknown_file(Path)],
                    Answer)
    ;   FileOutcome = ok(Files),
        collect_references(Registry, Files, Symbol, Descriptors),
        reference_list_status(Registry,
                              Project,
                              Symbol,
                              Descriptors,
                              Status,
                              Reason),
        reason_extra(Reason, ReasonExtra),
        paged_answer(Query,
                     Status,
                     Eval,
                     matches,
                     Descriptors,
                     ReasonExtra,
                     Answer)
    ).

reference_list_status(_Registry, _Project, _Symbol, Descriptors, resolved, none) :-
    Descriptors \== [],
    !.
reference_list_status(Registry, Project, Symbol, [], Status, Reason) :-
    resolve_symbol_status(Registry, Project, Symbol, none, Status, _Matches, Reason).

run_op_answer(calls, Query, Eval, Registry, Project, Answer) :-
    !,
    query_opt(Query, symbol, SymbolOpt),
    query_opt(Query, caller, CallerOpt),
    selected_files(Registry, Project, Query, FileOutcome),
    (   FileOutcome = error(unknown_file(Path))
    ->  make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [matches-[], reason-unknown_file(Path)],
                    Answer)
    ;   FileOutcome = ok(Files),
        collect_calls(Registry, Files, SymbolOpt, CallerOpt, Descriptors),
        call_list_status(Registry,
                         Project,
                         SymbolOpt,
                         CallerOpt,
                         Descriptors,
                         Status,
                         Reason),
        reason_extra(Reason, ReasonExtra),
        paged_answer(Query,
                     Status,
                     Eval,
                     matches,
                     Descriptors,
                     ReasonExtra,
                     Answer)
    ).

call_list_status(_Registry, _Project, _SymbolOpt, _CallerOpt, Descriptors, resolved, none) :-
    Descriptors \== [],
    !.
call_list_status(Registry, Project, SymbolOpt, _CallerOpt, [], Status, Reason) :-
    SymbolOpt \== none,
    !,
    resolve_symbol_status(Registry, Project, SymbolOpt, none, Status, _Matches, Reason).
call_list_status(Registry, Project, none, CallerOpt, [], Status, Reason) :-
    CallerOpt \== none,
    !,
    resolve_symbol_status(Registry, Project, CallerOpt, none, Status, _Matches, Reason).
call_list_status(_, _, _, _, [], resolved, none).

run_op_answer(imports, Query, Eval, Registry, Project, Answer) :-
    !,
    query_opt(Query, target, TargetOpt),
    selected_files(Registry, Project, Query, FileOutcome),
    (   FileOutcome = error(unknown_file(Path))
    ->  make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [matches-[], reason-unknown_file(Path)],
                    Answer)
    ;   FileOutcome = ok(Files),
        collect_imports(Registry, Project, Files, TargetOpt, Descriptors),
        import_list_status(TargetOpt, Descriptors, Status, Reason),
        reason_extra(Reason, ReasonExtra),
        paged_answer(Query,
                     Status,
                     Eval,
                     matches,
                     Descriptors,
                     ReasonExtra,
                     Answer)
    ).

import_list_status(none, _Descriptors, resolved, none) :- !.
import_list_status(Target, [], unresolved, import_not_found(Target)) :- !.
import_list_status(_Target, Descriptors, Status, none) :-
    findall(Resolution,
            ( member(Descriptor, Descriptors),
              Resolution = Descriptor.resolution
            ),
            Resolutions0),
    sort(Resolutions0, Resolutions),
    (   memberchk(resolved, Resolutions) -> Status = resolved
    ;   memberchk(ambiguous, Resolutions) -> Status = ambiguous
    ;   memberchk(incomplete, Resolutions) -> Status = incomplete
    ;   memberchk(stale, Resolutions) -> Status = stale
    ;   memberchk(error, Resolutions) -> Status = error
    ;   memberchk(external, Resolutions) -> Status = external
    ;   Status = unresolved
    ).

run_op_answer(exports, Query, Eval, Registry, Project, Answer) :-
    !,
    query_opt(Query, symbol, SymbolOpt),
    selected_files(Registry, Project, Query, FileOutcome),
    (   FileOutcome = error(unknown_file(Path))
    ->  make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [matches-[], reason-unknown_file(Path)],
                    Answer)
    ;   FileOutcome = ok(Files),
        collect_exports(Registry, Files, SymbolOpt, Descriptors),
        export_list_status(Registry,
                           Project,
                           SymbolOpt,
                           Descriptors,
                           Status,
                           Reason),
        reason_extra(Reason, ReasonExtra),
        paged_answer(Query,
                     Status,
                     Eval,
                     matches,
                     Descriptors,
                     ReasonExtra,
                     Answer)
    ).

export_list_status(_Registry, _Project, _SymbolOpt, Descriptors, resolved, none) :-
    Descriptors \== [],
    !.
export_list_status(Registry, Project, SymbolOpt, [], Status, Reason) :-
    SymbolOpt \== none,
    !,
    resolve_symbol_status(Registry, Project, SymbolOpt, none, Status, _Matches, Reason).
export_list_status(_, _, _, [], resolved, none).

/* Dependencies --------------------------------------------------------- */

run_op_answer(dependencies, Query, Eval, Registry, Project, Answer) :-
    !,
    dependency_start(Registry, Project, Query, StartOutcome),
    dependency_answer(StartOutcome, Query, Eval, Registry, Project, Answer).

dependency_start(Registry, Project, Query, StartOutcome) :-
    (   get_dict(file, Query, Path)
    ->  (   resolve_file(Registry, Project, Path, File)
        ->  StartOutcome = ok([File])
        ;   StartOutcome = error(unknown_file(Path))
        )
    ;   get_dict(symbol, Query, Symbol),
        resolve_symbol_status(Registry, Project, Symbol, none, Status, Matches, Reason),
        (   Status == resolved
        ->  symbol_match_files(Matches, Files),
            (   Files == []
            ->  StartOutcome = error(missing_definition_file(Symbol))
            ;   StartOutcome = ok(Files)
            )
        ;   StartOutcome = resolution(Status, Matches, Reason)
        )
    ).

symbol_match_files(Matches, Files) :-
    findall(File,
            ( member(Match, Matches),
              Match.file \== none,
              File = Match.file
            ),
            Files0),
    sort(Files0, Files).

dependency_answer(ok(Starts), Query, Eval, Registry, Project, Answer) :-
    !,
    file_dep_edges(Registry, Project, Edges),
    findall(PathRecord,
            ( member(Start, Starts),
              file_path(Registry, Start, StartPath),
              dependency_paths_from(Start, StartPath, Edges, Paths),
              member(PathRecord, Paths)
            ),
            Records0),
    sort_dependency_records(Records0, Records),
    paged_answer(Query, resolved, Eval, dependency_path, Records, [], Answer).
dependency_answer(error(unknown_file(Path)), Query, Eval, _, _, Answer) :-
    !,
    make_answer(Query,
                unresolved,
                Eval,
                false,
                [dependency_path-[], reason-unknown_file(Path)],
                Answer).
dependency_answer(error(missing_definition_file(Symbol)), Query, Eval, _, _, Answer) :-
    !,
    make_answer(Query,
                unresolved,
                Eval,
                false,
                [dependency_path-[], reason-missing_definition_file(Symbol)],
                Answer).
dependency_answer(resolution(Status, Matches, Reason), Query, Eval, _, _, Answer) :-
    !,
    reason_extra(Reason, ReasonExtra),
    Extra0 = [dependency_path-[]|ReasonExtra],
    ( Matches == [] -> Extra = Extra0 ; Extra = [matches-Matches|Extra0] ),
    make_answer(Query, Status, Eval, false, Extra, Answer).

file_dep_edges(Registry, Project, Edges) :-
    project_files(Registry, Project, Files),
    findall(Key-Edge,
            ( member(From, Files),
              member(To, Files),
              project_semantic_file_dependencies(Registry,
                                                 Project,
                                                 From,
                                                 To,
                                                 Support),
              file_path(Registry, From, FromPath),
              file_path(Registry, To, ToPath),
              support_provenance(Registry, From, Support, Provenance),
              Edge = dep_edge(From,
                              To,
                              FromPath,
                              ToPath,
                              Support,
                              Provenance),
              support_observation(Support, ObservationId),
              Key = k(FromPath, ToPath, ObservationId)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Edges).

support_provenance(Registry, File, Support, Provenance) :-
    support_observation(Support, ObservationId),
    findall(Import,
            ( project_semantic_imports(Registry, File, none, Import),
              Import.id == ObservationId
            ),
            Imports),
    (   Imports = [First|_]
    ->  Provenance = First.provenance
    ;   Provenance = none
    ).

support_observation(Support, Id) :-
    is_dict(Support),
    ( get_dict(observation, Support, Id) -> true ; Id = none ).

dependency_paths_from(Start, StartPath, Edges, Records) :-
    Visited = [Start],
    Queue = [q(Start, [Start], [StartPath], [])],
    bfs_dependency(Queue,
                   Edges,
                   Start,
                   StartPath,
                   Visited,
                   [],
                   RecordsRev),
    reverse(RecordsRev, Records).

bfs_dependency([], _, _, _, _, Acc, Acc).
bfs_dependency([q(Node, FilesRev, PathsRev, StepsRev)|Queue],
               Edges,
               Start,
               StartPath,
               Visited0,
               Acc0,
               Acc) :-
    findall(Edge,
            ( member(Edge, Edges),
              Edge = dep_edge(Node, _, _, _, _, _)
            ),
            NodeEdges),
    expand_dep_edges(NodeEdges,
                     Node,
                     FilesRev,
                     PathsRev,
                     StepsRev,
                     Start,
                     StartPath,
                     Visited0,
                     Queue,
                     Acc0,
                     Visited1,
                     Queue1,
                     Acc1),
    bfs_dependency(Queue1,
                   Edges,
                   Start,
                   StartPath,
                   Visited1,
                   Acc1,
                   Acc).

expand_dep_edges([], _, _, _, _, _, _, Visited, Queue, Acc, Visited, Queue, Acc).
expand_dep_edges([Edge|Edges],
                 Node,
                 FilesRev,
                 PathsRev,
                 StepsRev,
                 Start,
                 StartPath,
                 Visited0,
                 Queue0,
                 Acc0,
                 Visited,
                 Queue,
                 Acc) :-
    Edge = dep_edge(From,
                    To,
                    FromPath,
                    ToPath,
                    Support,
                    Provenance),
    (   From == Node,
        memberchk(To, Visited0)
    ->  expand_dep_edges(Edges,
                         Node,
                         FilesRev,
                         PathsRev,
                         StepsRev,
                         Start,
                         StartPath,
                         Visited0,
                         Queue0,
                         Acc0,
                         Visited,
                         Queue,
                         Acc)
    ;   Step = project_dependency_step{
                   from:From,
                   from_path:FromPath,
                   to:To,
                   to_path:ToPath,
                   support:Support,
                   provenance:Provenance
               },
        FilesRev1 = [To|FilesRev],
        PathsRev1 = [ToPath|PathsRev],
        StepsRev1 = [Step|StepsRev],
        reverse(FilesRev1, Files),
        reverse(PathsRev1, Paths),
        reverse(StepsRev1, Steps),
        Record = project_dependency_path{
                     from:Start,
                     from_path:StartPath,
                     to:To,
                     to_path:ToPath,
                     files:Files,
                     paths:Paths,
                     steps:Steps
                 },
        Visited1 = [To|Visited0],
        append(Queue0,
               [q(To, FilesRev1, PathsRev1, StepsRev1)],
               Queue1),
        Acc1 = [Record|Acc0],
        expand_dep_edges(Edges,
                         Node,
                         FilesRev,
                         PathsRev,
                         StepsRev,
                         Start,
                         StartPath,
                         Visited1,
                         Queue1,
                         Acc1,
                         Visited,
                         Queue,
                         Acc)
    ).

sort_dependency_records(Records0, Records) :-
    findall(Key-Record,
            ( member(Record, Records0),
              Key = k(Record.from_path,
                      Record.to_path,
                      Record.from,
                      Record.to)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Records).

/* Impact --------------------------------------------------------------- */

run_op_answer(impact, Query, Eval, Registry, Project, Answer) :-
    !,
    query_opt(Query, symbol, SymbolOpt),
    query_opt(Query, file, FileOpt),
    (   SymbolOpt \== none
    ->  impact_symbol(Registry,
                      Project,
                      Query,
                      SymbolOpt,
                      Eval,
                      Answer)
    ;   FileOpt \== none
    ->  impact_file(Registry, Project, Query, FileOpt, Eval, Answer)
    ;   make_answer(Query,
                    blocked,
                    Eval,
                    false,
                    [matches-[], reason-missing_argument(impact, symbol_or_file)],
                    Answer)
    ).

impact_symbol(Registry, Project, Query, Symbol, Eval, Answer) :-
    query_opt(Query, kind, KindOpt),
    ( KindOpt == none -> Kind = none ; Kind = KindOpt ),
    resolve_symbol_status(Registry, Project, Symbol, Kind, Status, SymbolMatches, Reason),
    (   Status == resolved
    ->  selected_files(Registry, Project, Query, FileOutcome),
        (   FileOutcome = error(unknown_file(Path))
        ->  make_answer(Query,
                        unresolved,
                        Eval,
                        false,
                        [matches-[], reason-unknown_file(Path)],
                        Answer)
        ;   FileOutcome = ok(Files),
            impact_for_resolved_symbol(Registry,
                                       Project,
                                       Files,
                                       Symbol,
                                       SymbolMatches,
                                       Eval,
                                       Query,
                                       Answer)
        )
    ;   reason_extra(Reason, ReasonExtra),
        paged_answer(Query,
                     Status,
                     Eval,
                     matches,
                     SymbolMatches,
                     ReasonExtra,
                     Answer)
    ).

impact_for_resolved_symbol(Registry,
                           Project,
                           Files,
                           Symbol,
                           SymbolMatches,
                           Eval,
                           Query,
                           Answer) :-
    SymbolMatches = [TargetMatch|_],
    collect_references(Registry, Files, Symbol, References),
    collect_calls(Registry, Files, Symbol, none, DirectCalls),
    all_project_call_edges(Registry, Project, CallEdges),
    reverse_call_closure(CallEdges, Symbol, TransitiveCallers),
    impact_target_files(TargetMatch, TargetFiles),
    findall(TargetItem,
            ( member(File, TargetFiles),
              target_impact_item(TargetMatch, File, TargetItem)
            ),
            TargetItems),
    findall(RefItem,
            ( member(Ref, References),
              ref_impact_item(Ref, RefItem)
            ),
            RefItems),
    findall(CallItem,
            ( member(Call, DirectCalls),
              call_impact_item(Call, CallItem)
            ),
            CallItems),
    findall(TransItem,
            ( member(Trans, TransitiveCallers),
              transitive_impact_item(Trans, Symbol, TransItem)
            ),
            TransItems),
    findall(ImpItem,
            ( member(TargetFile, TargetFiles),
              reverse_importers(Registry, Project, TargetFile, Importers),
              member(ImporterRecord, Importers),
              importer_impact_item(ImporterRecord, ImpItem)
            ),
            ImporterItems),
    append([TargetItems,
            RefItems,
            CallItems,
            TransItems,
            ImporterItems],
           Matches),
    paged_answer(Query, resolved, Eval, matches, Matches, [], Answer).

impact_target_files(TargetMatch, Files) :-
    ( TargetMatch.file == none -> Files = [] ; Files = [TargetMatch.file] ).

target_impact_item(TargetMatch, File, Item) :-
    Item = project_impact{
               impact_kind:target,
               symbol:TargetMatch.symbol,
               symbol_name:TargetMatch.name,
               symbol_kind:TargetMatch.kind,
               file:File,
               path:TargetMatch.path,
               span:TargetMatch.span,
               symbol_ref:TargetMatch.symbol_ref,
               provenance:TargetMatch.provenance
           }.

ref_impact_item(Ref, Item) :-
    Item = project_impact{
               impact_kind:reference,
               symbol:Ref.name,
               observation:Ref.id,
               name:Ref.name,
               file:Ref.file,
               path:Ref.path,
               span:Ref.span,
               provenance:Ref.provenance
           }.

call_impact_item(Call, Item) :-
    Item = project_impact{
               impact_kind:call,
               symbol:Call.callee,
               observation:Call.id,
               caller:Call.caller,
               caller_id:Call.caller_id,
               callee:Call.callee,
               file:Call.file,
               path:Call.path,
               span:Call.span,
               provenance:Call.provenance
           }.

transitive_impact_item(Trans, TargetSymbol, Item) :-
    Trans = call_closure{caller:Caller,
                         chain:Chain,
                         steps:Steps},
    Item = project_impact{
               impact_kind:transitive_caller,
               symbol:TargetSymbol,
               caller:Caller,
               callee:TargetSymbol,
               chain:Chain,
               steps:Steps
           }.

importer_impact_item(ImporterRecord, Item) :-
    Item = project_impact{
               impact_kind:importer,
               symbol:none,
               dependency_path:ImporterRecord
           }.

all_project_call_edges(Registry, Project, Edges) :-
    project_files(Registry, Project, Files),
    collect_calls(Registry, Files, none, none, Calls),
    findall(Key-Edge,
            ( member(Call, Calls),
              Call.caller \== none,
              Edge = call_edge(Call.caller, Call.callee, Call),
              Key = k(Call.caller,
                      Call.callee,
                      Call.path,
                      Call.start_byte,
                      Call.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Edges).

reverse_call_closure(Edges, Target, Records) :-
    Queue = [call_q(Target, [Target], [])],
    reverse_call_bfs(Queue, Edges, Target, [Target], [], Records0),
    sort(Records0, Records).

reverse_call_bfs([], _, _, _, Acc, Acc).
reverse_call_bfs([call_q(Current, Chain, Steps)|Queue],
                 Edges,
                 Target,
                 Visited0,
                 Acc0,
                 Acc) :-
    findall(Edge,
            ( member(Edge, Edges),
              Edge = call_edge(_, Current, _)
            ),
            Incoming),
    reverse_call_expand(Incoming,
                        Chain,
                        Steps,
                        Edges,
                        Target,
                        Visited0,
                        Queue,
                        Acc0,
                        Visited1,
                        Queue1,
                        Acc1),
    reverse_call_bfs(Queue1, Edges, Target, Visited1, Acc1, Acc).

reverse_call_expand([], _, _, _, _, Visited, Queue, Acc, Visited, Queue, Acc).
reverse_call_expand([Edge|Edges],
                    Chain,
                    Steps,
                    AllEdges,
                    Target,
                    Visited0,
                    Queue0,
                    Acc0,
                    Visited,
                    Queue,
                    Acc) :-
    Edge = call_edge(Caller, _Callee, Call),
    (   memberchk(Caller, Visited0)
    ->  reverse_call_expand(Edges,
                            Chain,
                            Steps,
                            AllEdges,
                            Target,
                            Visited0,
                            Queue0,
                            Acc0,
                            Visited,
                            Queue,
                            Acc)
    ;   Step = project_impact_step{
                   from:Caller,
                   to:Call.callee,
                   observation:Call.id,
                   file:Call.file,
                   path:Call.path,
                   span:Call.span,
                   provenance:Call.provenance
               },
        NewChain = [Caller|Chain],
        NewSteps = [Step|Steps],
        (   length(NewChain, ChainLength),
            ChainLength > 2
        ->  Record = call_closure{caller:Caller,
                                  chain:NewChain,
                                  steps:NewSteps},
            Acc1 = [Record|Acc0]
        ;   Acc1 = Acc0
        ),
        Visited1 = [Caller|Visited0],
        QueueItem = call_q(Caller, NewChain, NewSteps),
        append(Queue0, [QueueItem], Queue1),
        reverse_call_expand(Edges,
                            Chain,
                            Steps,
                            AllEdges,
                            Target,
                            Visited1,
                            Queue1,
                            Acc1,
                            Visited,
                            Queue,
                            Acc)
    ).

reverse_importers(Registry, Project, TargetFile, Records) :-
    file_path(Registry, TargetFile, TargetPath),
    file_dep_edges(Registry, Project, Edges),
    Queue = [dep_q(TargetFile, [TargetFile], [TargetPath], [])],
    reverse_import_bfs(Queue,
                       Edges,
                       TargetFile,
                       TargetPath,
                       [TargetFile],
                       [],
                       Records0),
    sort_dependency_records(Records0, Records).

reverse_import_bfs([], _, _, _, _, Acc, Acc).
reverse_import_bfs([dep_q(Current, FilesRev, PathsRev, StepsRev)|Queue],
                   Edges,
                   Target,
                   TargetPath,
                   Visited0,
                   Acc0,
                   Acc) :-
    findall(Edge,
            ( member(Edge, Edges),
              Edge = dep_edge(_, Current, _, _, _, _)
            ),
            Incoming),
    reverse_import_expand(Incoming,
                          FilesRev,
                          PathsRev,
                          StepsRev,
                          Edges,
                          Target,
                          TargetPath,
                          Visited0,
                          Queue,
                          Acc0,
                          Visited1,
                          Queue1,
                          Acc1),
    reverse_import_bfs(Queue1,
                       Edges,
                       Target,
                       TargetPath,
                       Visited1,
                       Acc1,
                       Acc).

reverse_import_expand([], _, _, _, _, _, _, Visited, Queue, Acc, Visited, Queue, Acc).
reverse_import_expand([Edge|Edges],
                      FilesRev,
                      PathsRev,
                      StepsRev,
                      AllEdges,
                      Target,
                      TargetPath,
                      Visited0,
                      Queue0,
                      Acc0,
                      Visited,
                      Queue,
                      Acc) :-
    Edge = dep_edge(From,
                    To,
                    FromPath,
                    ToPath,
                    Support,
                    Provenance),
    (   memberchk(From, Visited0)
    ->  reverse_import_expand(Edges,
                              FilesRev,
                              PathsRev,
                              StepsRev,
                              AllEdges,
                              Target,
                              TargetPath,
                              Visited0,
                              Queue0,
                              Acc0,
                              Visited,
                              Queue,
                              Acc)
    ;   Step = project_dependency_step{
                   from:From,
                   from_path:FromPath,
                   to:To,
                   to_path:ToPath,
                   support:Support,
                   provenance:Provenance
               },
        NewFilesRev = [From|FilesRev],
        NewPathsRev = [FromPath|PathsRev],
        NewStepsRev = [Step|StepsRev],
        reverse(NewFilesRev, Files),
        reverse(NewPathsRev, Paths),
        reverse(NewStepsRev, Steps),
        Record = project_dependency_path{
                     from:From,
                     from_path:FromPath,
                     to:Target,
                     to_path:TargetPath,
                     files:Files,
                     paths:Paths,
                     steps:Steps
                 },
        Visited1 = [From|Visited0],
        QueueItem = dep_q(From, NewFilesRev, NewPathsRev, NewStepsRev),
        append(Queue0, [QueueItem], Queue1),
        Acc1 = [Record|Acc0],
        reverse_import_expand(Edges,
                              FilesRev,
                              PathsRev,
                              StepsRev,
                              AllEdges,
                              Target,
                              TargetPath,
                              Visited1,
                              Queue1,
                              Acc1,
                              Visited,
                              Queue,
                              Acc)
    ).

impact_file(Registry, Project, Query, Path, Eval, Answer) :-
    (   resolve_file(Registry, Project, Path, File)
    ->  file_path(Registry, File, FilePath),
        reverse_importers(Registry, Project, File, Importers),
        TargetItem = project_impact{
                         impact_kind:target_file,
                         symbol:none,
                         file:File,
                         path:FilePath
                     },
        findall(ImporterItem,
                ( member(Importer, Importers),
                  importer_impact_item(Importer, ImporterItem)
                ),
                ImporterItems),
        append([[TargetItem], ImporterItems], Matches),
        paged_answer(Query, resolved, Eval, matches, Matches, [], Answer)
    ;   make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [matches-[], reason-unknown_file(Path)],
                    Answer)
    ).

/* Why / provenance ----------------------------------------------------- */

run_op_answer(why, Query, Eval, Registry, Project, Answer) :-
    !,
    Query.symbol = Symbol,
    query_opt(Query, kind, KindOpt),
    ( KindOpt == none -> Kind = none ; Kind = KindOpt ),
    resolve_symbol_status(Registry, Project, Symbol, Kind, Status, Matches, Reason),
    (   Status == resolved,
        Matches = [Match|_]
    ->  why_resolved(Query, Eval, Registry, Project, Symbol, Match, Answer)
    ;   reason_extra(Reason, ReasonExtra),
        append(ReasonExtra,
               [matches-Matches, provenance_path-[], evidence-[]],
               Extra),
        make_answer(Query, Status, Eval, false, Extra, Answer)
    ).

why_resolved(Query, Eval, Registry, Project, Symbol, Match, Answer) :-
    (   Match.observation \== none,
        definition_by_id(Registry, Project, Match.observation, File, Definition)
    ->  definition_descriptor(Registry, File, Definition, Descriptor),
        evidence_record(definition,
                        Registry,
                        File,
                        Definition,
                        none,
                        Eval,
                        EvidenceRecord),
        snapshot_source_digest(Eval, SourceDigest),
        WhySteps = [project_why_step{
                         step_kind:definition,
                         observation:Descriptor.id,
                         symbol:Descriptor.symbol,
                         name:Descriptor.name,
                         kind:Descriptor.kind,
                         file:Descriptor.file,
                         path:Descriptor.path,
                         span:Descriptor.span
                     },
                     project_why_step{
                         step_kind:source_provenance,
                         provenance:Descriptor.provenance
                     },
                     project_why_step{
                         step_kind:snapshot,
                         revision:Eval.revision,
                         source_digest:SourceDigest,
                         freshness:Eval.freshness,
                         coherence:Eval.coherence
                     }],
        make_answer(Query,
                    resolved,
                    Eval,
                    false,
                    [matches-[Match],
                     provenance_path-WhySteps,
                     evidence-[EvidenceRecord]],
                    Answer)
    ;   make_answer(Query,
                    error,
                    Eval,
                    false,
                    [matches-[Match],
                     provenance_path-[],
                     evidence-[],
                     reason-missing_definition_observation(Symbol)],
                    Answer)
    ).

snapshot_source_digest(Eval, Digest) :-
    (   Eval.snapshot \== none,
        is_dict(Eval.snapshot),
        get_dict(source_digest, Eval.snapshot, Digest)
    ->  true
    ;   Digest = none
    ).

/* Evidence ------------------------------------------------------------- */

run_op_answer(evidence, Query, Eval, Registry, Project, Answer) :-
    !,
    query_opt(Query, symbol, SymbolOpt),
    query_opt(Query, file, FileOpt),
    query_opt(Query, requirement, Requirement),
    evidence_answer(SymbolOpt,
                    FileOpt,
                    Requirement,
                    Query,
                    Eval,
                    Registry,
                    Project,
                    Answer).

evidence_answer(SymbolOpt, _FileOpt, Requirement, Query, Eval, Registry, Project, Answer) :-
    SymbolOpt \== none,
    !,
    selected_files(Registry, Project, Query, FileOutcome),
    (   FileOutcome = error(unknown_file(Path))
    ->  make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [evidence-[], reason-unknown_file(Path)],
                    Answer)
    ;   FileOutcome = ok(Files),
        resolve_symbol_status(Registry,
                              Project,
                              SymbolOpt,
                              none,
                              Status,
                              _Matches,
                              Reason),
        (   Status == resolved
        ->  evidence_for_symbol(Registry,
                                Project,
                                Files,
                                SymbolOpt,
                                Requirement,
                                Eval,
                                Records),
            paged_answer(Query,
                         resolved,
                         Eval,
                         evidence,
                         Records,
                         [],
                         Answer)
        ;   reason_extra(Reason, ReasonExtra),
            append([evidence-[]], ReasonExtra, Extra),
            make_answer(Query, Status, Eval, false, Extra, Answer)
        )
    ).
evidence_answer(none, FileOpt, Requirement, Query, Eval, Registry, Project, Answer) :-
    FileOpt \== none,
    !,
    (   resolve_file(Registry, Project, FileOpt, File)
    ->  evidence_for_file(Registry,
                          Project,
                          File,
                          Requirement,
                          Eval,
                          Records),
        paged_answer(Query, resolved, Eval, evidence, Records, [], Answer)
    ;   make_answer(Query,
                    unresolved,
                    Eval,
                    false,
                    [evidence-[], reason-unknown_file(FileOpt)],
                    Answer)
    ).
evidence_answer(none, none, Requirement, Query, Eval, _Registry, Project, Answer) :-
    snapshot_evidence_record(Project, Requirement, Eval, Record),
    paged_answer(Query, resolved, Eval, evidence, [Record], [], Answer).

evidence_for_symbol(Registry,
                    _Project,
                    Files,
                    Symbol,
                    Requirement,
                    Eval,
                    Records) :-
    findall(Key-Record,
            ( member(File, Files),
              project_semantic_definitions(Registry, File, none, Definition),
              Definition.name == Symbol,
              evidence_record(definition,
                              Registry,
                              File,
                              Definition,
                              Requirement,
                              Eval,
                              Record),
              Key = k(Record.path,
                      Record.span.start_byte,
                      definition,
                      Record.observation)
            ),
            DefPairs),
    findall(Key-Record,
            ( member(File, Files),
              project_semantic_references(Registry, File, none, Reference),
              Reference.name == Symbol,
              evidence_record(reference,
                              Registry,
                              File,
                              Reference,
                              Requirement,
                              Eval,
                              Record),
              Key = k(Record.path,
                      Record.span.start_byte,
                      reference,
                      Record.observation)
            ),
            RefPairs),
    findall(Key-Record,
            ( member(File, Files),
              project_semantic_calls(Registry, File, none, Call),
              Call.callee == Symbol,
              evidence_record(call,
                              Registry,
                              File,
                              Call,
                              Requirement,
                              Eval,
                              Record),
              Key = k(Record.path,
                      Record.span.start_byte,
                      call,
                      Record.observation)
            ),
            CallPairs),
    findall(Key-Record,
            ( member(File, Files),
              project_semantic_exports(Registry, File, none, Export),
              Export.name == Symbol,
              evidence_record(export,
                              Registry,
                              File,
                              Export,
                              Requirement,
                              Eval,
                              Record),
              Key = k(Record.path,
                      Record.span.start_byte,
                      export,
                      Record.observation)
            ),
            ExportPairs),
    append([DefPairs, RefPairs, CallPairs, ExportPairs], Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Records).

evidence_for_file(Registry, _Project, File, Requirement, Eval, Records) :-
    findall(Key-Record,
            ( member(Kind,
                     [definition, reference, call, import, export]),
              file_observation(Registry, File, Kind, Observation),
              evidence_record(Kind,
                              Registry,
                              File,
                              Observation,
                              Requirement,
                              Eval,
                              Record),
              Key = k(Record.path,
                      Record.span.start_byte,
                      Kind,
                      Record.observation)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Records).

file_observation(Registry, File, definition, Observation) :-
    project_semantic_definitions(Registry, File, none, Observation).
file_observation(Registry, File, reference, Observation) :-
    project_semantic_references(Registry, File, none, Observation).
file_observation(Registry, File, call, Observation) :-
    project_semantic_calls(Registry, File, none, Observation).
file_observation(Registry, File, import, Observation) :-
    project_semantic_imports(Registry, File, none, Observation).
file_observation(Registry, File, export, Observation) :-
    project_semantic_exports(Registry, File, none, Observation).

evidence_record(Kind,
                Registry,
                File,
                Observation,
                Requirement,
                Eval,
                Record) :-
    file_path(Registry, File, Path),
    Span = source_span{file:Path,
                       start_byte:Observation.start_byte,
                       end_byte:Observation.end_byte},
    evidence_subject(Kind, Observation, Subject),
    Record = project_evidence{
                 kind:Kind,
                 subject:Subject,
                 observation:Observation.id,
                 file:File,
                 path:Path,
                 span:Span,
                 requirement:Requirement,
                 provenance:Observation.provenance,
                 snapshot_revision:Eval.revision,
                 freshness:Eval.freshness
             }.

evidence_subject(definition, Observation, Observation.name) :- !.
evidence_subject(reference, Observation, Observation.name) :- !.
evidence_subject(call, Observation, Observation.callee) :- !.
evidence_subject(import, Observation, Observation.target) :- !.
evidence_subject(export, Observation, Observation.name) :- !.
evidence_subject(_, Observation, Observation.id).

snapshot_evidence_record(Project, Requirement, Eval, Record) :-
    snapshot_source_digest(Eval, SourceDigest),
    Record = project_evidence{
                 kind:snapshot,
                 subject:Project,
                 observation:none,
                 file:none,
                 path:none,
                 span:none,
                 requirement:Requirement,
                 provenance:project_snapshot_provenance{
                                project:Project,
                                revision:Eval.revision,
                                source_digest:SourceDigest,
                                coherence:Eval.coherence
                            },
                 snapshot_revision:Eval.revision,
                 freshness:Eval.freshness
             }.

/* State ---------------------------------------------------------------- */

run_state(Query, Eval, Answer, Evidence) :-
    Evidence = [],
    reason_extra(Eval.gate_reason, ReasonExtra),
    (   Eval.snapshot \== none,
        Eval.gate_status \== blocked,
        is_dict(Eval.snapshot)
    ->  state_record(Eval.snapshot, Eval, Record),
        make_answer(Query,
                    Eval.gate_status,
                    Eval,
                    false,
                    [matches-[Record]|ReasonExtra],
                    Answer)
    ;   make_answer(Query,
                    Eval.gate_status,
                    Eval,
                    false,
                    [matches-[]|ReasonExtra],
                    Answer)
    ).

state_record(Snapshot, Eval, Record) :-
    Project = Snapshot.project,
    snapshot_optional(Snapshot, source_digest, none, SourceDigest),
    snapshot_optional(Snapshot, parser_set, none, ParserSet),
    snapshot_optional(Snapshot, grammar_set, none, GrammarSet),
    snapshot_optional(Snapshot, pack_versions, none, PackVersions),
    snapshot_optional(Snapshot, normalization_version, none, Normalization),
    snapshot_optional(Snapshot, created_at, none, CreatedAt),
    snapshot_optional(Snapshot, files, [], Files),
    (   is_list(Files)
    ->  length(Files, FileCount)
    ;   FileCount = 0
    ),
    Record = project_state{
                 project:Project,
                 revision:Eval.revision,
                 source_digest:SourceDigest,
                 parser_set:ParserSet,
                 grammar_set:GrammarSet,
                 pack_versions:PackVersions,
                 normalization_version:Normalization,
                 coherence:Eval.coherence,
                 file_count:FileCount,
                 created_at:CreatedAt
             }.

snapshot_optional(Snapshot, Key, Default, Value) :-
    ( get_dict(Key, Snapshot, Found) -> Value = Found ; Value = Default ).

/* -------------------------------------------------------------------------
 * Shared error / safety helpers
 * ---------------------------------------------------------------------- */

control_exception(rlm_async_cancelled(_)).
control_exception(rlm_cancelled(_)).
control_exception(chain_cancelled(_)).
control_exception(graph_cancelled(_)).
control_exception(cancelled(_)).
control_exception('$aborted').
control_exception(abort).
control_exception(time_limit_exceeded).
control_exception(inference_limit_exceeded).
control_exception(time_limit_exceeded(_)).
control_exception(error(Inner, _)) :-
    control_exception(Inner).

safe_exception_value(Exception, Safe) :-
    catch(( closed_data_normalize(Exception, Normalized),
            (   ground(Normalized),
                acyclic_term(Normalized)
            ->  Safe = Normalized
            ;   fallback_exception_atom(Exception, Safe)
            )
          ),
          _,
          fallback_exception_atom(Exception, Safe)).

fallback_exception_atom(Exception, Safe) :-
    term_string(Exception, Text, [quoted(true), max_depth(8)]),
    Safe = Text.

safe_closed_value(Value0, Value) :-
    catch(( closed_data_normalize(Value0, Normalized),
            ground(Normalized),
            acyclic_term(Normalized)
          ),
          _,
          Normalized = invalid_value),
    (   var(Normalized)
    ->  Value = invalid_value
    ;   Value = Normalized
    ).
