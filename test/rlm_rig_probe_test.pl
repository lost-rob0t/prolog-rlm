:- begin_tests(rlm_rig_probe).

:- use_module('../prolog/rlm_rig_probe').
:- use_module('../prolog/rlm_rig_outcome').
:- use_module('../prolog/rlm_rig_http').

:- dynamic probe_body/2.

% Deterministic renderer: URL -> body. Missing URL is a transport failure.
probe_transport(URL, _Options, Rendered) :-
    (   probe_body(URL, Body)
    ->  Rendered = rendered{url:URL, status:200, body:Body}
    ;   Rendered = failed{url:URL, status:0}
    ).

body(URL, Rendered) :-
    probe_body(URL, Body),
    Rendered = rendered{url:URL, status:200, body:Body}.

with_probe_transport(Goal) :-
    retractall(rlm_rig_http:rig_render_transport(render, _)),
    assertz(rlm_rig_http:rig_render_transport(render,
                                             plunit_rlm_rig_probe:probe_transport)),
    call(Goal),
    retractall(rlm_rig_http:rig_render_transport(render, _)),
    assertz(rlm_rig_http:rig_render_transport(render,
                                             rlm_rig_http:render_fetch)).

clean_probe :-
    retractall(probe_body(_, _)).

action(Url, Marker, Action) :-
    Action = rig_action{id:probe_a, kind:comment, target:Url,
                        identity:non_sticky,
                        marker:Marker,
                        payload:_{marker:Marker}}.

test(account_alive_when_profile_renders_without_banner) :-
    with_probe_transport(
        ( clean_probe,
          assertz(probe_body('https://www.reddit.com/user/tmp123/',
                             '<title>tmp123</title><p>karma 12</p>')),
          rig_probe_account(tmp123, _{}, Probe),
          get_dict(verdict, Probe, Verdict),
          assertion(Verdict == alive)
        )).

test(account_banned_when_banner_present) :-
    with_probe_transport(
        ( clean_probe,
          assertz(probe_body('https://www.reddit.com/user/tmp123/',
                             '<p>This account has been banned</p>')),
          rig_probe_account(tmp123, _{}, Probe),
          get_dict(verdict, Probe, Verdict),
          assertion(Verdict == banned)
        )).

test(account_inconclusive_without_surface) :-
    with_probe_transport(
        ( clean_probe,
          rig_probe_account(ghost_user, _{}, Probe),
          get_dict(verdict, Probe, Verdict),
          assertion(Verdict == inconclusive)
        )).

test(thread_landed_when_marker_visible) :-
    with_probe_transport(
        ( clean_probe,
          action('https://www.reddit.com/r/antiai/comments/a1/', 'below 300k', A),
          assertz(probe_body('https://www.reddit.com/r/antiai/comments/a1/',
                             '<shreddit-comment>below 300k</shreddit-comment>')),
          rig_probe_thread(non_sticky, A, _{}, Verification),
          get_dict(verdict, Verification, Verdict),
          assertion(Verdict == landed)
        )).

test(thread_held_when_marker_absent) :-
    with_probe_transport(
        ( clean_probe,
          action('https://www.reddit.com/r/antiai/comments/a1/', 'my text', A),
          assertz(probe_body('https://www.reddit.com/r/antiai/comments/a1/',
                             '<shreddit-comment>someone else</shreddit-comment>')),
          rig_probe_thread(non_sticky, A, _{}, Verification),
          get_dict(verdict, Verification, Verdict),
          assertion(Verdict == held)
        )).

test(assert_action_combines_alive_and_landed) :-
    with_probe_transport(
        ( clean_probe,
          action('https://www.reddit.com/r/antiai/comments/a1/', 'marker x', A),
          assertz(probe_body('https://www.reddit.com/user/tmp123/', '<p>hi</p>')),
          assertz(probe_body('https://www.reddit.com/r/antiai/comments/a1/',
                             '<p>marker x</p>')),
          rig_assert_action(tmp123, A, _{}, ok(Assertion)),
          rig_public_verdict(ok(Assertion), Summary),
          assertion(Summary == confirmed)
        )).

test(assert_action_reports_banned_without_landed_probe) :-
    with_probe_transport(
        ( clean_probe,
          action('https://www.reddit.com/r/antiai/comments/a1/', 'marker', A),
          assertz(probe_body('https://www.reddit.com/user/tmp123/',
                             '<p>user is banned</p>')),
          rig_assert_action(tmp123, A, _{}, ok(Assertion)),
          rig_public_verdict(ok(Assertion), Summary),
          assertion(Summary == account_banned)
        )).

test(assert_action_refuses_sticky_identity_by_default) :-
    with_probe_transport(
        ( clean_probe,
          action('https://www.reddit.com/r/antiai/comments/a1/', 'm', A),
          rig_assert_action(tmp123, A, _{observer:sticky(own_session)},
                            Outcome),
          Outcome = error(Error),
          get_dict(reason, Error, sticky_identity)
        )).

test(assert_action_accepts_sticky_with_explicit_opt_in) :-
    with_probe_transport(
        ( clean_probe,
          action('https://www.reddit.com/r/antiai/comments/a1/', 'm', A),
          assertz(probe_body('https://www.reddit.com/user/own_session/', '<p>ok</p>')),
          assertz(probe_body('https://www.reddit.com/r/antiai/comments/a1/',
                             '<p>m</p>')),
          rig_assert_action(tmp123, A,
                            _{observer:sticky(own_session),
                              allow_sticky:true},
                            ok(Assertion)),
          rig_public_verdict(ok(Assertion), Summary),
          assertion(Summary == confirmed)
        )).

test(transport_failure_is_inconclusive_not_held) :-
    with_probe_transport(
        ( clean_probe,
          action('https://www.reddit.com/r/antiai/comments/missing/', 'm', A),
          rig_probe_thread(non_sticky, A, _{}, Verification),
          get_dict(verdict, Verification, Verdict),
          assertion(Verdict == inconclusive)
        )).

:- end_tests(rlm_rig_probe).
