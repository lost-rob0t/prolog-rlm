:- module(rlm_rig_expert,
          [ rlm_rig_expert_ready/0,
            rig_expert_contracts/1,
            rig_register_experts/2,
            rig_project_experts/3,
            rig_analysis_bot_claim/2,
            rig_analysis_psyop_plan/2,
            rig_analysis_thread_focus/3
          ]).

/** <module> Provider-free rig experts for pairing in psyop work

Three pure experts, all read-only (no effects, no provider calls, no shell):

  bot_claim_analyst   finds "you are a bot" style claims in thread text
  psyop_plan_planner  checks a plan against explicit doctrine markers
  thread_focus        ranks thread authors and reports the reply focus set

Handlers are trusted code-owned callables with the canonical expert shape
`Handler(Goal, Context, succeeded(Result, Evidence))`. They are registered into
an `rlm_expert` registry and can be projected into the ordinary tool registry
with `rlm_expert_tool`. Consumers are external; these are definitions only.
*/

:- use_module(library(lists), [member/2, memberchk/2]).
:- use_module(library(apply), [exclude/3]).
:- use_module(rlm_expert).
:- use_module(rlm_expert_tool).
:- use_module(rlm_rig_psyop).

rlm_rig_expert_ready.

rig_expert_contracts(Contracts) :-
    findall(Contract,
            rig_expert_contract(Contract),
            Contracts).

rig_expert_contract(expert_contract{
        id:bot_claim_analyst,
        version:1,
        accepts:[rig_analysis_bot_claim/2],
        produces:bot_claim_analysis,
        specialties:[psyop, verification],
        priority:10,
        requires:[],
        observations:[],
        effects:[],
        fallback:none,
        child_policy:never,
        limits:expert_limits{},
        handler:rlm_rig_expert:bot_claim_handler
    }).
rig_expert_contract(expert_contract{
        id:psyop_plan_planner,
        version:1,
        accepts:[rig_analysis_psyop_plan/2],
        produces:psyop_plan_analysis,
        specialties:[psyop, planning],
        priority:5,
        requires:[],
        observations:[],
        effects:[],
        fallback:none,
        child_policy:never,
        limits:expert_limits{},
        handler:rlm_rig_expert:psyop_plan_handler
    }).
rig_expert_contract(expert_contract{
        id:thread_focus,
        version:1,
        accepts:[rig_analysis_thread_focus/3],
        produces:thread_focus_analysis,
        specialties:[psyop, ranking],
        priority:5,
        requires:[],
        observations:[],
        effects:[],
        fallback:none,
        child_policy:never,
        limits:expert_limits{},
        handler:rlm_rig_expert:thread_focus_handler
    }).

%!  rig_register_experts(+Registry, -Outcome) is det.
%
%   Outcome is `ok(Ids)` in registry order or the first registration error.
rig_register_experts(Registry, Outcome) :-
    rig_expert_contracts(Contracts),
    (   catch(expert_registry_generation(Registry, _), _, fail)
    ->  register_contracts(Contracts, Registry, Outcome)
    ;   Outcome = error(rig_expert_error{reason:unknown_registry,
                                         registry:Registry})
    ).

register_contracts([], _, ok([])) :- !.
register_contracts([Contract|Rest], Registry, Outcome) :-
    expert_register(Registry, Contract, Registered),
    (   Registered = ok(_)
    ->  register_contracts(Rest, Registry, Tail),
        ( Tail = ok(Ids) -> Outcome = ok([Contract.id|Ids]) ; Outcome = Tail )
    ;   Outcome = Registered
    ).

%!  rig_project_experts(+Tools, +Experts, -Outcome) is det.
%
%   Projects every registered rig expert as a read tool named `expert_<id>`.
rig_project_experts(Tools, Experts, Outcome) :-
    rig_expert_contracts(Contracts),
    project_contracts(Contracts, Tools, Experts, Results),
    (   forall(member(Result, Results), ok_result(Result))
    ->  Outcome = ok(projected)
    ;   Outcome = error(rig_expert_error{reason:projection_failed,
                                         outcomes:Results})
    ).

ok_result(ok(_)).

project_contracts([], _, _, []).
project_contracts([Contract|Rest], Tools, Experts, [Outcome|Outcomes]) :-
    format(atom(Name), "expert_~w", [Contract.id]),
    Contract.accepts = [Goal|_],
    Projection = _{name:Name,
                   goal:Goal,
                   description:"Read-only rig expert",
                   limits:_{time_limit:2.0,
                            max_output_bytes:16384,
                            inferences:50000}},
    expert_tool_register(Tools, Experts, Contract.id, Projection, Outcome),
    project_contracts(Rest, Tools, Experts, Outcomes).

/* Handlers ------------------------------------------------------------ */

bot_claim_handler(Goal, _, succeeded(Analysis, Evidence)) :-
    Goal = rig_analysis_bot_claim(Text, Analysis),
    rig_analysis_bot_claim_text(Text, Analysis),
    Analysis.count > 0,
    Evidence = [claims_found(Analysis.count)].
bot_claim_handler(Goal, _, failed(no_claim, [])) :-
    Goal = rig_analysis_bot_claim(Text, _),
    rig_analysis_bot_claim_text(Text, Analysis),
    Analysis.count =:= 0.

psyop_plan_handler(Goal, _, succeeded(Analysis, Evidence)) :-
    Goal = rig_analysis_psyop_plan(Plan, Analysis),
    rig_analysis_psyop_plan_text(Plan, Analysis),
    Evidence = [markers_scored(Analysis.score)].

thread_focus_handler(Goal, _, succeeded(Analysis, Evidence)) :-
    Goal = rig_analysis_thread_focus(Authors, Percentile, Analysis),
    rig_analysis_thread_focus(Authors, Percentile, Analysis),
    Evidence = [focus_count(length(Analysis.focus))].

%!  rig_analysis_bot_claim(+Text, -Analysis) is det.
rig_analysis_bot_claim(Text, Analysis) :-
    rig_analysis_bot_claim_text(Text, Analysis).

rig_analysis_bot_claim_text(Text, Analysis) :-
    lower_text(Text, Lower),
    findall(Phrase,
            ( member(Phrase, ['you are a bot', 'youre a bot', 'is a bot',
                              'alt account', 'day old acct', 'karma farm',
                              'bot account']),
              sub_atom(Lower, _, _, _, Phrase)
            ),
            Hits),
    sort(Hits, Unique),
    length(Unique, Count),
    ( Count > 0 -> Verdict = claim_present ; Verdict = no_claim ),
    Analysis = bot_claim_analysis{claims:Unique,
                                  count:Count,
                                  verdict:Verdict}.

%!  rig_analysis_psyop_plan(+Plan, -Analysis) is det.
rig_analysis_psyop_plan(Plan, Analysis) :-
    format(string(String), "~q", [Plan]),
    string_lower(String, LowerString),
    atom_string(LowerText, LowerString),
    rig_analysis_psyop_plan_text(LowerText, Analysis).

rig_analysis_psyop_plan_text(Text, Analysis) :-
    lower_text(Text, Lower),
    Doctrine = [novelty, timing, identity, focus, pacing,
                verification, non_sticky, evidence],
    include(contains_word(Lower), Doctrine, Present),
    exclude(contains_word(Lower), Doctrine, Missing),
    length(Present, Score),
    Analysis = psyop_plan_analysis{markers:Present,
                                   missing:Missing,
                                   score:Score}.

%!  rig_analysis_thread_focus(+Authors, +Percentile, -Analysis) is det.
rig_analysis_thread_focus(Authors, Percentile, Analysis) :-
    must_be(list, Authors),
    rig_psyop_rank(Authors, Percentile, Ranked),
    findall(User,
            ( member(Entry, Ranked),
              get_dict(user, Entry, User),
              get_dict(focus, Entry, reply)
            ),
            Focus),
    Analysis = thread_focus_analysis{ranked:Ranked,
                                     focus:Focus,
                                     percentile:Percentile}.

contains_word(Text, Word) :-
    atomic_list_concat([Word], Atom),
    sub_atom(Text, _, _, _, Atom).

lower_text(Text, Lower) :-
    (   is_dict(Text)
    ->  format(string(String), "~q", [Text])
    ;   is_list(Text)
    ->  atomic_list_concat(Text, String0),
        text_string(String0, String)
    ;   text_string(Text, String)
    ),
    string_lower(String, LowerString),
    atom_string(Lower, LowerString).

text_string(Value, String) :-
    ( string(Value) -> String = Value ; atom_string(String, Value) ).
