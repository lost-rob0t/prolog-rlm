:- begin_tests(rlm_rig).

:- use_module('../prolog/rlm_rig').
:- use_module('../prolog/rlm_rig_outcome').
:- use_module('../prolog/rlm_rig_psyop').
:- use_module('../prolog/rlm_rig_http').
:- use_module('../prolog/rlm_rig_render_text').
:- use_module('../prolog/rlm_rig_context_hook').

policy(rig_policy{target_window:window(120, 2),
                  identity_window:window(60, 2),
                  gap:gap(0, 0),
                  seed:dst}).

/* Gaps ---------------------------------------------------------------- */

test(gap_is_deterministic_and_bounded) :-
    rig_gap(dst, 0, 120, 3600, G1),
    rig_gap(dst, 0, 120, 3600, G2),
    assertion(G1 =:= G2),
    assertion(G1 >= 120),
    assertion(G1 =< 3600),
    rig_gap(other, 0, 120, 3600, G3),
    assertion(G3 >= 120),
    assertion(G3 =< 3600).

test(gap_rejects_empty_range) :-
    \+ rig_gap(dst, 0, 10, 5, _).

/* Planning ------------------------------------------------------------ */

test(plan_requires_actions) :-
    policy(P),
    rig_plan_actions([], P, Outcome),
    assertion(Outcome \= ok(_)).

test(plan_assigns_monotone_ready_times) :-
    policy(P),
    put_dict(gap, P, gap(120, 300), P2),
    Actions = [rig_action{id:a, kind:vote, target:t1, identity:non_sticky,
                         payload:none},
               rig_action{id:b, kind:vote, target:t2, identity:non_sticky,
                         payload:none}],
    rig_plan_actions(Actions, P2, ok(Plan)),
    Plan = Plan,
    get_dict(steps, Plan, Steps),
    Steps = [step(0, R0, _), step(1, R1, _)],
    Gap is R1 - R0,
    assertion(Gap >= 120),
    assertion(Gap =< 300).

/* Scheduling ---------------------------------------------------------- */

test(schedule_admits_first_step_with_clean_history) :-
    policy(P),
    Actions = [rig_action{id:a, kind:vote, target:t1, identity:non_sticky,
                          payload:none}],
    rig_plan_actions(Actions, P, ok(Plan)),
    rig_schedule_next(Plan, 0, [], Outcome),
    assertion(Outcome = step(step(0, 0, _), admitted_by(_))).

test(schedule_enforces_target_window) :-
    policy(P),
    Actions = [rig_action{id:a, kind:vote, target:t1, identity:non_sticky,
                          payload:none}],
    rig_plan_actions(Actions, P, ok(Plan)),
    D1 = rig_dispatch{action:x, target:t1, identity:non_sticky, at: 0},
    D2 = rig_dispatch{action:y, target:t1, identity:non_sticky, at: 0},
    rig_schedule_next(Plan, 0, [D1, D2], Outcome),
    assertion(Outcome = step(step(0, 0, _), deferred_until(_))).

test(schedule_enforces_identity_window) :-
    policy(P),
    Actions = [rig_action{id:a, kind:vote, target:t9, identity:non_sticky,
                          payload:none}],
    rig_plan_actions(Actions, P, ok(Plan)),
    D1 = rig_dispatch{action:x, target:other1, identity:non_sticky, at: -5},
    D2 = rig_dispatch{action:y, target:other2, identity:non_sticky, at: -30},
    rig_schedule_next(Plan, 0, [D1, D2], Outcome),
    assertion(Outcome = step(_, deferred_until(_))).

test(schedule_reports_deferred_when_not_ready) :-
    policy(P),
    put_dict(gap, P, gap(500, 600), P2),
    Actions = [rig_action{id:a, kind:vote, target:t1, identity:non_sticky,
                         payload:none},
               rig_action{id:b, kind:vote, target:t2, identity:non_sticky,
                         payload:none}],
    rig_plan_actions(Actions, P2, ok(Plan)),
    get_dict(steps, Plan, [First, Second]),
    First = step(0, FirstReady, _),
    Second = step(1, SecondReady, _),
    Now is FirstReady - 1,
    rig_schedule_next(Plan, Now, [], Outcome),
    Outcome = step(_, deferred_until(Until)),
    assertion(Until =:= FirstReady),
    assertion(SecondReady >= FirstReady + 500).

test(schedule_window_reopens_after_seconds) :-
    policy(P),
    Actions = [rig_action{id:a, kind:vote, target:t1, identity:non_sticky,
                         payload:none}],
    rig_plan_actions(Actions, P, ok(Plan)),
    D = rig_dispatch{action:x, target:t1, identity:sticky(one), at:0},
    E = rig_dispatch{action:y, target:t1, identity:sticky(two), at:0},
    F = rig_dispatch{action:z, target:t2, identity:sticky(three), at:0},
    rig_schedule_next(Plan, 121, [D, E, F], Outcome),
    assertion(Outcome = step(_, admitted_by(_))).

test(schedule_rejects_duplicate_action_ids) :-
    policy(P),
    A = rig_action{id:a, kind:vote, target:t1, identity:non_sticky,
                   payload:none},
    rig_plan_actions([A, A], P, Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, duplicate_action_id).

test(schedule_rejects_invalid_identity) :-
    policy(P),
    A = rig_action{id:a, kind:vote, target:t1, identity:totally_sticky,
                   payload:none},
    rig_plan_actions([A], P, Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, Reason),
    assertion(Reason == invalid_action).

/* Transitions --------------------------------------------------------- */

test(legal_transitions) :-
    A = rig_action{id:a, kind:comment, target:t1, identity:non_sticky,
                   payload:none},
    rig_transition(draft, A, scheduled, ok(scheduled)),
    rig_transition(scheduled, A, dispatched, ok(dispatched)),
    rig_transition(dispatched, A, observed, ok(observed)),
    rig_transition(observed, A, verified, ok(verified)),
    rig_transition(verified, A, done, ok(done)).

test(illegal_transition_is_refused) :-
    A = rig_action{id:a, kind:vote, target:t1, identity:non_sticky,
                   payload:none},
    rig_transition(draft, A, verified, Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, illegal_edge).

test(retry_verification_requires_non_sticky_identity) :-
    Sticky = rig_action{id:a, kind:comment, target:t1,
                        identity:sticky(same), payload:_{verify:yes}},
    rig_transition(held, Sticky, retry, Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, sticky_identity_for_verification),
    Fresh = rig_action{id:b, kind:comment, target:t1, identity:non_sticky,
                       payload:_{verify:yes}},
    rig_transition(held, Fresh, retry, ok(retry(new_identity))).

/* Verdicts ------------------------------------------------------------ */

page(Status, Body, Page) :-
    Page = rendered{url:"https://www.reddit.com/x", status:Status, body:Body}.

test(landed_when_marker_present) :-
    page(200, 'hello <p>below 300k</p>', P1),
    rig_observe(P1, 'below 300k', _{}, Obs),
    rig_judge(Obs, landed, _).

test(banned_when_banner_present) :-
    page(200, 'This account has been banned', P1),
    rig_observe(P1, 'anything', _{}, Obs),
    rig_judge(Obs, banned, Evidence),
    assertion(Evidence.banner == 'This account has been banned').

test(held_when_page_renders_without_marker) :-
    page(200, 'other comments only', P1),
    rig_observe(P1, 'my comment', _{}, Obs),
    rig_judge(Obs, held, _).

test(inconclusive_when_status_bad) :-
    Failed = failed{url:"https://www.reddit.com/x", status:0},
    rig_observe(Failed, 'x', _{}, Obs),
    rig_judge(Obs, inconclusive, _).

test(verify_action_binds_verdict_and_evidence) :-
    A = rig_action{id:a, kind:comment, target:t1, identity:non_sticky,
                   payload:_{verify:yes}},
    page(200, 'my comment here', P1),
    rig_observe(P1, 'my comment', _{}, Obs),
    rig_verify_action(A, Obs, _{observer:outsider}, ok(V)),
    assertion(V.verdict == landed),
    assertion(V.action == a),
    assertion(V.evidence.marker == 'my comment'),
    assertion(V.evidence.observer == outsider).

test(verification_identity_accepts_non_sticky) :-
    rig_verification_identity_ok(non_sticky),
    rig_verification_identity_ok(sticky(temp)).

/* Psyop ranking -------------------------------------------------------- */

authors([rig_author{user:a, score:10, comments:1},
         rig_author{user:b, score:5, comments:0},
         rig_author{user:c, score:100, comments:0},
         rig_author{user:d, score:1, comments:0},
         rig_author{user:e, score:1, comments:0}]).

test(psyop_rank_orders_by_engagement) :-
    authors(Authors),
    rig_psyop_rank(Authors, 1.0, Ranked),
    findall(U, (member(R, Ranked), get_dict(user, R, U)), Users),
    assertion(Users == [c, a, b, d, e]).

test(psyop_top_keeps_one_at_one_percent) :-
    authors(Authors),
    rig_psyop_top(Authors, 0.01, [c]).

test(psyop_target_gates_on_rank) :-
    authors(Authors),
    rig_psyop_rank(Authors, 0.01, Ranked),
    rig_psyop_target(on, c, Ranked, reply(c)),
    rig_psyop_target(on, a, Ranked, skip(a, outside_target_percentile)),
    rig_psyop_target(off, a, Ranked, reply(a)).

test(psyop_rank_rejects_bad_percentile) :-
    authors(Authors),
    \+ catch(rig_psyop_rank(Authors, 0, _), _, fail).

/* Render validation ---------------------------------------------------- */

test(render_accepts_allowlisted_https) :-
    render_validate("https://www.reddit.com/r/antiai/comments/1ycci02/",
                    ok(authority('www.reddit.com', none))).

test(render_accepts_reddit_subdomain) :-
    render_validate("https://old.reddit.com/r/x", ok(_)).

test(render_accepts_local_renderer) :-
    render_validate("http://127.0.0.1:8766/render?url=x", ok(authority('127.0.0.1', 8766))).

test(render_rejects_other_hosts) :-
    render_validate("https://evil.example/r/x", Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, host_not_allowlisted).

test(render_rejects_bad_scheme) :-
    render_validate("ftp://www.reddit.com/x", Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, invalid_url).

/* Visible text --------------------------------------------------------- */

test(strip_html_drops_scripts_and_tags) :-
    rig_strip_html('<div>hello</div><script>var x = "you are a bot";</script><p>world&nbsp;again</p>',
                   Text),
    assertion(Text == 'hello world again').

test(strip_html_decodes_entities) :-
    rig_strip_html('a &amp; b &lt;c&gt;', Text),
    assertion(Text == 'a & b <c>').

/* Context hook --------------------------------------------------------- */

candidates([context_candidate{id:c1, text:'reddit vote pacing', kind:note},
            context_candidate{id:c2, text:'unrelated text', kind:note},
            context_candidate{id:c3, text:'pacing and reddit', kind:note}]).

test(context_hook_returns_matching_hits) :-
    candidates(C),
    rig_context_hook('reddit pacing', 1000, C, Outcome),
    rig_context_hits(Outcome, Hits),
    findall(Id, (member(H, Hits), get_dict(id, H, Id)), Ids),
    assertion(Ids == [c1, c3]).

test(context_hook_respects_budget) :-
    candidates(C),
    rig_context_hook('reddit', 10, C, Outcome),
    Outcome = ok(O),
    assertion(O.bytes =< 10),
    assertion(O.hits == []).

test(context_hook_rejects_blank_query) :-
    candidates(C),
    rig_context_hook('', 10, C, Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, invalid_hook_request).

test(context_hook_rejects_bad_candidate) :-
    rig_context_hook('x', 10, [not_a_dict], Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, invalid_candidate).

:- end_tests(rlm_rig).
