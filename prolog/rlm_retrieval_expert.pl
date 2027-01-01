:- module(rlm_retrieval_expert,
          [ rlm_retrieval_expert_ready/0,
            expert_contract/1,
            retrieval_expert_register/6,
            retrieval_handler/3,
            retrieval_handler/4,
            retrieval_query_classes/1,
            retrieval_strategies/1,
            retrieval_evidence_kinds/1,
            retrieval_attempt_reset/0,
            retrieval_attempt_reset/2,
            retrieval_attempt_stats/3
          ]).

/** <module> Deterministic read-only retrieval and evidence expert

This module is the generic runtime/contract integration for the #417
retrieval/evidence expert slice.  It is backend-neutral and provider-free:
every normal planning/selection run executes zero model calls, consults the
bound Project Knowledge expert first, and consumes retrieval results only
through a trusted host sensor seam.

Key invariants:

  * Project Knowledge (`project_knowledge` expert, `project_kb/1`) is always
    consulted before any external/lexical/vector retrieval work.
  * Exact/structural/graph symbolic routes precede vector/lexical/external
    work.  When Project Knowledge already satisfies a current need, no
    expensive retrieval backend is invoked.
  * Strategy/source selection is deterministic and explainable from closed
    rules plus observed state (Project-KB answer, available backends,
    configured corroboration/freshness rules, and bounded attempt state).
  * Evidence records distinguish retrieved observation, derived relation,
    candidate, corroborated, conflicting, stale, and missing evidence, and
    preserve provenance, snapshot references, backend-local rank data, and
    dependence/origin components.
  * Stale evidence cannot satisfy a current-evidence requirement.
  * Weak sources and configured profiles request independent corroboration;
    same-origin/retriever agreement is not independent corroboration.
  * Conflicting evidence is preserved, never collapsed into one answer.
  * Repeated equivalent failed retrieval reaches a bounded exhausted state.
  * Optional model expansion is host-configured, separately traced/metered,
    and can only add candidate evidence, never authoritative evidence.
  * No retrieval backend, embedding implementation, parser, index, scheduler,
    filesystem, network, or process authority is introduced here.

Trusted host seams for #219/backend integration and tests:

  * rlm_retrieval_expert:retrieval_observation_provider(
        +Registry, +Project, +SensorRequest, -Outcome)
  * rlm_retrieval_expert:retrieval_expansion_provider(
        +Registry, +Project, +ExpansionRequest, -Outcome)

Both predicates are dynamic, expected to be installed by a trusted host (or
test fixture), keyed by the exact `(Registry, Project)` pair, and never
derived from model input.
*/

:- use_module(library(apply), [maplist/2, maplist/3, foldl/4]).
:- use_module(library(lists),
              [ append/3,
                member/2,
                memberchk/2,
                reverse/2,
                subtract/3
              ]).
:- use_module(library(pairs), [pairs_keys/2, pairs_values/2]).
:- use_module(rlm_closed_data).
:- use_module(rlm_expert).
:- use_module(rlm_expert_tool).
:- use_module(rlm_project_source).
:- use_module(rlm_tool).

:- dynamic retrieval_observation_provider/4.
:- dynamic retrieval_expansion_provider/4.
:- dynamic retrieval_attempt_state/7.

rlm_retrieval_expert_ready.

/* -------------------------------------------------------------------------
 * Public contract, closed enums, defaults
 * ---------------------------------------------------------------------- */

expert_contract(Contract) :-
    Contract = expert_contract{
                   id:retrieval_evidence,
                   version:1,
                   accepts:[retrieval_query/1],
                   produces:retrieval_answer,
                   specialties:[retrieval,
                                evidence,
                                strategy,
                                provenance,
                                gaps],
                   applicability:none,
                   priority:0,
                   requires:[],
                   observations:[retrieval_request,
                                 project_kb_answer,
                                 retrieval_observation,
                                 retrieval_gap],
                   effects:[],
                   fallback:none,
                   child_policy:children,
                   limits:expert_limits{max_depth:4,
                                        max_invocations:16},
                   handler:rlm_retrieval_expert:retrieval_handler
               }.

retrieval_query_classes([identifier,
                         symbol_relation,
                         dependency,
                         lexical,
                         conceptual,
                         broad_question]).

retrieval_strategies([exact,
                      structural,
                      graph,
                      lexical,
                      vector,
                      hybrid,
                      external]).

retrieval_evidence_kinds([retrieved_observation,
                          derived_relation,
                          candidate,
                          corroborated,
                          conflicting,
                          stale,
                          missing]).

retrieval_profiles([standard, current, verify, contested, action_sensitive]).

retrieval_freshness_values([current, any]).

retrieval_source_classes([project_kb, lexical, vector, external]).

retrieval_backends([lexical, vector, external]).

retrieval_trust_classes([trusted, observed, weak, unresolved]).

retrieval_coverage_values([exhaustive_for_declared_fragment,
                           bounded_structural,
                           heuristic,
                           partial_backend,
                           unknown]).

retrieval_observation_statuses([retrieved_observation, derived_relation]).

default_retrieval_options(
    retrieval_options{max_attempts:3,
                      min_independent_origins:2,
                      backends:[external, lexical, vector],
                      model_expansion:disabled,
                      namespace:default}).

/* -------------------------------------------------------------------------
 * Registration and canonical tool projection
 * ---------------------------------------------------------------------- */

retrieval_expert_register(Tools, Experts, Registry, Project, Options, Outcome) :-
    catch(retrieval_expert_register_(Tools,
                                     Experts,
                                     Registry,
                                     Project,
                                     Options,
                                     Outcome),
          Exception,
          registration_exception(Exception, Outcome)).

retrieval_expert_register_(Tools, Experts, Registry, Project, Options, Outcome) :-
    normalize_registration_options(Options, OptionDict),
    (   catch(project_source_project(Registry, Project, _),
              Exception,
              registration_exception(Exception, _)) -> true
    ;   throw(retrieval_fault(unknown_project(Project)))
    ),
    expert_contract(Template),
    Binding = retrieval_binding(Registry, Project, OptionDict),
    BoundHandler = rlm_retrieval_expert:retrieval_handler(Binding),
    put_dict(handler, Template, BoundHandler, Contract),
    (   expert_register(Experts, Contract, RegOutcome)
    ->  true
    ;   throw(retrieval_fault(invalid_expert_registry(RegOutcome)))
    ),
    (   RegOutcome = ok(_)
    ->  retrieval_projection(Projection),
        (   expert_tool_register(Tools,
                                 Experts,
                                 retrieval_evidence,
                                 Projection,
                                 ToolOutcome)
        ->  true
        ;   throw(retrieval_fault(invalid_tool_registry(ToolOutcome)))
        ),
        (   ToolOutcome = ok(Schema)
        ->  Outcome = ok(retrieval_expert{
                             expert_id:retrieval_evidence,
                             tool:retrieval_query,
                             project:Project,
                             options:OptionDict,
                             schema:Schema
                         })
        ;   expert_unregister(Experts, retrieval_evidence, _),
            Outcome = error(retrieval_expert_error{
                                kind:tool_registration_failed,
                                detail:ToolOutcome,
                                message:"retrieval_query tool projection failed"
                            })
        )
    ;   Outcome = error(retrieval_expert_error{
                            kind:expert_registration_failed,
                            detail:RegOutcome,
                            message:"retrieval_evidence expert registration failed"
                        })
    ).

retrieval_projection(Projection) :-
    retrieval_argument_schema(ArgumentSchema),
    Projection = expert_tool{
                     name:retrieval_query,
                     goal:retrieval_query/1,
                     description:"Deterministic read-only retrieval/evidence planning and evidence-gap query. Consults the Project Knowledge expert first, selects exact/structural/graph/lexical/vector/hybrid/external strategies deterministically with zero model calls, and returns structured evidence with provenance, conflicts, staleness, gaps, and TAPS-style coverage receipts.",
                     arguments_schema:ArgumentSchema,
                     limits:limits{time_limit:2.0,
                                   max_output_bytes:131072,
                                   inferences:300000}
                 }.

retrieval_argument_schema(Schema) :-
    retrieval_query_classes(Classes),
    retrieval_profiles(Profiles),
    retrieval_freshness_values(FreshnessValues),
    retrieval_source_classes(SourceClasses),
    Schema = _{
                 type:object,
                 required:[arguments],
                 additional_properties:false,
                 properties:_{
                     arguments:_{
                         type:array,
                         description:"Exactly one closed retrieval_request{...} dict; no handler, root, registry, project, capability, trust, pin, or mandatory fields are accepted.",
                         items:_{
                             type:object,
                             required:[need, query_class],
                             additional_properties:false,
                             properties:_{
                                 need:_{
                                     type:string,
                                     description:"Natural-language or symbolic information need text."
                                 },
                                 query_class:_{
                                     type:string,
                                     enum:Classes,
                                     description:"Closed query class driving deterministic strategy selection."
                                 },
                                 symbol:_{
                                     type:string,
                                     description:"Optional symbol/identifier seed. Required for identifier and symbol_relation; identifier or file for dependency."
                                 },
                                 file:_{
                                     type:string,
                                     description:"Optional registered project-relative file seed/filter."
                                 },
                                 requirement:_{
                                     type:string,
                                     description:"Optional requirement label carried on evidence and gap records."
                                 },
                                 freshness:_{
                                     type:string,
                                     enum:FreshnessValues,
                                     description:"Required evidence freshness (default current)."
                                 },
                                 profile:_{
                                     type:string,
                                     enum:Profiles,
                                     description:"Evidence obligation profile triggering stronger refutation/fresher/independent-origin obligations."
                                 },
                                 require_corroboration:_{
                                     type:boolean,
                                     description:"Require independent-origin corroboration under configured min_independent_origins."
                                 },
                                 sources:_{
                                     type:array,
                                     items:_{
                                         type:string,
                                         enum:SourceClasses
                                     },
                                     description:"Optional allowed source classes (project_kb is always consulted; additional backends are restricted to this set and host-configured availability)."
                                 },
                                 limit:_{
                                     type:integer,
                                     minimum:1,
                                     maximum:200,
                                     description:"Optional provider/project result page limit (default 50, max 200)."
                                 }
                             }
                         }
                     }
                 }
             }.

/* Registration option normalization ------------------------------------- */

normalize_registration_options(Options0, Options) :-
    default_retrieval_options(Default),
    (   Options0 == []
    ->  Options = Default
    ;   is_dict(Options0)
    ->  registration_dict_pairs(Options0, Pairs),
        build_registration_options(Pairs, Default, Options)
    ;   is_list(Options0)
    ->  registration_list_pairs(Options0, Pairs),
        build_registration_options(Pairs, Default, Options)
    ;   throw(retrieval_fault(invalid_options(Options0)))
    ).

registration_dict_pairs(Dict, Pairs) :-
    dict_keys(Dict, Keys),
    registration_option_keys(Allowed),
    subtract(Keys, Allowed, Unknown),
    (   Unknown == []
    ->  findall(Key-Value,
                ( member(Key, Keys),
                  get_dict(Key, Dict, Value)
                ),
                Pairs)
    ;   throw(retrieval_fault(unknown_options(Unknown)))
    ).

registration_list_pairs(Options0, Pairs) :-
    registration_list_pairs_(Options0, [], PairsRev),
    reverse(PairsRev, Pairs).

registration_list_pairs_([], Acc, Acc).
registration_list_pairs_([Option|Options], Acc, Result) :-
    (   nonvar(Option),
        compound(Option),
        Option =.. [Key, Value],
        registration_option_keys(Allowed),
        memberchk(Key, Allowed)
    ->  (   memberchk(Key-_, Acc)
        ->  throw(retrieval_fault(duplicate_option(Key)))
        ;   Acc1 = [Key-Value|Acc],
            registration_list_pairs_(Options, Acc1, Result)
        )
    ;   throw(retrieval_fault(invalid_option(Option)))
    ).

registration_option_keys(
    [max_attempts,
     min_independent_origins,
     backends,
     model_expansion,
     namespace]).

build_registration_options(Pairs, Default, Options) :-
    (   memberchk(max_attempts-Max0, Pairs)
    ->  normalize_max_attempts(Max0, Max)
    ;   Max = Default.max_attempts
    ),
    (   memberchk(min_independent_origins-Min0, Pairs)
    ->  normalize_min_independent_origins(Min0, Min)
    ;   Min = Default.min_independent_origins
    ),
    (   memberchk(backends-Backends0, Pairs)
    ->  normalize_backends(Backends0, Backends)
    ;   Backends = Default.backends
    ),
    (   memberchk(model_expansion-Expansion0, Pairs)
    ->  normalize_model_expansion(Expansion0, Expansion)
    ;   Expansion = Default.model_expansion
    ),
    (   memberchk(namespace-Namespace0, Pairs)
    ->  normalize_namespace(Namespace0, Namespace)
    ;   Namespace = Default.namespace
    ),
    Options = retrieval_options{
                  max_attempts:Max,
                  min_independent_origins:Min,
                  backends:Backends,
                  model_expansion:Expansion,
                  namespace:Namespace
              }.

normalize_max_attempts(Value, Value) :-
    integer(Value),
    Value >= 1,
    !.
normalize_max_attempts(Value, _) :-
    throw(retrieval_fault(invalid_max_attempts(Value))).

normalize_min_independent_origins(Value, Value) :-
    integer(Value),
    Value >= 1,
    !.
normalize_min_independent_origins(Value, _) :-
    throw(retrieval_fault(invalid_min_independent_origins(Value))).

normalize_backends(Backends0, Backends) :-
    is_list(Backends0),
    !,
    forall(member(Backend, Backends0),
           (   atom(Backend),
               memberchk(Backend, [lexical, vector, external])
           ->  true
           ;   throw(retrieval_fault(invalid_backend(Backend)))
           )),
    sort(Backends0, Sorted),
    (   length(Backends0, Count),
        length(Sorted, SortedCount),
        Count =:= SortedCount
    ->  Backends = Sorted
    ;   throw(retrieval_fault(duplicate_backends(Backends0)))
    ).
normalize_backends(Backends, _) :-
    throw(retrieval_fault(invalid_backends(Backends))).

normalize_model_expansion(disabled, disabled) :- !.
normalize_model_expansion(enabled, enabled) :- !.
normalize_model_expansion(Value, _) :-
    throw(retrieval_fault(invalid_model_expansion(Value))).

normalize_namespace(Value0, Namespace) :-
    atom(Value0),
    Value0 \== '',
    !,
    Namespace = Value0.
normalize_namespace(Value0, Namespace) :-
    string(Value0),
    Value0 \== "",
    !,
    atom_string(Namespace, Value0).
normalize_namespace(Value, _) :-
    throw(retrieval_fault(invalid_namespace(Value))).

dict_keys(Dict, Keys) :-
    dict_pairs(Dict, _, Pairs),
    pairs_keys(Pairs, Keys).

registration_exception(Exception, Outcome) :-
    (   control_exception(Exception)
    ->  throw(Exception)
    ;   Exception = retrieval_fault(Fault)
    ->  Outcome = error(retrieval_expert_error{
                            kind:registration_failed,
                            detail:Fault,
                            message:"retrieval evidence expert registration failed"
                        })
    ;   safe_exception_value(Exception, Safe),
        Outcome = error(retrieval_expert_error{
                            kind:registration_failed,
                            detail:Safe,
                            message:"retrieval evidence expert registration failed"
                        })
    ).

/* -------------------------------------------------------------------------
 * Handler entry points and blocked/error answer construction
 * ---------------------------------------------------------------------- */

retrieval_handler(Binding, Goal, Context, RawOutcome) :-
    catch(dispatch_binding(Binding, Goal, Context, RawOutcome),
          Exception,
          dispatch_exception(Binding, Goal, Exception, RawOutcome)).

retrieval_handler(Goal, Context, RawOutcome) :-
    catch(( (   is_dict(Context),
                get_dict(retrieval_binding, Context, Binding)
            ->  dispatch_binding(Binding, Goal, Context, RawOutcome)
            ;   unbound_handler_answer(Goal, Answer),
                RawOutcome = succeeded(Answer, [])
            ) ),
          Exception,
          dispatch_exception(none, Goal, Exception, RawOutcome)).

dispatch_binding(Binding, Goal, Context, RawOutcome) :-
    (   Goal = retrieval_query(Request0)
    ->  true
    ;   Request0 = invalid_goal(Goal)
    ),
    normalize_request(Request0, RequestOutcome),
    (   RequestOutcome = ok(Request)
    ->  handle_dispatch(Binding, Request, Context, Answer, Evidence)
    ;   RequestOutcome = error(Fault),
        closed_echo(Request0, Echo),
        simple_blocked_answer(Binding,
                              Echo,
                              blocked,
                              invalid_request(Fault),
                              Answer),
        Evidence = []
    ),
    RawOutcome = succeeded(Answer, Evidence).

dispatch_exception(_Binding, Goal, Exception, RawOutcome) :-
    (   control_exception(Exception)
    ->  throw(Exception)
    ;   safe_exception_value(Exception, Safe),
        closed_goal_echo(Goal, Echo),
        safe_binding_defaults(none, _Registry, Project, Policy),
        simple_blocked_answer(retrieval_binding(none, Project, Policy),
                              Echo,
                              error,
                              internal_exception(Safe),
                              Answer),
        RawOutcome = succeeded(Answer, [])
    ).

unbound_handler_answer(Goal, Answer) :-
    closed_goal_echo(Goal, Echo),
    safe_binding_defaults(none, _Registry, Project, Policy),
    simple_blocked_answer(retrieval_binding(none, Project, Policy),
                          Echo,
                          blocked,
                          no_project_binding,
                          Answer).

closed_goal_echo(retrieval_query(Request), Echo) :-
    !,
    closed_echo(Request, Echo).
closed_goal_echo(_, none).

closed_echo(Value0, Echo) :-
    catch(( closed_data_normalize(Value0, Normalized),
            (   is_dict(Normalized)
            ->  Echo = Normalized
            ;   Echo = none
            )
          ),
          _,
          Echo = none).

safe_binding_defaults(Binding, Registry, Project, Policy) :-
    (   nonvar(Binding),
        Binding = retrieval_binding(Registry0, Project0, Policy0),
        is_dict(Policy0)
    ->  Registry = Registry0,
        Project = Project0,
        Policy = Policy0
    ;   Registry = none,
        Project = none,
        default_retrieval_options(Policy)
    ).

simple_blocked_answer(Binding, RequestValue, Status, Reason, Answer) :-
    nonvar(Binding),
    Binding = retrieval_binding(_Registry, Project, Policy),
    !,
    simple_blocked_answer_(Project, Policy, RequestValue, Status, Reason, Answer).
simple_blocked_answer(_, RequestValue, Status, Reason, Answer) :-
    default_retrieval_options(Policy),
    simple_blocked_answer_(none, Policy, RequestValue, Status, Reason, Answer).

simple_blocked_answer_(Project, Policy, RequestValue, Status, Reason, Answer) :-
    WorldCut = retrieval_world_model_cut{
                   project:Project,
                   snapshot_revision:none,
                   freshness:unknown,
                   coherence:unknown,
                   profile:none,
                   requirement_freshness:none,
                   namespace:Policy.namespace
               },
    Fingerprint = retrieval_plan_fingerprint{
                      request_hash:0,
                      project:Project,
                      snapshot_revision:none,
                      freshness:unknown,
                      coherence:unknown,
                      profile:none,
                      requirement_freshness:none,
                      namespace:Policy.namespace,
                      policy_version:1,
                      max_attempts:Policy.max_attempts,
                      min_independent_origins:Policy.min_independent_origins,
                      backends:Policy.backends,
                      model_expansion:Policy.model_expansion,
                      strategies:[],
                      source_dependence_policy:collapse_by_dependence_component
                  },
    PKConsult = retrieval_project_kb_consultation{
                    expert:project_knowledge,
                    op:none,
                    query:none,
                    status:unknown,
                    freshness:unknown,
                    coherence:unknown,
                    snapshot_revision:none,
                    satisfied:false,
                    reason:Reason,
                    evidence_count:0
                },
    blocked_gaps(Reason, Gaps),
    empty_selection_integrity(Integrity),
    Receipt = retrieval_receipt{
                  world_model_cut:WorldCut,
                  seeds:[],
                  discovery_strategy:[],
                  hard_admission:empty,
                  hard_admission_result:Integrity,
                  mandatory_support_dependencies:[],
                  counterevidence:[],
                  support_closure:partial,
                  search_coverage:unknown,
                  opposition_coverage:not_sought,
                  selection_integrity:Integrity,
                  unresolved_frontier:Gaps,
                  rank_features:[],
                  tie_break:lexicographic([source_class,
                                           source,
                                           origin,
                                           dependence_component,
                                           observation,
                                           id]),
                  fingerprint:Fingerprint
              },
    boolean_for_model_expansion(Policy.model_expansion, ExpansionEnabled),
    ExpansionTrace = retrieval_expansion_trace{
                         enabled:ExpansionEnabled,
                         invoked:false,
                         reason:blocked_before_retrieval,
                         usage:retrieval_usage{model_calls:0, cost:0},
                         candidate_only:true,
                         trace:none
                     },
    AttemptInfo = retrieval_attempt{
                      attempt_number:0,
                      max_attempts:Policy.max_attempts,
                      prior_failures:0,
                      provider_invoked:false,
                      no_progress:false,
                      exhausted:false,
                      fingerprint:Fingerprint
                  },
    Decision = retrieval_decision{
                   kind:blocked,
                   selected:none,
                   rule:blocked_before_retrieval,
                   observed:none,
                   reason:Reason
               },
    AnswerRaw = retrieval_answer{
                  request:RequestValue,
                  status:Status,
                  selected_strategy:none,
                  strategy_plan:[],
                  evidence:[],
                  gaps:Gaps,
                  obligations:[],
                  explanation:[Decision],
                  project_kb_consultation:PKConsult,
                  world_model_cut:WorldCut,
                  plan_fingerprint:Fingerprint,
                  support_closure:partial,
                  search_coverage:unknown,
                  opposition_coverage:not_sought,
                  receipt:Receipt,
                  rank_features:[],
                  tie_break:lexicographic([source_class,
                                           source,
                                           origin,
                                           dependence_component,
                                           observation,
                                           id]),
                  attempt:AttemptInfo,
                  expansion_trace:ExpansionTrace,
                  no_progress:false,
                  reason:Reason
              },
    closed_data_normalize(AnswerRaw, Answer).

boolean_for_model_expansion(enabled, true) :- !.
boolean_for_model_expansion(_, false).

blocked_gaps(none, []) :- !.
blocked_gaps(Reason, [Reason]).

empty_selection_integrity(
    retrieval_selection_integrity{
        hard_admission:empty,
        raw_count:0,
        admitted_count:0,
        support_count:0,
        opposition_count:0,
        neutral_count:0,
        stale_count:0,
        candidate_count:0,
        rejected_count:0,
        rejected:[],
        ranking_is_warrant:false,
        fusion_is_warrant:false,
        backend_disagreement_preserved:true,
        hard_admission_before_ranking:true
    }).

/* -------------------------------------------------------------------------
 * Closed request normalization
 * ---------------------------------------------------------------------- */

normalize_request(Request0, Outcome) :-
    catch(( closed_data_normalize(Request0, Normalized),
            normalize_request_closed(Normalized, Request),
            Outcome = ok(Request)
          ),
          Exception,
          request_exception(Exception, Outcome)).

request_exception(retrieval_fault(Fault), error(Fault)) :- !.
request_exception(rlm_closed_data_fault(Reason),
                  error(not_closed_data(Reason))) :- !.
request_exception(Exception, error(normalize_exception(Safe))) :-
    safe_exception_value(Exception, Safe).

normalize_request_closed(Normalized, Request) :-
    (   is_dict(Normalized)
    ->  true
    ;   throw(retrieval_fault(expected_dict))
    ),
    dict_keys(Normalized, Keys),
    request_allowed_fields(Allowed),
    subtract(Keys, Allowed, Unknown),
    (   Unknown == []
    ->  true
    ;   throw(retrieval_fault(unknown_fields(Unknown)))
    ),
    (   get_dict(need, Normalized, NeedRaw)
    ->  normalize_text_atom(need, NeedRaw, Need)
    ;   throw(retrieval_fault(missing_field(need)))
    ),
    (   get_dict(query_class, Normalized, ClassRaw)
    ->  normalize_text_atom(query_class, ClassRaw, QueryClass),
        retrieval_query_classes(Classes),
        (   memberchk(QueryClass, Classes)
        ->  true
        ;   throw(retrieval_fault(invalid_query_class(QueryClass)))
        )
    ;   throw(retrieval_fault(missing_field(query_class)))
    ),
    request_optional_text(Normalized, symbol, none, Symbol),
    request_optional_text(Normalized, file, none, File),
    request_optional_text(Normalized, requirement, default, Requirement),
    request_optional_freshness(Normalized, Freshness),
    request_optional_profile(Normalized, Profile),
    request_optional_boolean(Normalized,
                             require_corroboration,
                             false,
                             RequireCorroboration),
    request_optional_sources(Normalized, Sources),
    request_optional_limit(Normalized, Limit),
    request_required_fields(QueryClass,
                            Symbol,
                            File),
    Pairs = [need-Need,
             query_class-QueryClass,
             symbol-Symbol,
             file-File,
             requirement-Requirement,
             freshness-Freshness,
             profile-Profile,
             require_corroboration-RequireCorroboration,
             sources-Sources,
             limit-Limit],
    keysort(Pairs, SortedPairs),
    dict_pairs(Request, retrieval_request, SortedPairs).

request_allowed_fields([need,
                        query_class,
                        symbol,
                        file,
                        requirement,
                        freshness,
                        profile,
                        require_corroboration,
                        sources,
                        limit]).

request_optional_text(Dict, Key, Default, Atom) :-
    (   get_dict(Key, Dict, Raw)
    ->  normalize_text_atom(Key, Raw, Atom)
    ;   Atom = Default
    ).

request_optional_freshness(Dict, Freshness) :-
    (   get_dict(freshness, Dict, Raw)
    ->  normalize_text_atom(freshness, Raw, Atom),
        retrieval_freshness_values(Values),
        (   memberchk(Atom, Values)
        ->  Freshness = Atom
        ;   throw(retrieval_fault(invalid_freshness(Atom)))
        )
    ;   Freshness = current
    ).

request_optional_profile(Dict, Profile) :-
    (   get_dict(profile, Dict, Raw)
    ->  normalize_text_atom(profile, Raw, Atom),
        retrieval_profiles(Profiles),
        (   memberchk(Atom, Profiles)
        ->  Profile = Atom
        ;   throw(retrieval_fault(invalid_profile(Atom)))
        )
    ;   Profile = standard
    ).

request_optional_boolean(Dict, Key, Default, Value) :-
    (   get_dict(Key, Dict, Raw)
    ->  (   memberchk(Raw, [true, false])
        ->  Value = Raw
        ;   throw(retrieval_fault(invalid_boolean(Key, Raw)))
        )
    ;   Value = Default
    ).

request_optional_sources(Dict, Sources) :-
    (   get_dict(sources, Dict, Raw)
    ->  (   is_list(Raw)
        ->  normalize_sources_list(Raw, Sources)
        ;   throw(retrieval_fault(invalid_sources(Raw)))
        )
    ;   retrieval_source_classes(All),
        sort(All, Sources)
    ).

normalize_sources_list(Raw, Sources) :-
    normalize_text_atoms(Raw, Normalized),
    retrieval_source_classes(Classes),
    forall(member(Source, Normalized),
           (   memberchk(Source, Classes)
           ->  true
           ;   throw(retrieval_fault(invalid_source(Source)))
           )),
    sort(Normalized, Sorted),
    (   length(Normalized, Count),
        length(Sorted, UniqueCount),
        Count =:= UniqueCount
    ->  Sources = Sorted
    ;   throw(retrieval_fault(duplicate_sources(Raw)))
    ).

normalize_text_atoms([], []).
normalize_text_atoms([Value0|Values0], [Atom|Atoms]) :-
    normalize_text_atom(sources, Value0, Atom),
    normalize_text_atoms(Values0, Atoms).

request_optional_limit(Dict, Limit) :-
    (   get_dict(limit, Dict, Raw)
    ->  (   integer(Raw),
            Raw >= 1,
            Raw =< 200
        ->  Limit = Raw
        ;   throw(retrieval_fault(invalid_limit(Raw)))
        )
    ;   Limit = 50
    ).

request_required_fields(identifier, Symbol, _File) :-
    !,
    (   Symbol \== none
    ->  true
    ;   throw(retrieval_fault(missing_field(identifier, symbol)))
    ).
request_required_fields(symbol_relation, Symbol, _File) :-
    !,
    (   Symbol \== none
    ->  true
    ;   throw(retrieval_fault(missing_field(symbol_relation, symbol)))
    ).
request_required_fields(dependency, Symbol, File) :-
    !,
    (   Symbol \== none
    ->  true
    ;   File \== none
    ->  true
    ;   throw(retrieval_fault(missing_field(dependency, symbol_or_file)))
    ).
request_required_fields(_, _, _).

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
    throw(retrieval_fault(invalid_text(Label, Value))).

/* -------------------------------------------------------------------------
 * Project Knowledge expert consultation (always before external retrieval)
 * ---------------------------------------------------------------------- */

handle_dispatch(Binding, Request, Context, Answer, Evidence) :-
    (   is_dict(Context),
        get_dict(expert_registry, Context, Experts)
    ->  consult_project_kb(Experts, Context, Request, PKOutcome),
        handle_with_pk_consultation(Binding,
                                    Request,
                                    Context,
                                    PKOutcome,
                                    Answer,
                                    Evidence)
    ;   simple_blocked_answer(Binding,
                              Request,
                              blocked,
                              no_expert_registry,
                              Answer),
        Evidence = []
    ).

handle_with_pk_consultation(Binding,
                            Request,
                            _Context,
                            ok(ProjectQuery, PKAnswer),
                            Answer,
                            Evidence) :-
    !,
    Binding = retrieval_binding(Registry, Project, Policy),
    analyze_project_kb_answer(Project,
                              Request,
                              ProjectQuery,
                              PKAnswer,
                              PKAnalysis),
    effective_backends(Policy, Request, EffectiveBackends),
    build_strategy_plan(PKAnalysis,
                        Request,
                        Policy,
                        Project,
                        EffectiveBackends,
                        Selected,
                        Plan,
                        StepDecisions,
                        PlanGaps),
    make_world_model_cut(Project, Policy, Request, PKAnalysis, WorldCut),
    make_plan_fingerprint(Request,
                          Policy,
                          WorldCut,
                          EffectiveBackends,
                          Plan,
                          Fingerprint),
    Consultation = PKAnalysis.consultation,
    project_kb_observed(PKAnalysis, PKObserved),
    PKDecision = retrieval_decision{
                     kind:consult_project_kb,
                     selected:project_kb,
                     rule:project_kb_checked_first,
                     observed:PKObserved,
                     reason:Consultation.reason
                 },
    Explanation = [PKDecision|StepDecisions],
    attempt_state_get(Registry,
                      Project,
                      Fingerprint,
                      PriorFailures,
                      LastDigest,
                      LastStatus,
                      LastStrategy),
    (   PriorFailures >= Policy.max_attempts
    ->  exhausted_answer(Binding,
                         Request,
                         Selected,
                         Plan,
                         Explanation,
                         PKAnalysis,
                         WorldCut,
                         Fingerprint,
                         PlanGaps,
                         PriorFailures,
                         LastDigest,
                         LastStatus,
                         LastStrategy,
                         Answer,
                         Evidence)
    ;   run_retrieval_attempt(Binding,
                             Request,
                             Selected,
                             Plan,
                             Explanation,
                             PKAnalysis,
                             WorldCut,
                             Fingerprint,
                             PlanGaps,
                             EffectiveBackends,
                             PriorFailures,
                             LastDigest,
                             Answer,
                             Evidence)
    ).
handle_with_pk_consultation(Binding,
                            Request,
                            _Context,
                            error(Reason),
                            Answer,
                            Evidence) :-
    simple_blocked_answer(Binding,
                          Request,
                          blocked,
                          project_kb_unavailable(Reason),
                          Answer),
    Evidence = [].

request_project_kb_query(Request, Query) :-
    query_class_project_kb_op(Request.query_class, Op),
    project_kb_query_pairs(Request, Op, Pairs0),
    keysort(Pairs0, Pairs),
    dict_pairs(Query, project_query, Pairs).

query_class_project_kb_op(identifier, resolve_symbol) :- !.
query_class_project_kb_op(symbol_relation, references) :- !.
query_class_project_kb_op(dependency, dependencies) :- !.
query_class_project_kb_op(lexical, evidence) :- !.
query_class_project_kb_op(conceptual, evidence) :- !.
query_class_project_kb_op(broad_question, evidence).

project_kb_query_pairs(Request, resolve_symbol, Pairs) :-
    !,
    Pairs = [op-resolve_symbol,
             symbol-Request.symbol,
             limit-Request.limit].
project_kb_query_pairs(Request, references, Pairs) :-
    !,
    Base = [op-references,
            symbol-Request.symbol,
            limit-Request.limit],
    add_optional_query_field(Request, file, Base, Pairs).
project_kb_query_pairs(Request, dependencies, Pairs) :-
    !,
    Base = [op-dependencies,
            limit-Request.limit],
    (   Request.file \== none
    ->  Pairs = [file-Request.file|Base]
    ;   Pairs = [symbol-Request.symbol|Base]
    ).
project_kb_query_pairs(Request, evidence, Pairs) :-
    !,
    Base = [op-evidence,
            requirement-Request.requirement,
            limit-Request.limit],
    add_optional_query_field(Request,
                             symbol,
                             Base,
                             Base1),
    add_optional_query_field(Request, file, Base1, Pairs).

add_optional_query_field(Request, Key, Base, Pairs) :-
    (   get_dict(Key, Request, Value),
        Value \== none
    ->  Pairs = [Key-Value|Base]
    ;   Pairs = Base
    ).

consult_project_kb(Experts, Context, Request, Outcome) :-
    request_project_kb_query(Request, Query),
    (   expert_lookup(Experts, project_knowledge, ok(_))
    ->  nested_expert_context(Context, NestedContext),
        expert_invoke(Experts,
                      project_knowledge,
                      project_kb(Query),
                      NestedContext,
                      ExpertOutcome),
        expert_outcome_answer(ExpertOutcome, PKAnswerOutcome),
        (   PKAnswerOutcome = ok(PKAnswer)
        ->  Outcome = ok(Query, PKAnswer)
        ;   Outcome = error(PKAnswerOutcome)
        )
    ;   Outcome = error(project_kb_not_registered)
    ).

nested_expert_context(Context, NestedContext) :-
    (   is_dict(Context),
        get_dict(expert_runtime, Context, _)
    ->  NestedContext = Context
    ;   is_dict(Context),
        get_dict(capabilities, Context, Caps)
    ->  NestedContext = expert_context{capabilities:Caps}
    ;   NestedContext = expert_context{capabilities:[]}
    ).

expert_outcome_answer(Outcome, AnswerOutcome) :-
    (   is_dict(Outcome),
        get_dict(status, Outcome, succeeded),
        get_dict(result, Outcome, Result),
        is_dict(Result)
    ->  AnswerOutcome = ok(Result)
    ;   is_dict(Outcome),
        get_dict(status, Outcome, Status)
    ->  (   get_dict(error, Outcome, Error)
        ->  Detail = Error
        ;   get_dict(reason, Outcome, Reason)
        ->  Detail = Reason
        ;   Detail = Status
        ),
        AnswerOutcome = error(project_kb_invocation_failed(Status, Detail))
    ;   AnswerOutcome = error(project_kb_invocation_failed(invalid_outcome,
                                                            Outcome))
    ).

/* -------------------------------------------------------------------------
 * Project Knowledge answer analysis and evidence projection
 * ---------------------------------------------------------------------- */

dict_opt(Dict, Key, Default, Value) :-
    (   is_dict(Dict),
        get_dict(Key, Dict, Found)
    ->  Value = Found
    ;   Value = Default
    ).

subject_from_request(Request, Subject) :-
    (   Request.symbol \== none
    ->  Subject = Request.symbol
    ;   Request.file \== none
    ->  Subject = Request.file
    ;   Subject = Request.need
    ).

analyze_project_kb_answer(Project, Request, ProjectQuery, Answer, PKAnalysis) :-
    Op = ProjectQuery.op,
    Status = Answer.status,
    Freshness = Answer.freshness,
    Coherence = Answer.coherence,
    Revision = Answer.snapshot_revision,
    answer_field(Answer, reason, none, ReasonField),
    analyze_pk_status(Status,
                      Op,
                      Project,
                      Request,
                      Answer,
                      Freshness,
                      Revision,
                      Coherence,
                      ReasonField,
                      Satisfied,
                      Strategy,
                      Evidence,
                      Gaps),
    consultation_reason(ReasonField, Satisfied, Status, Reason),
    length(Evidence, EvidenceCount),
    Consultation = retrieval_project_kb_consultation{
                       expert:project_knowledge,
                       op:Op,
                       query:ProjectQuery,
                       status:Status,
                       freshness:Freshness,
                       coherence:Coherence,
                       snapshot_revision:Revision,
                       satisfied:Satisfied,
                       reason:Reason,
                       evidence_count:EvidenceCount
                   },
    PKAnalysis = pk_analysis{
                     consultation:Consultation,
                     satisfied:Satisfied,
                     strategy:Strategy,
                     evidence:Evidence,
                     gaps:Gaps,
                     status:Status,
                     freshness:Freshness,
                     coherence:Coherence,
                     revision:Revision
                 }.

answer_field(Answer, Key, Default, Value) :-
    dict_opt(Answer, Key, Default, Value).

consultation_reason(none, true, _Status, satisfied) :- !.
consultation_reason(none, false, Status, Status) :- !.
consultation_reason(Reason, _Satisfied, _Status, Reason).

analyze_pk_status(resolved,
                  Op,
                  Project,
                  Request,
                  Answer,
                  Freshness,
                  Revision,
                  Coherence,
                  ReasonField,
                  Satisfied,
                  Strategy,
                  Evidence,
                  Gaps) :-
    !,
    (   freshness_acceptable(Answer.freshness, Request.freshness)
    ->  analyze_pk_resolved_op(Op,
                               Project,
                               Request,
                               Answer,
                               Freshness,
                               Revision,
                               Coherence,
                               ReasonField,
                               Satisfied,
                               Strategy,
                               Evidence,
                               Gaps)
    ;   pk_stale_evidence(Project,
                         Request,
                         Answer,
                         resolved,
                         not_current(Freshness),
                         StaleRecord),
        Satisfied = false,
        Strategy = none,
        Evidence = [StaleRecord],
        Gaps = [project_kb_not_current(Freshness)]
    ).
analyze_pk_status(stale,
                  _Op,
                  Project,
                  Request,
                  Answer,
                  _Freshness,
                  _Revision,
                  _Coherence,
                  ReasonField,
                  false,
                  none,
                  [StaleRecord],
                  [project_kb_stale(ReasonField)]) :-
    !,
    pk_stale_evidence(Project,
                      Request,
                      Answer,
                      stale,
                      ReasonField,
                      StaleRecord).
analyze_pk_status(incomplete, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, ReasonField,
                  false, none, [], [project_kb_incomplete(ReasonField)]) :- !.
analyze_pk_status(blocked, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, ReasonField,
                  false, none, [], [project_kb_blocked(ReasonField)]) :- !.
analyze_pk_status(ambiguous, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, ReasonField,
                  false, none, [], [project_kb_ambiguous(ReasonField)]) :- !.
analyze_pk_status(unresolved, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, ReasonField,
                  false, none, [], [project_kb_unresolved(ReasonField)]) :- !.
analyze_pk_status(external, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, ReasonField,
                  false, none, [], [project_kb_external(ReasonField)]) :- !.
analyze_pk_status(unknown, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, ReasonField,
                  false, none, [], [project_kb_unknown(ReasonField)]) :- !.
analyze_pk_status(error, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, ReasonField,
                  false, none, [], [project_kb_error(ReasonField)]) :- !.
analyze_pk_status(Status, _Op, _Project, _Request, _Answer, _Freshness,
                  _Revision, _Coherence, _ReasonField,
                  false, none, [], [project_kb_unexpected_status(Status)]) :- !.

freshness_acceptable(current, _) :- !.
freshness_acceptable(stale, any) :- !.
freshness_acceptable(unknown, any) :- !.
freshness_acceptable(_, _) :- fail.

analyze_pk_resolved_op(resolve_symbol,
                       Project,
                       Request,
                       Answer,
                       Freshness,
                       Revision,
                       Coherence,
                       _ReasonField,
                       Satisfied,
                       Strategy,
                       Evidence,
                       Gaps) :-
    !,
    Matches = Answer.matches,
    (   Matches \== []
    ->  Satisfied = true,
        Strategy = exact,
        pk_matches_to_evidence(resolve_symbol,
                               Project,
                               Request,
                               Answer,
                               Freshness,
                               Revision,
                               Coherence,
                               Matches,
                               Evidence),
        Gaps = []
    ;   Satisfied = false,
        Strategy = none,
        Evidence = [],
        Gaps = [project_kb_empty_result(resolve_symbol)]
    ).
analyze_pk_resolved_op(references,
                       Project,
                       Request,
                       Answer,
                       Freshness,
                       Revision,
                       Coherence,
                       _ReasonField,
                       Satisfied,
                       Strategy,
                       Evidence,
                       Gaps) :-
    !,
    Matches = Answer.matches,
    (   Matches \== []
    ->  Satisfied = true,
        Strategy = structural,
        pk_matches_to_evidence(references,
                               Project,
                               Request,
                               Answer,
                               Freshness,
                               Revision,
                               Coherence,
                               Matches,
                               Evidence),
        Gaps = []
    ;   Satisfied = false,
        Strategy = none,
        Evidence = [],
        Gaps = [project_kb_empty_result(references)]
    ).
analyze_pk_resolved_op(dependencies,
                       Project,
                       Request,
                       Answer,
                       Freshness,
                       Revision,
                       Coherence,
                       _ReasonField,
                       Satisfied,
                       Strategy,
                       Evidence,
                       Gaps) :-
    !,
    Dependencies = Answer.dependency_path,
    (   Dependencies \== []
    ->  Satisfied = true,
        Strategy = graph,
        maplist(pk_dependency_evidence(Project,
                                       Request,
                                       Answer,
                                       Freshness,
                                       Revision,
                                       Coherence),
                Dependencies,
                Evidence),
        Gaps = []
    ;   Satisfied = false,
        Strategy = none,
        Evidence = [],
        Gaps = [project_kb_empty_result(dependencies)]
    ).
analyze_pk_resolved_op(evidence,
                       Project,
                       Request,
                       Answer,
                       Freshness,
                       Revision,
                       Coherence,
                       _ReasonField,
                       Satisfied,
                       Strategy,
                       Evidence,
                       Gaps) :-
    !,
    Records0 = Answer.evidence,
    include(non_snapshot_evidence_record, Records0, Records),
    (   Records \== []
    ->  Satisfied = true,
        Strategy = exact,
        findall(EvidenceRecord,
                ( member(Record, Records),
                  pk_evidence_record(Project,
                                     Request,
                                     Answer,
                                     Freshness,
                                     Revision,
                                     Coherence,
                                     Record,
                                     EvidenceRecord)
                ),
                Evidence),
        Gaps = []
    ;   Satisfied = false,
        Strategy = none,
        Evidence = [],
        (   has_snapshot_evidence(Records0)
        )
    ->  Gaps = [project_kb_evidence_insufficient(snapshot_only)]
    ;   Gaps = [project_kb_empty_result(evidence)]
    ).
analyze_pk_resolved_op(Op,
                       _Project,
                       _Request,
                       _Answer,
                       _Freshness,
                       _Revision,
                       _Coherence,
                       _ReasonField,
                       false,
                       none,
                       [],
                       [project_kb_unexpected_op(Op)]) :- !.

has_snapshot_evidence(Records) :-
    member(Record, Records),
    is_dict(Record),
    get_dict(kind, Record, Kind),
    Kind == snapshot,
    !.

non_snapshot_evidence_record(Record) :-
    (   is_dict(Record),
        get_dict(kind, Record, Kind)
    ->  Kind \== snapshot
    ;   true
    ).

pk_matches_to_evidence(Op,
                       Project,
                       Request,
                       Answer,
                       Freshness,
                       Revision,
                       Coherence,
                       Matches,
                       Evidence) :-
    findall(Key-Record,
            ( member(Match, Matches),
              pk_match_evidence(Op,
                                Project,
                                Request,
                                Answer,
                                Freshness,
                                Revision,
                                Coherence,
                                Match,
                                Record),
              Key = k(Record.path,
                      Record.observation,
                      Record.subject,
                      Record.id)
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Evidence).

pk_match_evidence(Op,
                  Project,
                  Request,
                  _Answer,
                  Freshness,
                  Revision,
                  Coherence,
                  Match,
                  Record) :-
    dict_opt(Match, name, none, Name),
    dict_opt(Match, kind, none, Kind),
    dict_opt(Match, file, none, File),
    dict_opt(Match, path, none, Path),
    dict_opt(Match, span, none, Span),
    dict_opt(Match, observation, none, Observation),
    dict_opt(Match, symbol_ref, none, SymbolRef),
    dict_opt(Match, provenance, none, Provenance),
    Id = project_kb_evidence(Op,
                             Project,
                             Revision,
                             Observation,
                             Path,
                             Name),
    Claim = project_kb_match(Op,
                             Name,
                             Kind,
                             Path,
                             Observation,
                             SymbolRef),
    base_evidence(Id,
                  retrieved_observation,
                  Name,
                  Claim,
                  Request.requirement,
                  project_kb,
                  project_kb,
                  project_kb(Project),
                  trusted,
                  Freshness,
                  Record0),
    update_record(Record0,
                  [snapshot_revision-Revision,
                   coherence-Coherence,
                   provenance-Provenance,
                   observation-Observation,
                   file-File,
                   path-Path,
                   span-Span,
                   stance-support,
                   role-evidence,
                   integrity-clean,
                   authoritative-true,
                   support_refs-[],
                   detail-Op,
                   dependence_component-project_kb(Project)],
                  Record).

pk_dependency_evidence(Project,
                       Request,
                       _Answer,
                       Freshness,
                       Revision,
                       Coherence,
                       PathRecord,
                       Record) :-
    dict_opt(PathRecord, from_path, none, FromPath),
    dict_opt(PathRecord, to_path, none, ToPath),
    dict_opt(PathRecord, paths, [], Paths),
    dict_opt(PathRecord, files, [], Files),
    dict_opt(PathRecord, steps, [], Steps),
    Id = project_kb_dependency(Project, Revision, FromPath, ToPath),
    Claim = project_kb_dependency_claim(FromPath,
                                        ToPath,
                                        Paths,
                                        Files),
    Provenance = project_kb_dependency_provenance{
                     project:Project,
                     revision:Revision,
                     from_path:FromPath,
                     to_path:ToPath,
                     steps:Steps
                 },
    base_evidence(Id,
                  derived_relation,
                  ToPath,
                  Claim,
                  Request.requirement,
                  project_kb,
                  project_kb,
                  project_kb(Project),
                  trusted,
                  Freshness,
                  Record0),
    update_record(Record0,
                  [snapshot_revision-Revision,
                   coherence-Coherence,
                   provenance-Provenance,
                   observation-none,
                   file-none,
                   path-ToPath,
                   span-none,
                   stance-support,
                   role-evidence,
                   integrity-clean,
                   authoritative-true,
                   support_refs-[],
                   detail-dependency_path,
                   dependence_component-project_kb(Project)],
                  Record).

pk_evidence_record(Project,
                   Request,
                   _Answer,
                   Freshness,
                   Revision,
                   Coherence,
                   Raw,
                   Record) :-
    dict_opt(Raw, kind, none, Kind),
    dict_opt(Raw, subject, none, Subject),
    dict_opt(Raw, observation, none, Observation),
    dict_opt(Raw, file, none, File),
    dict_opt(Raw, path, none, Path),
    dict_opt(Raw, span, none, Span),
    dict_opt(Raw, provenance, none, Provenance),
    Id = project_kb_evidence(Project,
                             Revision,
                             Kind,
                             Observation,
                             Path,
                             Subject),
    Claim = project_kb_observation_claim(Kind,
                                         Subject,
                                         Observation,
                                         Path),
    base_evidence(Id,
                  retrieved_observation,
                  Subject,
                  Claim,
                  Request.requirement,
                  project_kb,
                  project_kb,
                  project_kb(Project),
                  trusted,
                  Freshness,
                  Record0),
    update_record(Record0,
                  [snapshot_revision-Revision,
                   coherence-Coherence,
                   provenance-Provenance,
                   observation-Observation,
                   file-File,
                   path-Path,
                   span-Span,
                   stance-support,
                   role-evidence,
                   integrity-clean,
                   authoritative-true,
                   support_refs-[],
                   detail-Kind,
                   dependence_component-project_kb(Project)],
                  Record).

pk_stale_evidence(Project, Request, Answer, Status, Reason, Record) :-
    Revision = Answer.snapshot_revision,
    Coherence = Answer.coherence,
    subject_from_request(Request, Subject),
    Id = project_kb_stale(Project, Revision, Status),
    Claim = project_kb_stale_claim(Status, Reason),
    Provenance = project_kb_snapshot_provenance{
                     project:Project,
                     revision:Revision,
                     coherence:Coherence
                 },
    base_evidence(Id,
                  stale,
                  Subject,
                  Claim,
                  Request.requirement,
                  project_kb,
                  project_kb,
                  project_kb(Project),
                  observed,
                  stale,
                  Record0),
    update_record(Record0,
                  [snapshot_revision-Revision,
                   coherence-Coherence,
                   provenance-Provenance,
                   freshness-stale,
                   stance-neutral,
                   role-evidence,
                   integrity-clean,
                   authoritative-false,
                   support_refs-[],
                   detail-Status,
                   dependence_component-project_kb(Project)],
                  Record).

/* Evidence record builders and updates -------------------------------- */

base_evidence(Id,
              Kind,
              Subject,
              Claim,
              Requirement,
              Source,
              SourceClass,
              Origin,
              Trust,
              Freshness,
              Record) :-
    Record = retrieval_evidence{
                 id:Id,
                 kind:Kind,
                 subject:Subject,
                 claim:Claim,
                 requirement:Requirement,
                 source:Source,
                 source_class:SourceClass,
                 origin:Origin,
                 dependence_component:Origin,
                 independent_origins:[],
                 corroborates:[],
                 trust_class:Trust,
                 freshness:Freshness,
                 snapshot_revision:none,
                 coherence:none,
                 provenance:none,
                 observation:none,
                 file:none,
                 path:none,
                 span:none,
                 stance:support,
                 role:evidence,
                 integrity:clean,
                 authoritative:true,
                 support_refs:[],
                 conflict_group:none,
                 backend_rank:none,
                 lineage:none,
                 detail:none,
                 rank_features:none
             }.

apply_evidence_fields([], Record, Record).
apply_evidence_fields([Key-Value|Fields], Record0, Record) :-
    put_dict(Key, Record0, Value, Record1),
    apply_evidence_fields(Fields, Record1, Record).

update_record(Record0, Fields, Record) :-
    apply_evidence_fields(Fields, Record0, Record1),
    finalize_record(Record1, Record).

finalize_record(Record0, Record) :-
    Features = retrieval_rank_features{
                   evidence:Record0.id,
                   kind:Record0.kind,
                   freshness:Record0.freshness,
                   trust_class:Record0.trust_class,
                   source_class:Record0.source_class,
                   origin:Record0.origin,
                   dependence_component:Record0.dependence_component,
                   stance:Record0.stance,
                   backend_rank:Record0.backend_rank
               },
    put_dict(rank_features, Record0, Features, Record).

sort_evidence_records(Records0, Records) :-
    findall(Key-Record,
            ( member(Record, Records0),
              Key = k(Record.source_class,
                      Record.source,
                      Record.origin,
                      Record.dependence_component,
                      Record.observation,
                      Record.id,
                      Record.kind,
                      Record.stance,
                      Record.detail)
            ),
            Pairs0),
    sort(Pairs0, Pairs),
    pairs_values(Pairs, Records).

/* -------------------------------------------------------------------------
 * Strategy selection and world-model/plan explanation
 * ---------------------------------------------------------------------- */

effective_backends(Policy, Request, Effective) :-
    findall(Backend,
            (   member(Backend, Policy.backends),
                memberchk(Backend, Request.sources)
            ),
            Selected),
    sort(Selected, Effective).

backend_available(Backend, Effective) :-
    memberchk(Backend, Effective).

build_strategy_plan(PKAnalysis,
                    Request,
                    _Policy,
                    Project,
                    EffectiveBackends,
                    Selected,
                    Plan,
                    StepDecisions,
                    PlanGaps) :-
    Observed = retrieval_observed_state{
                   project:Project,
                   query_class:Request.query_class,
                   profile:Request.profile,
                   freshness:Request.freshness,
                   available_backends:EffectiveBackends,
                   project_kb_status:PKAnalysis.status,
                   project_kb_satisfied:PKAnalysis.satisfied
               },
    (   PKAnalysis.satisfied == true
    ->  Strategy = PKAnalysis.strategy,
        Rule = project_kb_satisfied,
        Reason = project_kb_satisfied_requirement,
        Step = retrieval_strategy_step{
                   strategy:Strategy,
                   source_class:project_kb,
                   route:project_kb,
                   rule:Rule,
                   reason:Reason,
                   observed:Observed
               },
        Plan = [Step],
        Selected = Strategy,
        strategy_decision(Strategy,
                          project_kb,
                          project_kb,
                          Rule,
                          Reason,
                          Observed,
                          Decision),
        StepDecisions = [Decision],
        PlanGaps = []
    ;   select_fallback_plan(Request,
                             EffectiveBackends,
                             Observed,
                             Selected,
                             Plan,
                             StepDecisions,
                             PlanGaps)
    ).

strategy_decision(Strategy, SourceClass, Route, Rule, Reason, Observed,
                  Decision) :-
    Decision = retrieval_decision{
                   kind:strategy,
                   selected:Strategy,
                   source_class:SourceClass,
                   route:Route,
                   rule:Rule,
                   observed:Observed,
                   reason:Reason
               }.

select_fallback_plan(Request, EffectiveBackends, Observed,
                     Selected, Plan, StepDecisions, PlanGaps) :-
    Request.query_class == identifier,
    !,
    select_symbolic_fallback(identifier,
                             Request,
                             EffectiveBackends,
                             Observed,
                             Selected,
                             Plan,
                             StepDecisions,
                             PlanGaps).
select_fallback_plan(Request, EffectiveBackends, Observed,
                     Selected, Plan, StepDecisions, PlanGaps) :-
    Request.query_class == symbol_relation,
    !,
    select_symbolic_fallback(symbol_relation,
                             Request,
                             EffectiveBackends,
                             Observed,
                             Selected,
                             Plan,
                             StepDecisions,
                             PlanGaps).
select_fallback_plan(Request, EffectiveBackends, Observed,
                     Selected, Plan, StepDecisions, PlanGaps) :-
    Request.query_class == dependency,
    !,
    select_symbolic_fallback(dependency,
                             Request,
                             EffectiveBackends,
                             Observed,
                             Selected,
                             Plan,
                             StepDecisions,
                             PlanGaps).
select_fallback_plan(Request, EffectiveBackends, Observed,
                     Selected, Plan, StepDecisions, PlanGaps) :-
    Request.query_class == lexical,
    !,
    (   backend_available(lexical, EffectiveBackends)
    ->  make_step_plan([step(lexical,
                             lexical,
                             sensor,
                             query_class_lexical,
                             lexical_backend_selected)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = []
    ;   backend_available(external, EffectiveBackends)
    ->  make_step_plan([step(external,
                             external,
                             sensor,
                             lexical_backend_unavailable_external_fallback,
                             lexical_backend_unavailable)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = [lexical_backend_unavailable]
    ;   empty_fallback_plan(lexical,
                          EffectiveBackends,
                          Observed,
                          Selected,
                          Plan,
                          StepDecisions,
                          PlanGaps)
    ).
select_fallback_plan(Request, EffectiveBackends, Observed,
                     Selected, Plan, StepDecisions, PlanGaps) :-
    Request.query_class == conceptual,
    !,
    (   backend_available(vector, EffectiveBackends)
    ->  make_step_plan([step(vector,
                             vector,
                             sensor,
                             query_class_conceptual,
                             vector_backend_selected)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = []
    ;   backend_available(lexical, EffectiveBackends)
    ->  make_step_plan([step(lexical,
                             lexical,
                             sensor,
                             vector_unavailable_lexical_fallback,
                             vector_backend_unavailable)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = [vector_backend_unavailable]
    ;   backend_available(external, EffectiveBackends)
    ->  make_step_plan([step(external,
                             external,
                             sensor,
                             vector_and_lexical_unavailable_external_fallback,
                             vector_backend_unavailable)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = [vector_backend_unavailable, lexical_backend_unavailable]
    ;   empty_fallback_plan(conceptual,
                          EffectiveBackends,
                          Observed,
                          Selected,
                          Plan,
                          StepDecisions,
                          PlanGaps)
    ).
select_fallback_plan(Request, EffectiveBackends, Observed,
                     Selected, Plan, StepDecisions, PlanGaps) :-
    Request.query_class == broad_question,
    !,
    (   backend_available(lexical, EffectiveBackends),
        backend_available(vector, EffectiveBackends)
    ->  make_step_plan([step(lexical,
                             lexical,
                             sensor,
                             hybrid_lexical_first,
                             hybrid_strategy_selected),
                         step(vector,
                              vector,
                              sensor,
                              hybrid_vector_second,
                              hybrid_strategy_selected)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = []
    ;   backend_available(lexical, EffectiveBackends)
    ->  make_step_plan([step(lexical,
                             lexical,
                             sensor,
                             hybrid_degraded_missing_vector,
                             vector_backend_unavailable)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = [vector_backend_unavailable]
    ;   backend_available(vector, EffectiveBackends)
    ->  make_step_plan([step(vector,
                             vector,
                             sensor,
                             hybrid_degraded_missing_lexical,
                             lexical_backend_unavailable)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = [lexical_backend_unavailable]
    ;   backend_available(external, EffectiveBackends)
    ->  make_step_plan([step(external,
                             external,
                             sensor,
                             hybrid_backends_unavailable_external_fallback,
                             hybrid_backends_unavailable)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = [lexical_backend_unavailable, vector_backend_unavailable]
    ;   empty_fallback_plan(broad_question,
                          EffectiveBackends,
                          Observed,
                          Selected,
                          Plan,
                          StepDecisions,
                          PlanGaps)
    ).
select_fallback_plan(_Request, EffectiveBackends, Observed,
                     Selected, Plan, StepDecisions, PlanGaps) :-
    empty_fallback_plan(unknown_query_class,
                        EffectiveBackends,
                        Observed,
                        Selected,
                        Plan,
                        StepDecisions,
                        PlanGaps).

select_symbolic_fallback(Class,
                         _Request,
                         EffectiveBackends,
                         Observed,
                         Selected,
                         Plan,
                         StepDecisions,
                         PlanGaps) :-
    (   backend_available(external, EffectiveBackends)
    ->  Rule = project_kb_insufficient_external_fallback,
        Reason = symbolic_project_kb_insufficient,
        make_step_plan([step(external,
                             external,
                             sensor,
                             Rule,
                             Reason)],
                       Observed,
                       Selected,
                       Plan,
                       StepDecisions),
        PlanGaps = [project_kb_insufficient(Class)]
    ;   empty_fallback_plan(Class,
                          EffectiveBackends,
                          Observed,
                          Selected,
                          Plan,
                          StepDecisions,
                          PlanGaps)
    ).

make_step_plan(Specs, Observed, Selected, Plan, StepDecisions) :-
    make_steps(Specs, Observed, Plan),
    plan_selected_strategy(Plan, Selected),
    maplist(step_to_decision(Observed), Plan, StepDecisions).

make_steps([], _, []).
make_steps([step(Strategy, SourceClass, Route, Rule, Reason)|Specs],
           Observed,
           [Step|Plan]) :-
    Step = retrieval_strategy_step{
               strategy:Strategy,
               source_class:SourceClass,
               route:Route,
               rule:Rule,
               reason:Reason,
               observed:Observed
           },
    make_steps(Specs, Observed, Plan).

step_to_decision(_Observed, Step, Decision) :-
    Decision = retrieval_decision{
                   kind:strategy,
                   selected:Step.strategy,
                   source_class:Step.source_class,
                   route:Step.route,
                   rule:Step.rule,
                   observed:Step.observed,
                   reason:Step.reason
               }.

plan_selected_strategy([], none) :- !.
plan_selected_strategy([Step], Strategy) :-
    !,
    Strategy = Step.strategy.
plan_selected_strategy(Plan, Selected) :-
    plan_strategies(Plan, Strategies),
    (   Strategies == [lexical, vector]
    ->  Selected = hybrid
    ;   Strategies = [Strategy|_]
    ->  Selected = Strategy
    ;   Selected = none
    ).

plan_strategies([], []).
plan_strategies([Step|Plan], [Strategy|Strategies]) :-
    Strategy = Step.strategy,
    plan_strategies(Plan, Strategies).

empty_fallback_plan(Class, EffectiveBackends, Observed,
                    none, [], [Decision], [no_available_strategy(Class)]) :-
    Reason = no_available_strategy_for(Class, EffectiveBackends),
    Decision = retrieval_decision{
                   kind:strategy,
                   selected:none,
                   source_class:none,
                   route:none,
                   rule:no_available_strategy,
                   observed:Observed,
                   reason:Reason
               }.

/* World model cut and plan fingerprint --------------------------------- */

make_world_model_cut(Project, Policy, Request, PKAnalysis, WorldCut) :-
    Consultation = PKAnalysis.consultation,
    WorldCut = retrieval_world_model_cut{
                   project:Project,
                   snapshot_revision:Consultation.snapshot_revision,
                   freshness:Consultation.freshness,
                   coherence:Consultation.coherence,
                   profile:Request.profile,
                   requirement_freshness:Request.freshness,
                   namespace:Policy.namespace
               }.

make_plan_fingerprint(Request, Policy, WorldCut, EffectiveBackends, Plan,
                      Fingerprint) :-
    term_hash(Request, RequestHash),
    plan_strategy_signature(Plan, StrategySignature),
    Fingerprint0 = retrieval_plan_fingerprint{
                       request_hash:RequestHash,
                       project:WorldCut.project,
                       snapshot_revision:WorldCut.snapshot_revision,
                       freshness:WorldCut.freshness,
                       coherence:WorldCut.coherence,
                       profile:WorldCut.profile,
                       requirement_freshness:WorldCut.requirement_freshness,
                       namespace:WorldCut.namespace,
                       policy_version:1,
                       max_attempts:Policy.max_attempts,
                       min_independent_origins:Policy.min_independent_origins,
                       backends:EffectiveBackends,
                       model_expansion:Policy.model_expansion,
                       strategies:StrategySignature,
                       source_dependence_policy:collapse_by_dependence_component
                   },
    closed_data_normalize(Fingerprint0, Fingerprint).

plan_strategy_signature([], []).
plan_strategy_signature([Step|Plan], [step(Step.strategy,
                                          Step.source_class,
                                          Step.route)|Rest]) :-
    plan_strategy_signature(Plan, Rest).

project_kb_observed(PKAnalysis, Observed) :-
    Consultation = PKAnalysis.consultation,
    Observed = retrieval_observed_state{
                   project_kb_status:Consultation.status,
                   project_kb_freshness:Consultation.freshness,
                   project_kb_coherence:Consultation.coherence,
                   project_kb_snapshot_revision:Consultation.snapshot_revision,
                   project_kb_satisfied:Consultation.satisfied
               }.

/* -------------------------------------------------------------------------
 * Bounded attempt ledger (advisory strategy statistics, never authoritative)
 * ---------------------------------------------------------------------- */

attempt_state_get(Registry,
                  Project,
                  Fingerprint,
                  Failures,
                  LastDigest,
                  LastStatus,
                  LastStrategy) :-
    with_mutex(rlm_retrieval_attempts,
               (   retrieval_attempt_state(Registry,
                                           Project,
                                           Fingerprint,
                                           Failures0,
                                           LastDigest0,
                                           LastStatus0,
                                           LastStrategy0)
               ->  Failures = Failures0,
                   LastDigest = LastDigest0,
                   LastStatus = LastStatus0,
                   LastStrategy = LastStrategy0
               ;   Failures = 0,
                   LastDigest = none,
                   LastStatus = none,
                   LastStrategy = none
               )).

update_attempt_state(Registry,
                     Project,
                     Fingerprint,
                     Failures,
                     Digest,
                     Status,
                     Strategy) :-
    with_mutex(rlm_retrieval_attempts,
               (   retractall(retrieval_attempt_state(Registry,
                                                      Project,
                                                      Fingerprint,
                                                      _,
                                                      _,
                                                      _,
                                                      _)),
                   assertz(retrieval_attempt_state(Registry,
                                                   Project,
                                                   Fingerprint,
                                                   Failures,
                                                   Digest,
                                                   Status,
                                                   Strategy))
               )).

clear_attempt_state(Registry, Project, Fingerprint) :-
    with_mutex(rlm_retrieval_attempts,
               retractall(retrieval_attempt_state(Registry,
                                                  Project,
                                                  Fingerprint,
                                                  _,
                                                  _,
                                                  _,
                                                  _))).

update_attempt_after_result(Registry,
                            Project,
                            Fingerprint,
                            satisfied,
                            _PriorFailures,
                            _Digest,
                            _Selected) :-
    !,
    clear_attempt_state(Registry, Project, Fingerprint).
update_attempt_after_result(Registry,
                            Project,
                            Fingerprint,
                            Status,
                            PriorFailures,
                            Digest,
                            Selected) :-
    memberchk(Status,
              [missing,
               stale,
               conflicting,
               incomplete,
               candidate_only]),
    !,
    NewFailures is PriorFailures + 1,
    update_attempt_state(Registry,
                         Project,
                         Fingerprint,
                         NewFailures,
                         Digest,
                         Status,
                         Selected).
update_attempt_after_result(_Registry,
                            _Project,
                            _Fingerprint,
                            _Status,
                            _PriorFailures,
                            _Digest,
                            _Selected).

retrieval_attempt_reset :-
    with_mutex(rlm_retrieval_attempts,
               retractall(retrieval_attempt_state(_, _, _, _, _, _, _))).

retrieval_attempt_reset(Registry, Project) :-
    with_mutex(rlm_retrieval_attempts,
               retractall(retrieval_attempt_state(Registry,
                                                  Project,
                                                  _,
                                                  _,
                                                  _,
                                                  _,
                                                  _))).

retrieval_attempt_stats(Registry, Project, Stats) :-
    findall(Key-Stat,
            (   retrieval_attempt_state(Registry,
                                        Project,
                                        Fingerprint,
                                        Failures,
                                        LastDigest,
                                        LastStatus,
                                        LastStrategy),
                Key = k(Failures,
                        LastStatus,
                        LastStrategy,
                        Fingerprint),
                Stat = retrieval_attempt_stat{
                           fingerprint:Fingerprint,
                           failures:Failures,
                           last_digest:LastDigest,
                           last_status:LastStatus,
                           last_strategy:LastStrategy
                       }
            ),
            Pairs0),
    sort(Pairs0, Pairs),
    pairs_values(Pairs, Stats).

/* -------------------------------------------------------------------------
 * Sensor seam: backend-neutral retrieval observation provider
 * ---------------------------------------------------------------------- */

execute_sensor_plan(Registry,
                    Project,
                    Request,
                    WorldCut,
                    Policy,
                    AttemptNumber,
                    Plan,
                    StepResults,
                    ProviderInvoked) :-
    findall(Result,
            (   member(Step, Plan),
                Step.route == sensor,
                execute_sensor_step(Registry,
                                    Project,
                                    Request,
                                    WorldCut,
                                    Policy,
                                    AttemptNumber,
                                    Step,
                                    Result)
            ),
            StepResults),
    findall(true,
            (   member(Result, StepResults),
                Result.provider_invoked == true
            ),
            Invoked),
    (   Invoked == []
    ->  ProviderInvoked = false
    ;   ProviderInvoked = true
    ).

execute_sensor_step(Registry,
                    Project,
                    Request,
                    WorldCut,
                    Policy,
                    AttemptNumber,
                    Step,
                    StepResult) :-
    SensorRequest = retrieval_sensor_request{
                        strategy:Step.strategy,
                        source_class:Step.source_class,
                        request:Request,
                        world_model_cut:WorldCut,
                        attempt_number:AttemptNumber,
                        namespace:Policy.namespace
                    },
    call_sensor_provider(Registry,
                         Project,
                         SensorRequest,
                         Invoked,
                         RawOutcome),
    normalize_sensor_outcome(RawOutcome,
                             Invoked,
                             Request,
                             Project,
                             Step,
                             AttemptNumber,
                             StepResult).

call_sensor_provider(Registry, Project, SensorRequest, Invoked, Outcome) :-
    catch((  (   retrieval_observation_provider(Registry,
                                                Project,
                                                SensorRequest,
                                                Raw)
             ->  Invoked = true,
                 Outcome = Raw
             ;   Invoked = false,
                 Outcome = error(provider_unavailable)
             )
          ),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   safe_exception_value(Exception, Safe),
              Invoked = true,
              Outcome = error(provider_exception(Safe))
          )).

normalize_sensor_outcome(error(Reason),
                         Invoked,
                         _Request,
                         _Project,
                         Step,
                         _AttemptNumber,
                         StepResult) :-
    !,
    (   Invoked == false,
        Reason == provider_unavailable
    ->  Errors = [provider_unavailable(Step.strategy)]
    ;   Errors = [provider_error(Reason)]
    ),
    StepResult = retrieval_sensor_step_result{
                     strategy:Step.strategy,
                     source_class:Step.source_class,
                     provider_invoked:Invoked,
                     observations:[],
                     errors:Errors,
                     coverage:partial_backend
                 }.
normalize_sensor_outcome(ok(Result0),
                         Invoked,
                         Request,
                         Project,
                         Step,
                         AttemptNumber,
                         StepResult) :-
    !,
    normalize_sensor_result(Result0, ResultOutcome),
    (   ResultOutcome = ok(Observations, Coverage, HostErrors)
    ->  normalize_observations(Observations,
                               Step,
                               Request,
                               Project,
                               AttemptNumber,
                               1,
                               StepRecords,
                               ObservationErrors),
        findall(backend_error(Error),
                member(Error, HostErrors),
                HostErrorTerms),
        append(ObservationErrors, HostErrorTerms, Errors),
        (   Errors == []
        ->  CoverageOut = Coverage
        ;   CoverageOut = partial_backend
        ),
        append(StepRecords, [], Records),
        StepResult = retrieval_sensor_step_result{
                         strategy:Step.strategy,
                         source_class:Step.source_class,
                         provider_invoked:Invoked,
                         observations:Records,
                         errors:Errors,
                         coverage:CoverageOut
                     }
    ;   ResultOutcome = error(Reason),
        StepResult = retrieval_sensor_step_result{
                         strategy:Step.strategy,
                         source_class:Step.source_class,
                         provider_invoked:Invoked,
                         observations:[],
                         errors:[invalid_provider_result(Reason)],
                         coverage:partial_backend
                     }
    ).
normalize_sensor_outcome(Other,
                         Invoked,
                         _Request,
                         _Project,
                         Step,
                         _AttemptNumber,
                         StepResult) :-
    safe_closed_value(Other, Safe),
    StepResult = retrieval_sensor_step_result{
                     strategy:Step.strategy,
                     source_class:Step.source_class,
                     provider_invoked:Invoked,
                     observations:[],
                     errors:[invalid_provider_result(Safe)],
                     coverage:partial_backend
                 }.

normalize_sensor_result(Result0, Outcome) :-
    (   is_list(Result0)
    ->  Outcome = ok(Result0, heuristic, [])
    ;   catch(( closed_data_normalize(Result0, Result),
                (   is_dict(Result)
                ->  normalize_sensor_result_dict(Result, Outcome)
                ;   Outcome = error(expected_dict)
                )
              ),
              Exception,
              (   control_exception(Exception)
              ->  throw(Exception)
              ;   Exception = retrieval_fault(Fault)
              ->  Outcome = error(Fault)
              ;   safe_exception_value(Exception, Safe),
                  Outcome = error(normalization_exception(Safe))
              ))
    ).

normalize_sensor_result_dict(Result, Outcome) :-
    catch(normalize_sensor_result_dict_(Result, Outcome),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   Exception = retrieval_fault(Fault)
          ->  Outcome = error(Fault)
          ;   safe_exception_value(Exception, Safe),
              Outcome = error(normalization_exception(Safe))
          )).

normalize_sensor_result_dict_(Result, Outcome) :-
    dict_keys(Result, Keys),
    subtract(Keys, [observations, coverage, errors], Unknown),
    (   Unknown == []
    ->  true
    ;   throw(retrieval_fault(unknown_fields(Unknown)))
    ),
    (   get_dict(observations, Result, Observations)
    ->  true
    ;   throw(retrieval_fault(missing_field(observations)))
    ),
    (   is_list(Observations)
    ->  true
    ;   throw(retrieval_fault(invalid_observations))
    ),
    (   get_dict(coverage, Result, CoverageRaw)
    ->  normalize_coverage_atom(CoverageRaw, CoverageOutcome)
    ;   CoverageOutcome = ok(heuristic)
    ),
    (   CoverageOutcome = ok(Coverage)
    ->  true
    ;   CoverageOutcome = error(CoverageError),
        throw(retrieval_fault(invalid_coverage(CoverageError)))
    ),
    (   get_dict(errors, Result, ErrorsRaw)
    ->  (   is_list(ErrorsRaw)
        ->  normalize_error_list(ErrorsRaw, ErrorsOutcome)
        ;   ErrorsOutcome = error(invalid_errors)
        )
    ;   ErrorsOutcome = ok([])
    ),
    (   ErrorsOutcome = ok(Errors)
    ->  true
    ;   ErrorsOutcome = error(ErrorsError),
        throw(retrieval_fault(invalid_errors(ErrorsError)))
    ),
    Outcome = ok(Observations, Coverage, Errors).

normalize_coverage_atom(Raw, Outcome) :-
    catch(( normalize_text_atom(coverage, Raw, Atom),
            retrieval_coverage_values(Values),
            (   memberchk(Atom, Values)
            ->  Outcome = ok(Atom)
            ;   Outcome = error(invalid_coverage(Atom))
            )
          ),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   safe_exception_value(Exception, Safe),
              Outcome = error(Safe)
          )).

normalize_error_list(Errors0, Outcome) :-
    catch(( maplist(closed_data_normalize, Errors0, Errors),
            Outcome = ok(Errors)
          ),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   safe_exception_value(Exception, Safe),
              Outcome = error(Safe)
          )).

normalize_observations(Observations,
                       Step,
                       Request,
                       Project,
                       AttemptNumber,
                       Index,
                       Records,
                       Errors) :-
    normalize_observations_(Observations,
                            Step,
                            Request,
                            Project,
                            AttemptNumber,
                            Index,
                            [],
                            RecordsRev,
                            [],
                            ErrorsRev),
    reverse(RecordsRev, Records),
    reverse(ErrorsRev, Errors).

normalize_observations_([], _Step, _Request, _Project, _AttemptNumber, _Index,
                        RecordsAcc, Records, ErrorsAcc, Errors) :-
    Records = RecordsAcc,
    Errors = ErrorsAcc.
normalize_observations_([Observation|Observations],
                        Step,
                        Request,
                        Project,
                        AttemptNumber,
                        Index,
                        RecordsAcc,
                        Records,
                        ErrorsAcc,
                        Errors) :-
    normalize_observation(Observation,
                          Step,
                          Request,
                          Project,
                          AttemptNumber,
                          Index,
                          Outcome),
    Next is Index + 1,
    (   Outcome = ok(Record)
    ->  RecordsAcc1 = [Record|RecordsAcc],
        ErrorsAcc1 = ErrorsAcc
    ;   Outcome = error(Reason),
        RecordsAcc1 = RecordsAcc,
        ErrorsAcc1 = [invalid_observation(Index, Reason)|ErrorsAcc]
    ),
    normalize_observations_(Observations,
                            Step,
                            Request,
                            Project,
                            AttemptNumber,
                            Next,
                            RecordsAcc1,
                            Records,
                            ErrorsAcc1,
                            Errors).

normalize_observation(Observation0,
                      Step,
                      Request,
                      Project,
                      AttemptNumber,
                      Index,
                      Outcome) :-
    catch(( closed_data_normalize(Observation0, Observation),
            normalize_observation_closed(Observation,
                                         Step,
                                         Request,
                                         Project,
                                         AttemptNumber,
                                         Index,
                                         Outcome)
          ),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   request_exception(Exception, error(Reason)),
              Outcome = error(Reason)
          )).

normalize_observation_closed(Observation,
                             Step,
                             Request,
                             _Project,
                             _AttemptNumber,
                             _Index,
                             Outcome) :-
    (   is_dict(Observation)
    ->  true
    ;   throw(retrieval_fault(expected_dict))
    ),
    dict_keys(Observation, Keys),
    observation_allowed_fields(Allowed),
    subtract(Keys, Allowed, Unknown),
    (   Unknown == []
    ->  true
    ;   throw(retrieval_fault(unknown_fields(Unknown)))
    ),
    (   get_dict(id, Observation, IdRaw)
    ->  normalize_text_atom(id, IdRaw, RawId)
    ;   throw(retrieval_fault(missing_field(id)))
    ),
    (   get_dict(claim, Observation, Claim)
    ->  true
    ;   throw(retrieval_fault(missing_field(claim)))
    ),
    (   get_dict(source, Observation, SourceRaw)
    ->  normalize_text_atom(source, SourceRaw, Source)
    ;   throw(retrieval_fault(missing_field(source)))
    ),
    observation_optional_kind(Observation, Kind),
    observation_optional_source_class(Observation, Step, SourceClass),
    observation_optional_text(Observation, origin, Source, Origin),
    observation_optional_text(Observation,
                              dependence_component,
                              Origin,
                              Dependence),
    observation_optional_trust(Observation, Trust),
    observation_optional_freshness(Observation, Freshness),
    observation_optional_field(Observation, snapshot_revision, none, Revision),
    observation_optional_field(Observation, coherence, none, Coherence),
    observation_optional_field(Observation, provenance, none, Provenance),
    observation_optional_stance(Observation, Stance),
    observation_optional_role(Observation, Role),
    observation_optional_integrity(Observation, Integrity),
    observation_optional_support_refs(Observation, SupportRefs),
    observation_optional_field(Observation, backend_rank, none, BackendRank),
    observation_optional_field(Observation, lineage, none, Lineage),
    subject_from_request(Request, DefaultSubject),
    observation_optional_field(Observation,
                               subject,
                               DefaultSubject,
                               Subject),
    Id = retrieval_evidence(SourceClass, Source, RawId),
    base_evidence(Id,
                  Kind,
                  Subject,
                  Claim,
                  Request.requirement,
                  Source,
                  SourceClass,
                  Origin,
                  Trust,
                  Freshness,
                  Record0),
    update_record(Record0,
                  [dependence_component-Dependence,
                   snapshot_revision-Revision,
                   coherence-Coherence,
                   provenance-Provenance,
                   observation-RawId,
                   file-Request.file,
                   path-none,
                   span-none,
                   stance-Stance,
                   role-Role,
                   integrity-Integrity,
                   authoritative-true,
                   support_refs-SupportRefs,
                   backend_rank-BackendRank,
                   lineage-Lineage,
                   detail-observation],
                  Record),
    Outcome = ok(Record).

observation_allowed_fields(
    [id,
     claim,
     kind,
     source,
     source_class,
     origin,
     dependence_component,
     trust_class,
     freshness,
     snapshot_revision,
     coherence,
     provenance,
     stance,
     role,
     integrity,
     support_refs,
     backend_rank,
     lineage,
     subject]).

observation_optional_kind(Observation, Kind) :-
    (   get_dict(kind, Observation, Raw)
    ->  normalize_text_atom(kind, Raw, Kind0),
        retrieval_observation_statuses(Kinds),
        (   memberchk(Kind0, Kinds)
        ->  Kind = Kind0
        ;   throw(retrieval_fault(invalid_observation_kind(Kind0)))
        )
    ;   Kind = retrieved_observation
    ).

observation_optional_source_class(Observation, Step, SourceClass) :-
    (   get_dict(source_class, Observation, Raw)
    ->  normalize_text_atom(source_class, Raw, Found),
        retrieval_source_classes(Classes),
        (   memberchk(Found, Classes)
        ->  true
        ;   throw(retrieval_fault(invalid_source_class(Found)))
        ),
        (   Found == Step.source_class
        ->  SourceClass = Found
        ;   throw(retrieval_fault(source_class_mismatch(Step.source_class,
                                                       Found)))
        )
    ;   SourceClass = Step.source_class
    ).

observation_optional_text(Observation, Key, Default, Value) :-
    (   get_dict(Key, Observation, Raw)
    ->  normalize_text_atom(Key, Raw, Value)
    ;   Value = Default
    ).

observation_optional_field(Observation, Key, Default, Value) :-
    (   get_dict(Key, Observation, Raw)
    ->  Value = Raw
    ;   Value = Default
    ).

observation_optional_trust(Observation, Trust) :-
    (   get_dict(trust_class, Observation, Raw)
    ->  normalize_text_atom(trust_class, Raw, Atom),
        retrieval_trust_classes(Classes),
        (   memberchk(Atom, Classes)
        ->  Trust = Atom
        ;   throw(retrieval_fault(invalid_trust_class(Atom)))
        )
    ;   Trust = observed
    ).

observation_optional_freshness(Observation, Freshness) :-
    (   get_dict(freshness, Observation, Raw)
    ->  normalize_text_atom(freshness, Raw, Atom),
        (   memberchk(Atom, [current, stale, unknown])
        ->  Freshness = Atom
        ;   throw(retrieval_fault(invalid_observation_freshness(Atom)))
        )
    ;   Freshness = unknown
    ).

observation_optional_stance(Observation, Stance) :-
    (   get_dict(stance, Observation, Raw)
    ->  normalize_text_atom(stance, Raw, Atom),
        (   memberchk(Atom, [support, oppose, neutral])
        ->  Stance = Atom
        ;   throw(retrieval_fault(invalid_stance(Atom)))
        )
    ;   Stance = support
    ).

observation_optional_role(Observation, Role) :-
    (   get_dict(role, Observation, Raw)
    ->  normalize_text_atom(role, Raw, Atom),
        (   memberchk(Atom,
                      [evidence,
                       counterexample,
                       defeater,
                       exception,
                       identity_counterexample])
        ->  Role = Atom
        ;   throw(retrieval_fault(invalid_role(Atom)))
        )
    ;   Role = evidence
    ).

observation_optional_integrity(Observation, Integrity) :-
    (   get_dict(integrity, Observation, Raw)
    ->  normalize_text_atom(integrity, Raw, Atom),
        (   memberchk(Atom, [clean, suspicious])
        ->  Integrity = Atom
        ;   throw(retrieval_fault(invalid_integrity(Atom)))
        )
    ;   Integrity = clean
    ).

observation_optional_support_refs(Observation, SupportRefs) :-
    (   get_dict(support_refs, Observation, Raw)
    ->  (   is_list(Raw)
        ->  normalize_text_atoms(Raw, SupportRefs)
        ;   throw(retrieval_fault(invalid_support_refs(Raw)))
        )
    ;   SupportRefs = []
    ).

/* -------------------------------------------------------------------------
 * Optional model expansion seam (explicitly host-configured, candidate only)
 * ---------------------------------------------------------------------- */

maybe_expand(Policy,
             Registry,
             Project,
             Request,
             WorldCut,
             AttemptNumber,
             BaseEval,
             ExpansionTrace,
             CandidateEvidence,
             ExtraGaps,
             FinalStatus) :-
    BaseStatus = BaseEval.status,
    BaseGaps = BaseEval.gaps,
    HasSupport = BaseEval.has_support,
    (   Policy.model_expansion == enabled,
        HasSupport == false,
        memberchk(BaseStatus,
                  [missing, stale, incomplete, candidate_only])
    ->  ExpansionRequest = retrieval_expansion_request{
                              request:Request,
                              world_model_cut:WorldCut,
                              attempt_number:AttemptNumber,
                              gaps:BaseGaps,
                              namespace:Policy.namespace
                          },
        call_expansion_provider(Registry,
                                Project,
                                ExpansionRequest,
                                Invoked,
                                RawOutcome),
        normalize_expansion_outcome(RawOutcome,
                                    Invoked,
                                    BaseStatus,
                                    Request,
                                    Project,
                                    AttemptNumber,
                                    ExpansionTrace,
                                    CandidateEvidence,
                                    ExtraGaps,
                                    FinalStatus)
    ;   expansion_not_invoked_reason(Policy,
                                      BaseStatus,
                                      HasSupport,
                                      Reason),
        expansion_trace_not_invoked(Policy, Reason, ExpansionTrace),
        CandidateEvidence = [],
        ExtraGaps = [],
        FinalStatus = BaseStatus
    ).

expansion_not_invoked_reason(Policy, _Status, _HasSupport, disabled) :-
    Policy.model_expansion \== enabled,
    !.
expansion_not_invoked_reason(_Policy, _Status, true,
                             authoritative_support_sufficient) :- !.
expansion_not_invoked_reason(_Policy, conflicting, false, conflict_preserved) :- !.
expansion_not_invoked_reason(_Policy, satisfied, false,
                             authoritative_support_sufficient) :- !.
expansion_not_invoked_reason(_Policy, exhausted, false, exhausted) :- !.
expansion_not_invoked_reason(_Policy, _Status, false, not_needed).

expansion_trace_not_invoked(Policy, Reason, ExpansionTrace) :-
    boolean_for_model_expansion(Policy.model_expansion, Enabled),
    ExpansionTrace = retrieval_expansion_trace{
                         enabled:Enabled,
                         invoked:false,
                         reason:Reason,
                         usage:retrieval_usage{model_calls:0, cost:0},
                         candidate_only:true,
                         trace:none
                     }.

call_expansion_provider(Registry,
                        Project,
                        ExpansionRequest,
                        Invoked,
                        Outcome) :-
    catch((  (   retrieval_expansion_provider(Registry,
                                              Project,
                                              ExpansionRequest,
                                              Raw)
             ->  Invoked = true,
                 Outcome = Raw
             ;   Invoked = false,
                 Outcome = error(provider_unavailable)
             )
          ),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   safe_exception_value(Exception, Safe),
              Invoked = true,
              Outcome = error(provider_exception(Safe))
          )).

normalize_expansion_outcome(error(Reason),
                            Invoked,
                            BaseStatus,
                            _Request,
                            _Project,
                            _AttemptNumber,
                            ExpansionTrace,
                            [],
                            ExtraGaps,
                            BaseStatus) :-
    !,
    (   Invoked == false,
        Reason == provider_unavailable
    ->  TraceReason = provider_unavailable,
        ExtraGaps = [model_expansion_unavailable]
    ;   TraceReason = provider_error(Reason),
        ExtraGaps = [model_expansion_failed(Reason)]
    ),
    ExpansionTrace = retrieval_expansion_trace{
                         enabled:true,
                         invoked:Invoked,
                         reason:TraceReason,
                         usage:retrieval_usage{model_calls:0, cost:0},
                         candidate_only:true,
                         trace:none
                     }.
normalize_expansion_outcome(ok(Result0),
                            _Invoked,
                            BaseStatus,
                            Request,
                            Project,
                            AttemptNumber,
                            ExpansionTrace,
                            CandidateEvidence,
                            ExtraGaps,
                            FinalStatus) :-
    !,
    normalize_expansion_result(Result0,
                               Request,
                               Project,
                               AttemptNumber,
                               ResultOutcome),
    (   ResultOutcome = ok(CandidateEvidence, Usage, TraceData)
    ->  ExpansionTrace = retrieval_expansion_trace{
                             enabled:true,
                             invoked:true,
                             reason:completed,
                             usage:Usage,
                             candidate_only:true,
                             trace:TraceData
                         },
        (   CandidateEvidence == []
        ->  ExtraGaps = [model_expansion_empty],
            FinalStatus = BaseStatus
        ;   ExtraGaps = [model_expansion_candidate_only],
            (   BaseStatus == missing
            ->  FinalStatus = candidate_only
            ;   FinalStatus = BaseStatus
            )
        )
    ;   ResultOutcome = error(Reason),
        ExpansionTrace = retrieval_expansion_trace{
                             enabled:true,
                             invoked:true,
                             reason:invalid_result(Reason),
                             usage:retrieval_usage{model_calls:0, cost:0},
                             candidate_only:true,
                             trace:none
                         },
        CandidateEvidence = [],
        ExtraGaps = [model_expansion_invalid_result(Reason)],
        FinalStatus = BaseStatus
    ).
normalize_expansion_outcome(Other,
                            Invoked,
                            BaseStatus,
                            _Request,
                            _Project,
                            _AttemptNumber,
                            ExpansionTrace,
                            [],
                            [model_expansion_invalid_result(Safe)],
                            BaseStatus) :-
    safe_closed_value(Other, Safe),
    ExpansionTrace = retrieval_expansion_trace{
                         enabled:true,
                         invoked:Invoked,
                         reason:invalid_result(Safe),
                         usage:retrieval_usage{model_calls:0, cost:0},
                         candidate_only:true,
                         trace:none
                     }.

normalize_expansion_result(Result0, Request, Project, AttemptNumber, Outcome) :-
    catch(( closed_data_normalize(Result0, Result),
            normalize_expansion_result_closed(Result,
                                              Request,
                                              Project,
                                              AttemptNumber,
                                              Outcome)
          ),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   request_exception(Exception, error(Reason)),
              Outcome = error(Reason)
          )).

normalize_expansion_result_closed(Result,
                                  Request,
                                  Project,
                                  AttemptNumber,
                                  Outcome) :-
    (   is_dict(Result)
    ->  true
    ;   throw(retrieval_fault(expected_dict))
    ),
    dict_keys(Result, Keys),
    subtract(Keys, [expansions, usage, trace], Unknown),
    (   Unknown == []
    ->  true
    ;   throw(retrieval_fault(unknown_fields(Unknown)))
    ),
    (   get_dict(expansions, Result, Expansions)
    ->  (   is_list(Expansions)
        ->  true
        ;   throw(retrieval_fault(invalid_expansions))
        )
    ;   throw(retrieval_fault(missing_field(expansions)))
    ),
    (   get_dict(usage, Result, UsageRaw)
    ->  normalize_expansion_usage(UsageRaw, UsageOutcome)
    ;   UsageOutcome = ok(retrieval_usage{model_calls:0, cost:0})
    ),
    (   UsageOutcome = ok(Usage)
    ->  true
    ;   UsageOutcome = error(UsageError),
        throw(retrieval_fault(invalid_usage(UsageError)))
    ),
    (   get_dict(trace, Result, TraceData)
    ->  true
    ;   TraceData = none
    ),
    normalize_expansion_items(Expansions,
                              Request,
                              Project,
                              AttemptNumber,
                              1,
                              Records),
    Outcome = ok(Records, Usage, TraceData).

normalize_expansion_usage(UsageRaw, Outcome) :-
    (   is_dict(UsageRaw)
    ->  dict_keys(UsageRaw, Keys),
        subtract(Keys, [model_calls, cost], Unknown),
        (   Unknown == []
        ->  true
        ;   throw(retrieval_fault(unknown_fields(Unknown)))
        ),
        (   get_dict(model_calls, UsageRaw, Calls)
        ->  (   integer(Calls), Calls >= 0
            ->  true
            ;   throw(retrieval_fault(invalid_model_calls(Calls)))
            )
        ;   Calls = 0
        ),
        (   get_dict(cost, UsageRaw, Cost)
        ->  (   number(Cost), Cost >= 0
            ->  true
            ;   throw(retrieval_fault(invalid_cost(Cost)))
            )
        ;   Cost = 0
        ),
        Outcome = ok(retrieval_usage{model_calls:Calls, cost:Cost})
    ;   Outcome = error(expected_dict)
    ).

normalize_expansion_items([], _Request, _Project, _AttemptNumber, _Index, []).
normalize_expansion_items([Item0|Items],
                          Request,
                          Project,
                          AttemptNumber,
                          Index,
                          [Record|Records]) :-
    normalize_expansion_item(Item0,
                             Request,
                             Project,
                             AttemptNumber,
                             Index,
                             Record),
    Next is Index + 1,
    normalize_expansion_items(Items,
                              Request,
                              Project,
                              AttemptNumber,
                              Next,
                              Records).

normalize_expansion_item(Item0,
                         Request,
                         Project,
                         AttemptNumber,
                         Index,
                         Record) :-
    catch(( closed_data_normalize(Item0, Item),
            normalize_expansion_item_closed(Item,
                                            Request,
                                            Project,
                                            AttemptNumber,
                                            Index,
                                            Record)
          ),
          Exception,
          (   control_exception(Exception)
          ->  throw(Exception)
          ;   request_exception(Exception, error(Reason)),
              throw(retrieval_fault(invalid_expansion(Index, Reason)))
          )).

normalize_expansion_item_closed(Item,
                                Request,
                                Project,
                                AttemptNumber,
                                Index,
                                Record) :-
    (   is_dict(Item)
    ->  true
    ;   throw(retrieval_fault(expected_dict))
    ),
    dict_keys(Item, Keys),
    subtract(Keys,
             [id,
              claim,
              query,
              provenance,
              detail,
              snapshot_revision,
              lineage],
             Unknown),
    (   Unknown == []
    ->  true
    ;   throw(retrieval_fault(unknown_fields(Unknown)))
    ),
    (   get_dict(claim, Item, Claim)
    ->  true
    ;   get_dict(query, Item, QueryClaim)
    ->  Claim = QueryClaim
    ;   throw(retrieval_fault(missing_field(claim)))
    ),
    (   get_dict(id, Item, IdRaw)
    ->  normalize_text_atom(id, IdRaw, RawId)
    ;   term_hash(Claim, ClaimHash),
        RawId = expansion(Index, ClaimHash)
    ),
    observation_optional_field(Item, snapshot_revision, none, Revision),
    observation_optional_field(Item, provenance, none, Provenance),
    observation_optional_field(Item, lineage, none, Lineage),
    (   get_dict(detail, Item, Detail0)
    ->  Detail = Detail0
    ;   get_dict(query, Item, Detail)
    ->  true
    ;   Detail = none
    ),
    subject_from_request(Request, Subject),
    Id = model_expansion_candidate(Project,
                                   AttemptNumber,
                                   Index,
                                   RawId),
    base_evidence(Id,
                  candidate,
                  Subject,
                  Claim,
                  Request.requirement,
                  model_expansion,
                  model_expansion,
                  model_expansion,
                  candidate,
                  unknown,
                  Record0),
    update_record(Record0,
                  [snapshot_revision-Revision,
                   provenance-Provenance,
                   lineage-Lineage,
                   detail-Detail,
                   stance-neutral,
                   role-evidence,
                   integrity-clean,
                   authoritative-false,
                   freshness-unknown,
                   trust_class-candidate,
                   observation-none,
                   dependence_component-model_expansion,
                   support_refs-[]],
                  Record).

/* -------------------------------------------------------------------------
 * Exhausted/no-progress and retrieval attempt execution
 * ---------------------------------------------------------------------- */

exhausted_answer(Binding,
                 Request,
                 Selected,
                 Plan,
                 Explanation,
                 PKAnalysis,
                 WorldCut,
                 Fingerprint,
                 PlanGaps,
                 PriorFailures,
                 LastDigest,
                 LastStatus,
                 LastStrategy,
                 Answer,
                 Evidence) :-
    Binding = retrieval_binding(_Registry, Project, Policy),
    exhausted_base_eval(Request,
                        Policy,
                        Project,
                        WorldCut,
                        PKAnalysis,
                        Plan,
                        PlanGaps,
                        PriorFailures,
                        LastDigest,
                        LastStatus,
                        LastStrategy,
                        BaseEval),
    boolean_for_model_expansion(Policy.model_expansion, Enabled),
    ExpansionTrace = retrieval_expansion_trace{
                         enabled:Enabled,
                         invoked:false,
                         reason:exhausted,
                         usage:retrieval_usage{model_calls:0, cost:0},
                         candidate_only:true,
                         trace:none
                     },
    AttemptNumber is PriorFailures + 1,
    AttemptInfo = retrieval_attempt{
                      attempt_number:AttemptNumber,
                      max_attempts:Policy.max_attempts,
                      prior_failures:PriorFailures,
                      provider_invoked:false,
                      no_progress:true,
                      exhausted:true,
                      fingerprint:Fingerprint
                  },
    Reason = retrieval_budget_exhausted(PriorFailures,
                                        Policy.max_attempts),
    finalize_answer(Binding,
                    Request,
                    Selected,
                    Plan,
                    Explanation,
                    PKAnalysis,
                    WorldCut,
                    Policy,
                    Fingerprint,
                    BaseEval,
                    exhausted,
                    BaseEval.evidence,
                    BaseEval.gaps,
                    ExpansionTrace,
                    AttemptInfo,
                    Reason,
                    AnswerRaw),
    closed_data_normalize(AnswerRaw, Answer),
    get_dict(evidence, Answer, Evidence).

exhausted_base_eval(Request,
                    Policy,
                    Project,
                    WorldCut,
                    PKAnalysis,
                    _Plan,
                    PlanGaps,
                    PriorFailures,
                    _LastDigest,
                    LastStatus,
                    LastStrategy,
                    BaseEval) :-
    missing_evidence_record(Request,
                            Project,
                            WorldCut,
                            retrieval_budget_exhausted,
                            MissingRecord),
    append(PKAnalysis.evidence, [MissingRecord], Evidence0),
    sort_evidence_records(Evidence0, Evidence),
    Gaps0 = [retrieval_budget_exhausted(PriorFailures,
                                         Policy.max_attempts)],
    append(PKAnalysis.gaps, PlanGaps, Gaps1),
    append(Gaps1, Gaps0, Gaps2),
    last_attempt_gaps(LastStatus, LastStrategy, LastGaps),
    append(Gaps2, LastGaps, Gaps3),
    sort_unique_terms(Gaps3, Gaps),
    compute_corroboration(Request,
                          Policy,
                          [],
                          false,
                          none,
                          Origins,
                          Weak,
                          Required,
                          CorroboratedSatisfied,
                          _CorroborationGaps),
    build_obligations(Request,
                      Policy,
                      [],
                      [],
                      [],
                      false,
                      Origins,
                      Weak,
                      Required,
                      CorroboratedSatisfied,
                      Obligations),
    empty_selection_integrity(Integrity),
    BaseEval = retrieval_base_eval{
                   status:exhausted,
                   evidence:Evidence,
                   gaps:Gaps,
                   obligations:Obligations,
                   support_closure:resource_limited,
                   search_coverage:unknown,
                   opposition_coverage:not_sought,
                   selection_integrity:Integrity,
                   support_dependencies:[],
                   counterevidence:[],
                   has_support:false
               }.

last_attempt_gaps(none, _Strategy, []) :- !.
last_attempt_gaps(Status, none, [last_attempt_status(Status)]) :- !.
last_attempt_gaps(Status, Strategy, [last_attempt(Status, Strategy)]).

run_retrieval_attempt(Binding,
                      Request,
                      Selected,
                      Plan,
                      Explanation,
                      PKAnalysis,
                      WorldCut,
                      Fingerprint,
                      PlanGaps,
                      _EffectiveBackends,
                      PriorFailures,
                      LastDigest,
                      Answer,
                      Evidence) :-
    Binding = retrieval_binding(Registry, Project, Policy),
    AttemptNumber is PriorFailures + 1,
    execute_sensor_plan(Registry,
                        Project,
                        Request,
                        WorldCut,
                        Policy,
                        AttemptNumber,
                        Plan,
                        StepResults,
                        ProviderInvoked),
    evaluate_base(Request,
                  Policy,
                  Project,
                  WorldCut,
                  PKAnalysis,
                  Plan,
                  PlanGaps,
                  StepResults,
                  BaseEval),
    maybe_expand(Policy,
                 Registry,
                 Project,
                 Request,
                 WorldCut,
                 AttemptNumber,
                 BaseEval,
                 ExpansionTrace,
                 CandidateEvidence,
                 ExtraGaps,
                 FinalStatus),
    append(BaseEval.evidence, CandidateEvidence, Evidence0),
    sort_evidence_records(Evidence0, FinalEvidence),
    append(BaseEval.gaps, ExtraGaps, Gaps0),
    sort_unique_terms(Gaps0, FinalGaps),
    evidence_digest(FinalEvidence, Digest),
    (   PriorFailures > 0,
        LastDigest \== none,
        LastDigest == Digest
    ->  NoProgress = true
    ;   NoProgress = false
    ),
    update_attempt_after_result(Registry,
                                Project,
                                Fingerprint,
                                FinalStatus,
                                PriorFailures,
                                Digest,
                                Selected),
    AttemptInfo = retrieval_attempt{
                      attempt_number:AttemptNumber,
                      max_attempts:Policy.max_attempts,
                      prior_failures:PriorFailures,
                      provider_invoked:ProviderInvoked,
                      no_progress:NoProgress,
                      exhausted:false,
                      fingerprint:Fingerprint
                  },
    finalize_answer(Binding,
                    Request,
                    Selected,
                    Plan,
                    Explanation,
                    PKAnalysis,
                    WorldCut,
                    Policy,
                    Fingerprint,
                    BaseEval,
                    FinalStatus,
                    FinalEvidence,
                    FinalGaps,
                    ExpansionTrace,
                    AttemptInfo,
                    none,
                    AnswerRaw),
    closed_data_normalize(AnswerRaw, Answer),
    get_dict(evidence, Answer, Evidence).

evidence_digest(Evidence, Digest) :-
    term_hash(Evidence, Digest).

/* -------------------------------------------------------------------------
 * Base evidence evaluation (hard admission, conflicts, corroboration, gaps)
 * ---------------------------------------------------------------------- */

evaluate_base(Request,
              Policy,
              Project,
              WorldCut,
              PKAnalysis,
              Plan,
              PlanGaps,
              StepResults,
              BaseEval) :-
    collect_step_records(StepResults,
                         StepRecords,
                         BackendErrorGaps,
                         CoverageValues),
    append(PKAnalysis.evidence, StepRecords, RawRecords0),
    sort_evidence_records(RawRecords0, RawRecords),
    classify_records(RawRecords,
                     Request,
                     class_state(S0,
                                 O0,
                                 N,
                                 St,
                                 C,
                                 Rejected,
                                 ClassGaps)),
    resolve_conflict(Project,
                     Request,
                     S0,
                     O0,
                     Support,
                     Opposition,
                     ConflictGaps,
                     ConflictStatus,
                     Counterevidence),
    compute_corroboration(Request,
                          Policy,
                          Support,
                          ConflictStatus,
                          CorroboratedRecord,
                          Origins,
                          Weak,
                          Required,
                          CorroboratedSatisfied,
                          CorroborationGaps),
    support_refs_status(Support,
                        Opposition,
                        N,
                        SupportDeps,
                        MissingSupportFlag,
                        ClosureGaps),
    (   StepResults \== []
    ->  SearchPerformed = true
    ;   SearchPerformed = false
    ),
    build_obligations(Request,
                      Policy,
                      Support,
                      Opposition,
                      St,
                      SearchPerformed,
                      Origins,
                      Weak,
                      Required,
                      CorroboratedSatisfied,
                      Obligations),
    blocking_obligation_gaps(Request,
                             Support,
                             Obligations,
                             Required,
                             BlockingGaps,
                             _IsBlocked),
    decide_base_status(ConflictStatus,
                       Support,
                       St,
                       C,
                       Plan,
                       BackendErrorGaps,
                       MissingSupportFlag,
                       Required,
                       CorroboratedSatisfied,
                       BlockingGaps,
                       Status),
    status_gaps(Status, Support, St, StatusGaps),
    append(ConflictGaps, CorroborationGaps, GapA),
    append(GapA, ClosureGaps, GapB),
    append(GapB, BlockingGaps, GapC),
    append(GapC, StatusGaps, GapD),
    append(ClassGaps, BackendErrorGaps, EvalGapsA),
    append(PlanGaps, EvalGapsA, EvalGapsB),
    append(PKAnalysis.gaps, EvalGapsB, EvalGapsC),
    append(EvalGapsC, GapD, AllGaps0),
    sort_unique_terms(AllGaps0, AllGaps),
    missing_record_for_status(Status,
                              Support,
                              St,
                              Request,
                              Project,
                              WorldCut,
                              MissingRecords),
    corroborated_records(CorroboratedRecord, CorroboratedRecords),
    append(Support, Opposition, EvidenceA),
    append(EvidenceA, N, EvidenceB),
    append(EvidenceB, St, EvidenceC),
    append(EvidenceC, C, EvidenceD),
    append(EvidenceD, CorroboratedRecords, EvidenceE),
    append(EvidenceE, MissingRecords, EvidenceF),
    sort_evidence_records(EvidenceF, Evidence),
    compute_search_coverage(PKAnalysis,
                            Plan,
                            StepResults,
                            CoverageValues,
                            BackendErrorGaps,
                            SearchCoverage),
    compute_opposition_coverage(Opposition,
                                StepResults,
                                BackendErrorGaps,
                                SearchCoverage,
                                OppositionCoverage),
    support_closure_for(Status,
                        MissingSupportFlag,
                        BackendErrorGaps,
                        Plan,
                        SupportClosure),
    build_selection_integrity(RawRecords,
                              Support,
                              Opposition,
                              N,
                              St,
                              C,
                              Rejected,
                              Integrity),
    (   Support \== []
    ->  HasSupport = true
    ;   HasSupport = false
    ),
    BaseEval = retrieval_base_eval{
                   status:Status,
                   evidence:Evidence,
                   gaps:AllGaps,
                   obligations:Obligations,
                   support_closure:SupportClosure,
                   search_coverage:SearchCoverage,
                   opposition_coverage:OppositionCoverage,
                   selection_integrity:Integrity,
                   support_dependencies:SupportDeps,
                   counterevidence:Counterevidence,
                   has_support:HasSupport
               }.

collect_step_records(StepResults, Records, ErrorGaps, Coverages) :-
    findall(Record,
            (   member(Result, StepResults),
                member(Record, Result.observations)
            ),
            Records),
    findall(Gap,
            (   member(Result, StepResults),
                Strategy = Result.strategy,
                member(Error, Result.errors),
                step_error_gap(Strategy, Error, Gap)
            ),
            ErrorGaps0),
    sort_unique_terms(ErrorGaps0, ErrorGaps),
    findall(Coverage,
            (   member(Result, StepResults),
                Coverage = Result.coverage
            ),
            Coverages).

step_error_gap(_Strategy, provider_unavailable(S),
               backend_unavailable(S)) :- !.
step_error_gap(Strategy, provider_error(Reason),
               backend_error(Strategy, Reason)) :- !.
step_error_gap(Strategy, backend_error(Error),
               backend_error(Strategy, Error)) :- !.
step_error_gap(Strategy, invalid_observation(Index, Reason),
               invalid_observation(Strategy, Index, Reason)) :- !.
step_error_gap(Strategy, invalid_provider_result(Reason),
               invalid_provider_result(Strategy, Reason)) :- !.
step_error_gap(Strategy, Error, sensor_error(Strategy, Error)).

/* Classification: hard admission before any ranking --------------------- */

classify_records(RawRecords, Request, Classified) :-
    classify_records_(RawRecords,
                      Request,
                      class_state([],[],[],[],[],[],[]),
                      class_state(Sr,
                                  Or,
                                  Nr,
                                  Str,
                                  Cr,
                                  Rr,
                                  Gr)),
    sort_evidence_records(Sr, S),
    sort_evidence_records(Or, O),
    sort_evidence_records(Nr, N),
    sort_evidence_records(Str, St),
    sort_evidence_records(Cr, C),
    sort_unique_terms(Rr, R),
    sort_unique_terms(Gr, G),
    Classified = class_state(S, O, N, St, C, R, G).

classify_records_([], _Request, State, State).
classify_records_([Record|Records], Request, State0, State) :-
    classify_one(Record, Request, State0, State1),
    classify_records_(Records, Request, State1, State).

classify_one(Record,
             Request,
             class_state(S, O, N, St, C, R, G),
             State) :-
    (   \+ record_source_allowed(Record, Request)
    ->  Rejection = retrieval_rejection{
                        id:Record.id,
                        observation:Record.observation,
                        source:Record.source,
                        source_class:Record.source_class,
                        reason:source_not_allowed
                    },
        Gap = source_not_allowed(Record.source_class),
        State = class_state(S, O, N, St, C, [Rejection|R], [Gap|G])
    ;   Record.kind == stale
    ->  State = class_state(S, O, N, [Record|St], C, R, G)
    ;   freshness_disposition(Request, Record, stale)
    ->  update_record(Record,
                      [kind-stale,
                       authoritative-false,
                       detail-stale_freshness(Record.freshness)],
                      StaleRecord),
        Gap = stale_evidence(StaleRecord.id, Record.freshness),
        State = class_state(S, O, N, [StaleRecord|St], C, R, [Gap|G])
    ;   Record.integrity == suspicious
    ->  update_record(Record,
                      [kind-candidate,
                       authoritative-false,
                       detail-poisoning_suspicion],
                      CandidateRecord),
        Gap = poisoning_suspicion(CandidateRecord.id),
        State = class_state(S, O, N, St, [CandidateRecord|C], R, [Gap|G])
    ;   Record.trust_class == unresolved
    ->  update_record(Record,
                      [kind-candidate,
                       authoritative-false,
                       detail-unresolved_trust],
                      CandidateRecord),
        Gap = unresolved_trust(CandidateRecord.id),
        State = class_state(S, O, N, St, [CandidateRecord|C], R, [Gap|G])
    ;   Record.stance == oppose
    ->  finalize_record(Record, Admitted),
        State = class_state(S, [Admitted|O], N, St, C, R, G)
    ;   Record.stance == neutral
    ->  finalize_record(Record, Admitted),
        State = class_state(S, O, [Admitted|N], St, C, R, G)
    ;   finalize_record(Record, Admitted),
        State = class_state([Admitted|S], O, N, St, C, R, G)
    ).

record_source_allowed(Record, _Request) :-
    Record.source_class == project_kb,
    !.
record_source_allowed(Record, Request) :-
    memberchk(Record.source_class, Request.sources).

freshness_disposition(Request, Record, Disposition) :-
    (   Request.freshness == current
    ->  (   Record.freshness == current
        ->  Disposition = admit
        ;   Disposition = stale
        )
    ;   (   Record.freshness == current
        ->  Disposition = admit
        ;   Record.freshness == stale
        ->  Disposition = admit
        ;   Disposition = stale
        )
    ).

/* Conflicts ------------------------------------------------------------- */

resolve_conflict(_Project, _Request, S, [], S, [], [], false, []) :- !.
resolve_conflict(Project, Request, S, O, S2, O2,
                 ConflictGaps, true, Counterevidence) :-
    subject_from_request(Request, ConflictSubject),
    ConflictGroup = conflict(Project,
                             Request.requirement,
                             ConflictSubject),
    mark_conflict_records(S, ConflictGroup, S2),
    mark_conflict_records(O, ConflictGroup, O2),
    findall(Id, (member(Record, O2), get_dict(id, Record, Id)),
            Counterevidence),
    (   S == []
    ->  ConflictGaps = [opposition_without_support(ConflictGroup)]
    ;   ConflictGaps = [conflicting_evidence(ConflictGroup)]
    ).

mark_conflict_records([], _Group, []).
mark_conflict_records([Record|Records], Group, [Marked|MarkedRecords]) :-
    update_record(Record,
                  [kind-conflicting,
                   conflict_group-Group],
                  Marked),
    mark_conflict_records(Records, Group, MarkedRecords).

/* Corroboration and source-dependence collapse -------------------------- */

compute_corroboration(Request,
                      Policy,
                      Support,
                      ConflictStatus,
                      CorroboratedRecord,
                      Origins,
                      Weak,
                      Required,
                      Satisfied,
                      CorroborationGaps) :-
    findall(Origin,
            (   member(Record, Support),
                Origin = Record.dependence_component
            ),
            Origins0),
    sort(Origins0, Origins),
    (   member(Record, Support),
        Record.trust_class == weak
    ->  Weak = true
    ;   Weak = false
    ),
    corroboration_required(Request, Weak, Required),
    length(Origins, OriginCount),
    (   Support \== [],
        OriginCount >= Policy.min_independent_origins
    ->  Satisfied = true
    ;   Satisfied = false
    ),
    (   Required == true,
        Support \== [],
        Satisfied == false
    ->  Detail = retrieval_corroboration_gap{
                      required:Policy.min_independent_origins,
                      found:OriginCount,
                      origins:Origins,
                      weak_source:Weak,
                      independence_policy:collapse_by_dependence_component
                  },
        CorroborationGaps = [requires_corroboration(Detail)]
    ;   CorroborationGaps = []
    ),
    (   ConflictStatus == false,
        Support \== [],
        Satisfied == true
    ->  build_corroborated_record(Request,
                                  Support,
                                  Origins,
                                  CorroboratedRecord)
    ;   CorroboratedRecord = none
    ).

corroboration_required(Request, Weak, Required) :-
    (   Request.require_corroboration == true
    ->  Required = true
    ;   Weak == true
    ->  Required = true
    ;   memberchk(Request.profile, [contested, action_sensitive])
    ->  Required = true
    ;   Required = false
    ).

build_corroborated_record(Request, Support, Origins, Record) :-
    findall(Id, (member(Record, Support), get_dict(id, Record, Id)),
            SupportIds),
    findall(Source, (member(Record, Support), get_dict(source, Record, Source)),
            Sources),
    findall(Provenance,
            (member(Record, Support), get_dict(provenance, Record, Provenance)),
            Provenances),
    subject_from_request(Request, Subject),
    Claim = retrieval_corroborated_claim{
                subject:Subject,
                origins:Origins,
                supports:SupportIds
            },
    Provenance = retrieval_corroboration_provenance{
                     origins:Origins,
                     supports:SupportIds,
                     sources:Sources,
                     provenances:Provenances
                 },
    aggregate_freshness(Support, Freshness),
    aggregate_revision(Support, Revision),
    Id = corroborated(Subject, Origins, SupportIds),
    base_evidence(Id,
                  corroborated,
                  Subject,
                  Claim,
                  Request.requirement,
                  corroboration,
                  synthesis,
                  corroborated(Origins),
                  observed,
                  Freshness,
                  Record0),
    update_record(Record0,
                  [independent_origins-Origins,
                   corroborates-SupportIds,
                   snapshot_revision-Revision,
                   coherence-none,
                   provenance-Provenance,
                   observation-none,
                   file-Request.file,
                   path-none,
                   span-none,
                   stance-support,
                   role-evidence,
                   integrity-clean,
                   authoritative-true,
                   support_refs-[],
                   detail-independent_origins,
                   dependence_component-corroborated(Origins)],
                  Record).

aggregate_freshness(Support, Freshness) :-
    findall(Value,
            (member(Record, Support), get_dict(freshness, Record, Value)),
            FreshnessValues),
    (   FreshnessValues \== [],
        forall(member(Value, FreshnessValues), Value == current)
    ->  Freshness = current
    ;   member(stale, FreshnessValues)
    ->  Freshness = stale
    ;   Freshness = unknown
    ).

aggregate_revision(Support, Revision) :-
    findall(Rev,
            (   member(Record, Support),
                get_dict(snapshot_revision, Record, Rev),
                Rev \== none
            ),
            Revisions0),
    sort(Revisions0, Revisions),
    (   Revisions = [Single]
    ->  Revision = Single
    ;   Revision = none
    ).

/* Mandatory support dependencies ---------------------------------------- */

support_refs_status(Support, Opposition, Neutral, SupportDeps,
                    MissingFlag, ClosureGaps) :-
    findall(ObservationValue,
            (   (   member(Record, Support)
                ;   member(Record, Opposition)
                ;   member(Record, Neutral)
                ),
                nonvar(Record.observation),
                ObservationValue = Record.observation
            ),
            ObsValues0),
    sort(ObsValues0, ObsValues),
    append(Support, Opposition, CheckedRecords),
    support_refs_walk(CheckedRecords,
                      ObsValues,
                      [],
                      DepsRev,
                      [],
                      GapsRev,
                      MissingFlag),
    reverse(DepsRev, Deps0),
    sort_unique_terms(Deps0, SupportDeps),
    sort_unique_terms(GapsRev, ClosureGaps).

support_refs_walk([], _ObsValues, Deps, Deps, Gaps, Gaps, false).
support_refs_walk([Record|Records],
                  ObsValues,
                  DepsAcc,
                  Deps,
                  GapsAcc,
                  Gaps,
                  MissingFlag) :-
    Refs = Record.support_refs,
    (   Refs == []
    ->  DepsAcc1 = DepsAcc,
        GapsAcc1 = GapsAcc,
        Missing0 = false
    ;   findall(Ref,
                (   member(Ref, Refs),
                    \+ memberchk(Ref, ObsValues)
                ),
                Missing),
        Dep = retrieval_support_dependency{
                  evidence:Record.id,
                  refs:Refs,
                  missing:Missing
              },
        DepsAcc1 = [Dep|DepsAcc],
        findall(unsupported_evidence(Ref),
                member(Ref, Missing),
                MissingGaps),
        append(MissingGaps, GapsAcc, GapsAcc1),
        (   Missing \== []
        ->  Missing0 = true
        ;   Missing0 = false
        )
    ),
    support_refs_walk(Records,
                      ObsValues,
                      DepsAcc1,
                      Deps,
                      GapsAcc1,
                      Gaps,
                      Missing1),
    (   Missing0 == true
    ->  MissingFlag = true
    ;   MissingFlag = Missing1
    ).

/* Obligations (TAPS/OATH typed obligations) ----------------------------- */

build_obligations(Request,
                  Policy,
                  Support,
                  Opposition,
                  Stale,
                  SearchPerformed,
                  Origins,
                  Weak,
                  Required,
                  CorroboratedSatisfied,
                  Obligations) :-
    obligation_names(Request, Required, Names),
    findall(Name-Obligation,
            (   member(Name, Names),
                obligation_result(Name,
                                  Request,
                                  Policy,
                                  Support,
                                  Opposition,
                                  Stale,
                                  SearchPerformed,
                                  Origins,
                                  Weak,
                                  CorroboratedSatisfied,
                                  Status,
                                  Detail),
                Obligation = retrieval_obligation{
                                 obligation:Name,
                                 status:Status,
                                 detail:Detail
                             }
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Obligations).

obligation_names(Request, Required, Names) :-
    profile_obligations(Request.profile, ProfileNames),
    (   Required == true
    ->  Names0 = [seek_support, seek_independent_origin|ProfileNames]
    ;   Names0 = [seek_support|ProfileNames]
    ),
    sort(Names0, Names).

profile_obligations(standard, []) :- !.
profile_obligations(current, [seek_fresher_state]) :- !.
profile_obligations(verify,
                    [seek_refutation, seek_fresher_state]) :- !.
profile_obligations(contested,
                    [seek_refutation,
                     seek_exception_or_defeater,
                     seek_fresher_state,
                     seek_independent_origin]) :- !.
profile_obligations(action_sensitive,
                    [seek_refutation,
                     seek_exception_or_defeater,
                     seek_fresher_state,
                     seek_independent_origin,
                     seek_identity_counterexample]) :- !.
profile_obligations(_, []).

obligation_result(seek_support, _Request, _Policy, Support, _Opposition,
                  _Stale, _SearchPerformed, _Origins, _Weak,
                  _Satisfied, Status, Detail) :-
    !,
    length(Support, Count),
    (   Count > 0
    ->  Status = satisfied,
        Detail = support_count(Count)
    ;   Status = unsatisfied,
        Detail = no_support
    ).
obligation_result(seek_refutation, _Request, _Policy, _Support, Opposition,
                  _Stale, SearchPerformed, _Origins, _Weak,
                  _Satisfied, Status, Detail) :-
    !,
    length(Opposition, Count),
    (   Count > 0
    ->  Status = satisfied,
        Detail = opposition_count(Count)
    ;   SearchPerformed == true
    ->  Status = not_established,
        Detail = opposition_not_established
    ;   Status = open,
        Detail = not_sought
    ).
obligation_result(seek_exception_or_defeater, _Request, _Policy, _Support,
                  Opposition, _Stale, SearchPerformed, _Origins, _Weak,
                  _Satisfied, Status, Detail) :-
    !,
    findall(Role,
            (   member(Record, Opposition),
                memberchk(Record.role, [exception, defeater]),
                Role = Record.role
            ),
            Roles0),
    sort(Roles0, Roles),
    (   Roles \== []
    ->  Status = satisfied,
        Detail = opposition_roles(Roles)
    ;   SearchPerformed == true
    ->  Status = not_established,
        Detail = opposition_not_established
    ;   Status = open,
        Detail = not_sought
    ).
obligation_result(seek_fresher_state, Request, _Policy, Support, _Opposition,
                  Stale, _SearchPerformed, _Origins, _Weak,
                  _Satisfied, Status, Detail) :-
    !,
    (   Support \== [],
        support_fresh_enough(Request, Support)
    ->  Status = satisfied,
        Detail = support_current
    ;   Stale \== []
    ->  Status = unsatisfied,
        Detail = stale_evidence_present
    ;   Status = unsatisfied,
        Detail = no_current_support
    ).
obligation_result(seek_independent_origin, _Request, Policy, _Support,
                  _Opposition, _Stale, _SearchPerformed, Origins, Weak,
                  CorroboratedSatisfied, Status, Detail) :-
    !,
    length(Origins, Count),
    (   CorroboratedSatisfied == true
    ->  Status = satisfied,
        Detail = origins(Origins)
    ;   Status = unsatisfied,
        Detail = retrieval_corroboration_gap{
                     required:Policy.min_independent_origins,
                     found:Count,
                     origins:Origins,
                     weak_source:Weak,
                     independence_policy:collapse_by_dependence_component
                 }
    ).
obligation_result(seek_identity_counterexample, _Request, _Policy, _Support,
                  Opposition, _Stale, SearchPerformed, _Origins, _Weak,
                  _Satisfied, Status, Detail) :-
    !,
    (   member(Record, Opposition),
        Record.role == identity_counterexample
    ->  Status = satisfied,
        Detail = identity_counterexample_found
    ;   SearchPerformed == true
    ->  Status = not_established,
        Detail = opposition_not_established
    ;   Status = open,
        Detail = not_sought
    ).
obligation_result(Name, _Request, _Policy, _Support, _Opposition, _Stale,
                  _SearchPerformed, _Origins, _Weak, _Satisfied,
                  open, unknown_obligation(Name)).

support_fresh_enough(Request, Support) :-
    (   Request.freshness == current
    ->  forall(member(Record, Support), Record.freshness == current)
    ;   forall(member(Record, Support),
               memberchk(Record.freshness, [current, stale]))
    ).

blocking_obligation_gaps(_Request, [], _Obligations, _Required, [], false) :- !.
blocking_obligation_gaps(_Request,
                         _Support,
                         Obligations,
                         _Required,
                         BlockingGaps,
                         IsBlocked) :-
    findall(obligation_not_satisfied(Name, Status, Detail),
            (   member(Obligation, Obligations),
                get_dict(obligation, Obligation, Name),
                get_dict(status, Obligation, Status),
                get_dict(detail, Obligation, Detail),
                Status \== satisfied,
                Name \== seek_support
            ),
            Gaps0),
    sort_unique_terms(Gaps0, BlockingGaps),
    (   BlockingGaps == []
    ->  IsBlocked = false
    ;   IsBlocked = true
    ).

/* Status, gaps, coverage, integrity ------------------------------------ */

decide_base_status(true, _Support, _Stale, _Candidates, _Plan,
                   _BackendErrorGaps, _MissingSupportFlag, _Required,
                   _CorroboratedSatisfied, _BlockingGaps, conflicting) :- !.
decide_base_status(false, Support, _Stale, _Candidates, _Plan,
                   _BackendErrorGaps, MissingSupportFlag, Required,
                   CorroboratedSatisfied, BlockingGaps, Status) :-
    Support \== [],
    !,
    (   MissingSupportFlag == true
    ->  Status = incomplete
    ;   Required == true,
        CorroboratedSatisfied == false
    ->  Status = incomplete
    ;   BlockingGaps \== []
    ->  Status = incomplete
    ;   Status = satisfied
    ).
decide_base_status(false, [], Stale, _Candidates, _Plan,
                   _BackendErrorGaps, _MissingSupportFlag, _Required,
                   _CorroboratedSatisfied, _BlockingGaps, stale) :-
    Stale \== [],
    !.
decide_base_status(false, [], _Stale, _Candidates, _Plan,
                   BackendErrorGaps, _MissingSupportFlag, _Required,
                   _CorroboratedSatisfied, _BlockingGaps, incomplete) :-
    BackendErrorGaps \== [],
    !.
decide_base_status(false, [], _Stale, _Candidates, [], _BackendErrorGaps,
                   _MissingSupportFlag, _Required, _CorroboratedSatisfied,
                   _BlockingGaps, incomplete) :- !.
decide_base_status(false, [], _Stale, Candidates, _Plan, _BackendErrorGaps,
                   _MissingSupportFlag, _Required, _CorroboratedSatisfied,
                   _BlockingGaps, candidate_only) :-
    Candidates \== [],
    !.
decide_base_status(false, [], _Stale, _Candidates, _Plan, _BackendErrorGaps,
                   _MissingSupportFlag, _Required, _CorroboratedSatisfied,
                   _BlockingGaps, missing).

status_gaps(missing, _Support, _Stale, [no_evidence]) :- !.
status_gaps(candidate_only, _Support, _Stale,
            [candidate_only_no_authoritative_evidence]) :- !.
status_gaps(stale, _Support, _Stale, [stale_evidence_cannot_satisfy]) :- !.
status_gaps(_, _, _, []).

missing_record_for_status(Status,
                          Support,
                          Stale,
                          Request,
                          Project,
                          WorldCut,
                          Records) :-
    (   memberchk(Status, [missing, incomplete, candidate_only]),
        Support == [],
        Stale == []
    ->  missing_evidence_record(Request,
                                Project,
                                WorldCut,
                                Status,
                                Record),
        Records = [Record]
    ;   Records = []
    ).

corroborated_records(none, []) :- !.
corroborated_records(Record, [Record]).

missing_evidence_record(Request, Project, WorldCut, Detail, Record) :-
    subject_from_request(Request, Subject),
    Id = missing_evidence(Project, Request.requirement, Subject, Detail),
    Claim = retrieval_missing_claim{
                requirement:Request.requirement,
                subject:Subject,
                need:Request.need,
                detail:Detail
            },
    base_evidence(Id,
                  missing,
                  Subject,
                  Claim,
                  Request.requirement,
                  none,
                  none,
                  none,
                  none,
                  none,
                  Record0),
    update_record(Record0,
                  [snapshot_revision-WorldCut.snapshot_revision,
                   coherence-WorldCut.coherence,
                   provenance-none,
                   observation-none,
                   file-Request.file,
                   path-none,
                   span-none,
                   stance-neutral,
                   role-evidence,
                   integrity-clean,
                   authoritative-false,
                   support_refs-[],
                   conflict_group-none,
                   detail-Detail,
                   dependence_component-none],
                  Record).

compute_search_coverage(PKAnalysis,
                        Plan,
                        StepResults,
                        CoverageValues,
                        BackendErrorGaps,
                        SearchCoverage) :-
    (   PKAnalysis.satisfied == true,
        plan_routes(Plan, project_kb)
    ->  SearchCoverage = exhaustive_for_declared_fragment
    ;   StepResults == []
    ->  SearchCoverage = unknown
    ;   CoverageValues \== []
    ->  findall(Rank,
                (   member(Coverage, CoverageValues),
                    coverage_rank(Coverage, Rank)
                ),
                Ranks0),
        (   BackendErrorGaps \== []
        ->  Ranks = [1|Ranks0]
        ;   Ranks = Ranks0
        ),
        Ranks = [First|Rest],
        foldl(min_rank, Rest, First, MinRank),
        coverage_atom(MinRank, SearchCoverage)
    ;   SearchCoverage = unknown
    ).

plan_routes([], _) :- fail.
plan_routes([Step|Steps], Route) :-
    Step.route == Route,
    plan_routes(Steps, Route).

min_rank(Rank, Current, Min) :-
    Min is min(Rank, Current).

coverage_rank(exhaustive_for_declared_fragment, 4) :- !.
coverage_rank(bounded_structural, 3) :- !.
coverage_rank(heuristic, 2) :- !.
coverage_rank(partial_backend, 1) :- !.
coverage_rank(unknown, 0).

coverage_atom(4, exhaustive_for_declared_fragment) :- !.
coverage_atom(3, bounded_structural) :- !.
coverage_atom(2, heuristic) :- !.
coverage_atom(1, partial_backend) :- !.
coverage_atom(0, unknown).

compute_opposition_coverage(Opposition,
                            StepResults,
                            BackendErrorGaps,
                            SearchCoverage,
                            OppositionCoverage) :-
    (   Opposition \== []
    ->  OppositionCoverage = found
    ;   StepResults == []
    ->  OppositionCoverage = not_sought
    ;   BackendErrorGaps \== []
    ->  OppositionCoverage = searched_partial_none_found
    ;   SearchCoverage == exhaustive_for_declared_fragment
    ->  OppositionCoverage = searched_exhaustive_declared_fragment_none_found
    ;   memberchk(SearchCoverage, [bounded_structural, heuristic])
    ->  OppositionCoverage = searched_bounded_none_found
    ;   OppositionCoverage = searched_partial_none_found
    ).

support_closure_for(Status, MissingSupportFlag, BackendErrorGaps, Plan,
                    Closure) :-
    (   Status == stale
    ->  Closure = stale
    ;   MissingSupportFlag == true
    ->  Closure = partial
    ;   BackendErrorGaps \== []
    ->  Closure = resource_limited
    ;   Plan == []
    ->  Closure = partial
    ;   Closure = closed
    ).

build_selection_integrity(RawRecords,
                          Support,
                          Opposition,
                          Neutral,
                          Stale,
                          Candidates,
                          Rejected,
                          Integrity) :-
    length(RawRecords, RawCount),
    length(Support, SupportCount),
    length(Opposition, OppositionCount),
    length(Neutral, NeutralCount),
    length(Stale, StaleCount),
    length(Candidates, CandidateCount),
    length(Rejected, RejectedCount),
    AdmittedCount is SupportCount + OppositionCount + NeutralCount
                    + StaleCount + CandidateCount,
    (   RawCount =:= 0
    ->  HardAdmission = empty
    ;   RejectedCount =:= 0
    ->  HardAdmission = admitted
    ;   AdmittedCount =:= 0
    ->  HardAdmission = rejected
    ;   HardAdmission = partial
    ),
    Integrity = retrieval_selection_integrity{
                    hard_admission:HardAdmission,
                    raw_count:RawCount,
                    admitted_count:AdmittedCount,
                    support_count:SupportCount,
                    opposition_count:OppositionCount,
                    neutral_count:NeutralCount,
                    stale_count:StaleCount,
                    candidate_count:CandidateCount,
                    rejected_count:RejectedCount,
                    rejected:Rejected,
                    ranking_is_warrant:false,
                    fusion_is_warrant:false,
                    backend_disagreement_preserved:true,
                    hard_admission_before_ranking:true
                }.

/* Final answer projection ----------------------------------------------- */

finalize_answer(_Binding,
                Request,
                Selected,
                Plan,
                Explanation,
                PKAnalysis,
                WorldCut,
                _Policy,
                Fingerprint,
                BaseEval,
                FinalStatus,
                FinalEvidence,
                FinalGaps,
                ExpansionTrace,
                AttemptInfo,
                Reason,
                Answer) :-
    findall(Feature,
            (   member(Record, FinalEvidence),
                Feature = Record.rank_features
            ),
            RankFeatures),
    TieBreak = lexicographic([source_class,
                              source,
                              origin,
                              dependence_component,
                              observation,
                              id]),
    request_seeds(Request, Seeds),
    plan_strategies(Plan, StrategyAtoms),
    Integrity = BaseEval.selection_integrity,
    Receipt = retrieval_receipt{
                  world_model_cut:WorldCut,
                  seeds:Seeds,
                  discovery_strategy:StrategyAtoms,
                  hard_admission:Integrity.hard_admission,
                  hard_admission_result:Integrity,
                  mandatory_support_dependencies:BaseEval.support_dependencies,
                  counterevidence:BaseEval.counterevidence,
                  support_closure:BaseEval.support_closure,
                  search_coverage:BaseEval.search_coverage,
                  opposition_coverage:BaseEval.opposition_coverage,
                  selection_integrity:Integrity,
                  unresolved_frontier:FinalGaps,
                  rank_features:RankFeatures,
                  tie_break:TieBreak,
                  fingerprint:Fingerprint
              },
    AnswerRaw = retrieval_answer{
                    request:Request,
                    status:FinalStatus,
                    selected_strategy:Selected,
                    strategy_plan:Plan,
                    evidence:FinalEvidence,
                    gaps:FinalGaps,
                    obligations:BaseEval.obligations,
                    explanation:Explanation,
                    project_kb_consultation:PKAnalysis.consultation,
                    world_model_cut:WorldCut,
                    plan_fingerprint:Fingerprint,
                    support_closure:BaseEval.support_closure,
                    search_coverage:BaseEval.search_coverage,
                    opposition_coverage:BaseEval.opposition_coverage,
                    receipt:Receipt,
                    rank_features:RankFeatures,
                    tie_break:TieBreak,
                    attempt:AttemptInfo,
                    expansion_trace:ExpansionTrace,
                    no_progress:AttemptInfo.no_progress,
                    reason:Reason
                },
    closed_data_normalize(AnswerRaw, Answer).

request_seeds(Request, Seeds) :-
    Seed0 = retrieval_seed{kind:text, value:Request.need},
    (   Request.symbol \== none
    ->  Seed1 = [Seed0,
                 retrieval_seed{kind:symbol, value:Request.symbol}]
    ;   Seed1 = [Seed0]
    ),
    (   Request.file \== none
    ->  append(Seed1,
               [retrieval_seed{kind:file, value:Request.file}],
               Seeds)
    ;   Seeds = Seed1
    ).

/* -------------------------------------------------------------------------
 * Shared helpers
 * ---------------------------------------------------------------------- */

sort_unique_terms(List, Sorted) :-
    sort(List, Sorted).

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
