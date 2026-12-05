:- begin_tests(rlm_rig_expert).

:- use_module('../prolog/rlm_rig_expert').
:- use_module('../prolog/rlm_expert').

cleanup_registry(Registry) :-
    catch(expert_registry_destroy(Registry), _, true).

test(contracts_are_provider_free) :-
    rig_expert_contracts(Contracts),
    length(Contracts, Count),
    Count =:= 3,
    forall(member(Contract, Contracts),
           ( get_dict(effects, Contract, []),
             get_dict(requires, Contract, []) )).

create_registry(expert_registry(Id)) :-
    rlm_expert:expert_registry_create(expert_registry_options{},
                                      expert_registry(Id)).

test(register_experts_creates_registry) :-
    create_registry(Registry),
    rig_register_experts(Registry, Outcome),
    Outcome = ok(Ids),
    assertion(Ids == [bot_claim_analyst, psyop_plan_planner, thread_focus]),
    cleanup_registry(Registry).

test(experts_project_into_read_tools) :-
    create_registry(Registry),
    rig_register_experts(Registry, Registered),
    Registered = ok(_),
    rlm_tool:tool_registry_create(Tools),
    rig_project_experts(Tools, Registry, Projected),
    Projected = ok(projected),
    rlm_tool:tool_lookup(Tools, expert_bot_claim_analyst, Lookup),
    Lookup = ok(Schema),
    assertion(Schema.effect == read),
    rlm_tool:tool_registry_destroy(Tools),
    cleanup_registry(Registry).

test(bot_claim_finds_claims) :-
    rig_analysis_bot_claim('you are a bot, 1 day old acct, alt account',
                           Analysis),
    assertion(Analysis.count >= 2),
    assertion(Analysis.verdict == claim_present).

test(bot_claim_reports_absent) :-
    rig_analysis_bot_claim('just a normal comment about nurses', Analysis),
    assertion(Analysis.verdict == no_claim).

test(psyop_plan_scores_markers) :-
    rig_analysis_psyop_plan(_{novelty:yes, timing:slow, pacing:random,
                             verification:outsider, focus:top1},
                            Analysis),
    assertion(Analysis.score >= 4),
    assertion(Analysis.missing \== []).

test(thread_focus_returns_top_percentile) :-
    rig_analysis_thread_focus([rig_author{user:a, score:1, comments:0},
                               rig_author{user:b, score:50, comments:1},
                               rig_author{user:c, score:2, comments:0}],
                              0.34, Analysis),
    findall(U, (member(R, Analysis.ranked),
                get_dict(user, R, U),
                get_dict(focus, R, reply)), Focus),
    assertion(Focus == [b,c]).

:- end_tests(rlm_rig_expert).
