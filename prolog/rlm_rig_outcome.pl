:- module(rlm_rig_outcome,
          [ rlm_rig_outcome_ready/0,
            rig_observe/4,
            rig_judge/3,
            rig_verify_action/4,
            rig_verification_identity_ok/1
          ]).

/** <module> Verification of public rig actions from an outsider surface

A client-side "posted" is not evidence. This module classifies an inert
observation into exactly one verdict and binds it to the action it answers.

Observations are closed data:

    rig_observation{url:URL, status:Status, body:Text, marker:Marker, bans:[Text]}

Verdicts:

    landed        marker present, page rendered
    banned        a ban/suspension banner is present
    held          page rendered, marker absent (crowd control, new-account
                  review, or a removal)
    inconclusive  page could not be rendered at all

`inconclusive` is never promoted to `landed` by a caller; a missing surface
keeps its own name.
*/

rlm_rig_outcome_ready.

%!  rig_observe(+Rendered, +Marker, +Options, -Observation) is det.
%
%   Rendered is `rendered{url, status, body}` or `failed{url, status}`.
%   Options may carry `bans(Texts)`; otherwise the default banner set is used.
rig_observe(Rendered, Marker, Options, Observation) :-
    normalize_rendered(Rendered, URL, Status, Body),
    must_be(atom, Marker),
    option_bans(Options, Bans),
    Observation = rig_observation{url:URL,
                                  status:Status,
                                  body:Body,
                                  marker:Marker,
                                  bans:Bans}.

normalize_rendered(Rendered, URL, Status, Body) :-
    is_dict(Rendered),
    (   get_dict(body, Rendered, RawBody)
    ->  true
    ;   RawBody = ''
    ),
    get_dict(url, Rendered, URL0),
    to_atom(URL0, URL),
    get_dict(status, Rendered, Status),
    must_be(integer, Status),
    (   is_list(RawBody)
    ->  atomic_list_concat(RawBody, Body)
    ;   to_atom(RawBody, Body)
    ).

default_bans(['This account has been banned',
              'account has been suspended',
              'user is banned',
              'Account suspended']).

option_bans(Options, Bans) :-
    is_dict(Options),
    get_dict(bans, Options, Given),
    !,
    must_be(list, Given),
    maplist(require_banner, Given),
    Bans = Given.
option_bans(_, Bans) :-
    default_bans(Bans).

to_atom(Value, Atom) :-
    ( atom(Value) -> Atom = Value
    ; string(Value) -> atom_string(Atom, Value)
    ; throw(rig_observe_error{reason:invalid_text, value:Value})
    ).

require_banner(Text) :-
    atom(Text),
    Text \== '',
    !.
require_banner(Text) :-
    throw(rig_observe_error{reason:invalid_banner, value:Text}).

%!  rig_judge(+Observation, -Verdict, -Evidence) is det.
%
%   Evidence records which marker or banner matched so the classification is
%   auditable.
rig_judge(Observation, Verdict, Evidence) :-
    get_dict(status, Observation, Status),
    get_dict(body, Observation, Body),
    get_dict(marker, Observation, Marker),
    get_dict(bans, Observation, Bans),
    (   render_usable(Status)
    ->  (   banned_text(Bans, Body, Banner)
        ->  Verdict = banned,
            Evidence = evidence{status:Status, banner:Banner}
        ;   sub_atom(Body, _, _, _, Marker)
        ->  Verdict = landed,
            Evidence = evidence{status:Status, marker:Marker}
        ;   Verdict = held,
            Evidence = evidence{status:Status, reason:marker_absent}
        )
    ;   Verdict = inconclusive,
        Evidence = evidence{status:Status, reason:unrenderable}
    ).

render_usable(Status) :-
    Status >= 200,
    Status < 400.

banned_text([], _, _) :- fail.
banned_text([Banner|_], Body, Banner) :-
    atom(Banner),
    sub_atom(Body, _, _, _, Banner),
    !.
banned_text([_|Rest], Body, Banner) :-
    banned_text(Rest, Body, Banner).

%!  rig_verify_action(+Action, +Observation, +Evidence0, -Outcome) is det.
%
%   Outcome is `ok(rig_verification{action, verdict, identity, evidence})`;
%   the evidence from judging is merged into the caller evidence so the
%   banner/marker match stays auditable.
rig_verify_action(Action, Observation, Evidence0, Outcome) :-
    get_dict(id, Action, Id),
    get_dict(identity, Action, Identity),
    (   is_dict(Evidence0)
    ->  rig_judge(Observation, Verdict, JudgeEvidence),
        dict_pairs(JudgeEvidence, _, JudgePairs),
        put_dict(Evidence0, JudgePairs, Merged),
        Outcome = ok(rig_verification{action:Id,
                                      verdict:Verdict,
                                      identity:Identity,
                                      evidence:Merged})
    ;   Outcome = error(rig_verify_error{reason:invalid_evidence,
                                         action:Id,
                                         value:Evidence0})
    ).

%!  rig_verification_identity_ok(+Identity) is det.
rig_verification_identity_ok(non_sticky) :- !.
rig_verification_identity_ok(sticky(Token)) :-
    atom(Token),
    Token \== '',
    !.
rig_verification_identity_ok(Identity) :-
    throw(rig_verify_error{reason:invalid_identity, value:Identity}).
