:- module(rlm_rig_probe,
          [ rlm_rig_probe_ready/0,
            rig_probe_render/3,
            rig_probe_account/3,
            rig_probe_thread/4,
            rig_assert_action/4,
            rig_public_verdict/2
          ]).

/** <module> Public verification probes: "is the account alive" and "did it land"

Two questions a runner must answer from an outsider surface, never from the
client that performed the action:

1. is this account still allowed to post (no banned/suspended banner), and
2. is my comment or post actually visible on the page.

Both probes render through the trusted `rlm_rig_http:rig_render_transport/2`
hook, which may be swapped for a local rig renderer. Nothing here opens a
socket directly, sleeps, or retries: a failed surface yields `inconclusive`,
which is the honest answer and stays distinct from `held`.

Verification is expected to run on **non-sticky** observer sessions. A sticky
observer is accepted only with `allow_sticky(true)` and is then reported as
degraded evidence, so an action's own session cannot silently vouch for it.
*/

:- use_module(library(lists), [member/2, memberchk/2]).
:- use_module(rlm_rig_outcome).
:- use_module(rlm_rig_http).

rlm_rig_probe_ready.

%!  rig_probe_render(+URL, +Options, -Outcome) is det.
%
%   Renders URL through the trusted transport. A transport exception becomes
%   `failed{url, status:0}` so a caller never sees a half-built observation.
rig_probe_render(URL, Options, Outcome) :-
    (   atom(URL),
        rig_render_transport(render, Transport),
        callable(Transport)
    ->  catch(call(Transport, URL, Options, Rendered),
              _,
              Rendered = failed{url:URL, status:0}),
        (   is_dict(Rendered)
        ->  Outcome = Rendered
        ;   Outcome = failed{url:URL, status:0}
        )
    ;   Outcome = failed{url:URL, status:0}
    ).

%!  rig_probe_account(+User, +Options, -Probe) is det.
%
%   Probe is `account_probe{user, url, verdict, evidence}` where verdict is
%   `alive`, `banned` or `inconclusive`. Options may carry `profile_url(P)`.
rig_probe_account(User, Options, Probe) :-
    require_user(User),
    (   is_dict(Options), get_dict(profile_url, Options, URL)
    ->  true
    ;   format(atom(URL), "https://www.reddit.com/user/~w/", [User])
    ),
    rig_probe_render(URL, _{}, Rendered),
    (   is_rendered(Rendered)
    ->  get_dict(status, Rendered, Status0),
        get_dict(body, Rendered, Body),
        account_verdict(Status0, Body, Verdict),
        Evidence = evidence{status:Status0, url:URL}
    ;   Verdict = inconclusive,
        Evidence = evidence{status:0, url:URL, reason:unrenderable}
    ),
    Probe = account_probe{user:User, url:URL,
                          verdict:Verdict, evidence:Evidence}.

account_verdict(Status, Body, Verdict) :-
    (   render_ok(Status)
    ->  (   banned_banner(Body, _)
        ->  Verdict = banned
        ;   Verdict = alive
        )
    ;   Verdict = inconclusive
    ).

marker_of(Action, Marker) :-
    (   get_dict(marker, Action, Marker0)
    ->  Marker = Marker0
    ;   get_dict(payload, Action, Payload),
        get_dict(marker, Payload, Marker)
    ).

is_rendered(Rendered) :-
    is_dict(Rendered),
    get_dict(url, Rendered, _),
    get_dict(status, Rendered, Status),
    integer(Status),
    get_dict(body, Rendered, _).

render_ok(Status) :-
    integer(Status),
    Status >= 200,
    Status < 400.

banned_banner(Body, Banner) :-
    body_atom(Body, Text),
    member(Banner, ['This account has been banned',
                    'account has been suspended',
                    'user is banned',
                    'Account suspended']),
    sub_atom(Text, _, _, _, Banner),
    !.

%!  rig_probe_thread(+Observer, +Action, +Options, -Verification) is det.
%
%   Renders the action's target thread and judges whether the action's marker
%   landed. Verification is the canonical
%   `rig_verification{action, verdict, identity, evidence}`.
rig_probe_thread(Observer, Action, Options, Verification) :-
    require_observer(Observer),
    get_dict(id, Action, ActionId),
    marker_of(Action, Marker),
    get_dict(target, Action, URL),
    rig_probe_render(URL, Options, Rendered),
    rig_observe(Rendered, Marker, _{}, Observation),
    rig_verify_action(_{id:ActionId, identity:Observer},
                      Observation,
                      _{observer:outsider, url:URL},
                      Outcome),
    (   Outcome = ok(Verification0)
    ->  Verification = Verification0
    ;   throw(rig_assert_error{reason:verification_failed,
                               action:ActionId,
                               detail:Outcome})
    ).

%!  rig_assert_action(+User, +Action, +Options, -Outcome) is det.
%
%   The verification loop step: account-alive probe plus landed probe in one
%   answer. Options must carry `observer(non_sticky)` unless
%   `allow_sticky(true)` is given.
%
%   Outcome is `ok(rig_assertion{user, action, alive, landed, observer})` or
%   `error(rig_assert_error{reason, ...})`.
rig_assert_action(User, Action, Options, Outcome) :-
    require_user(User),
    get_dict(id, Action, ActionId),
    observer(Options, Observer),
    (   Observer = sticky(Token),
        Token = Token,
        \+ allow_sticky(Options)
    ->  Outcome = error(rig_assert_error{reason:sticky_identity,
                                         action:ActionId,
                                         observer:Observer})
    ;   rig_probe_account(User, Options, AccountProbe),
        get_dict(verdict, AccountProbe, AccountVerdict),
        (   AccountVerdict == banned
        ->  Outcome = ok(rig_assertion{user:User,
                                       action:ActionId,
                                       alive:banned,
                                       landed:unknown,
                                       observer:Observer})
        ;   rig_probe_thread(Observer, Action, Options, Verification),
            get_dict(verdict, Verification, LandedVerdict),
            Outcome = ok(rig_assertion{user:User,
                                       action:ActionId,
                                       alive:AccountVerdict,
                                       landed:LandedVerdict,
                                       observer:Observer})
        )
    ).

observer(Options, Observer) :-
    (   is_dict(Options), get_dict(observer, Options, Given)
    ->  Observer = Given
    ;   Observer = non_sticky
    ).

allow_sticky(Options) :-
    is_dict(Options),
    get_dict(allow_sticky, Options, true).

%!  rig_public_verdict(+Assertion, -Summary) is det.
%
%   Collapses an assertion into the one line a report needs:
%   `confirmed`, `held`, `inconclusive`, `account_banned` or `unknown`.
rig_public_verdict(ok(Assertion), Summary) :-
    get_dict(alive, Assertion, Alive),
    get_dict(landed, Assertion, Landed),
    (   Alive == banned -> Summary = account_banned
    ;   Landed == landed -> Summary = confirmed
    ;   Landed == held -> Summary = held
    ;   Landed == inconclusive -> Summary = inconclusive
    ;   Summary = unknown
    ).
rig_public_verdict(error(_), error).

require_user(User) :-
    atom(User),
    User \== '',
    !.
require_user(User) :-
    throw(rig_assert_error{reason:invalid_user, user:User}).

require_observer(non_sticky) :- !.
require_observer(sticky(Token)) :-
    atom(Token),
    Token \== '',
    !.
require_observer(Observer) :-
    throw(rig_assert_error{reason:invalid_identity, observer:Observer}).

body_atom(Body, Text) :-
    (   atom(Body) -> Text = Body
    ;   is_list(Body) -> atomic_list_concat(Body, Text)
    ;   string(Body) -> atom_string(Text, Body)
    ;   Text = ''
    ).
