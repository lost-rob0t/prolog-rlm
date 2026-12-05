:- module(rlm_rig,
          [ rlm_rig_ready/0,
            default_rig_policy/1,
            rig_gap/5,
            rig_plan_actions/3,
            rig_schedule_next/4,
            rig_transition/4,
            rig_history_add/3
          ]).

/** <module> Deterministic pacing and lifecycle for public rig actions

The rig owns *when* an action may run, never *how* it is performed. Plans,
identities and targets are inert data. Scheduling is pure: given a plan, a
clock value supplied by the caller and a dispatch history, the library answers
which step is admissible and why. It never sleeps, never reads a clock for
randomness and never creates a scheduler: a runner asks again later.

Pacing policy is closed data:

    rig_policy{target_window:window(Seconds, MaxActions),
               identity_window:window(Seconds, MaxVotes),
               gap:gap(MinGap, MaxGap),
               seed:Seed}

`window(Seconds, Max)` means "at most Max actions on that key inside any
trailing Seconds interval. Gaps are drawn deterministically from the seed and
the step index, so reproducing a night is a matter of keeping the seed.
*/

:- use_module(library(crypto)).
:- use_module(library(lists), [min_member/2, max_member/2, memberchk/2]).

rlm_rig_ready.

default_rig_policy(rig_policy{target_window:window(120, 2),
                              identity_window:window(60, 2),
                              gap:gap(120, 3600),
                              seed:rig}).

/* Gap ---------------------------------------------------------------- */

%!  rig_gap(+Seed, +Index, +Min, +Max, -Gap) is det.
%
%   Deterministic pseudo-random gap in `[Min, Max]` derived from Seed and the
%   zero-based step Index. No global random state is touched.
rig_gap(Seed, Index, Min, Max, Gap) :-
    must_be(nonneg, Index),
    must_be(integer, Min),
    must_be(integer, Max),
    Max >= Min,
    format(string(Canonical), "~q/~q", [Seed, Index]),
    crypto_data_hash(Canonical, Hex, [algorithm(sha256)]),
    sub_atom(Hex, 0, 10, _, Prefix),
    atom_codes(Prefix, Codes),
    number_codes(Hash, [0'0, 0'x|Codes]),
    Span is Max - Min + 1,
    Gap is Min + (Hash mod Span).

/* Planning ----------------------------------------------------------- */

%!  rig_plan_actions(+Actions, +Policy, -Outcome) is det.
%
%   Outcome is `ok(rig_plan{steps,policy})` or `error(rig_plan_error{...})`.
%   Steps carry the earliest ready instant implied by the policy gap. Window
%   limits are enforced at schedule time so a plan can be built once and paced
%   repeatedly against a live history.
rig_plan_actions(Actions0, Policy0, Outcome) :-
    catch(( plan_result(Actions0, Policy0, Outcome)
          ; Outcome = error(rig_plan_error{reason:invalid_plan,
                                           detail:unexpected_failure})
          ),
          Exception,
          Outcome = error(Exception)).

plan_result(Actions0, Policy0, ok(Plan)) :-
    normalize_plan(Actions0, Policy0, Plan).

normalize_plan(Actions0, Policy0, Plan) :-
    normalize_policy(Policy0, Policy),
    must_be(list, Actions0),
    length(Actions0, Count),
    Count > 0,
    maplist(require_action, Actions0),
    get_dict(gap, Policy, gap(Min, Max)),
    get_dict(seed, Policy, Seed),
    numlist_steps(Count, 0, Indexes),
    fold_steps(Indexes, Actions0, Seed, Min, Max, Steps),
    require_unique_ids(Steps),
    Plan = rig_plan{steps:Steps, policy:Policy}.

numlist_steps(0, _, []) :- !.
numlist_steps(N, A, [A|T]) :-
    A1 is A+1,
    N1 is N-1,
    numlist_steps(N1, A1, T).

fold_steps(Indexes, Actions, Seed, Min, Max, Steps) :-
    fold_steps(Indexes, Actions, Seed, Min, Max, 0, Steps, []).

fold_steps([], [], _, _, _, _, Steps, Steps) :- !.
fold_steps([I|Is], [A|As], Seed, Min, Max, Previous, [step(I, Ready, A)|Steps], Tail) :-
    rig_gap(Seed, I, Min, Max, Gap),
    Ready is Previous + Gap,
    fold_steps(Is, As, Seed, Min, Max, Ready, Steps, Tail).

fold_steps([], [], _, _, _, _, Steps, Steps) :- !.
fold_steps([I|Is], [A|As], Seed, Min, Max, Previous, Acc, Steps) :-
    rig_gap(Seed, I, Min, Max, Gap),
    Ready is Previous + Gap,
    fold_steps(Is, As, Seed, Min, Max, Ready, [step(I, Ready, A)|Acc], Steps).

normalize_policy(Policy0, Policy) :-
    is_dict(Policy0),
    get_dict(target_window, Policy0, TargetWindow),
    get_dict(identity_window, Policy0, IdentityWindow),
    get_dict(gap, Policy0, Gap),
    get_dict(seed, Policy0, Seed),
    require_window(target_window, TargetWindow),
    require_window(identity_window, IdentityWindow),
    require_gap(Gap),
    require_seed(Seed),
    Policy = rig_policy{target_window:TargetWindow,
                        identity_window:IdentityWindow,
                        gap:Gap,
                        seed:Seed}.

require_window(Name, window(Seconds, Max)) :-
    integer(Seconds),
    Seconds > 0,
    integer(Max),
    Max > 0,
    !,
    _ = Name.
require_window(Name, Window) :- throw(rig_plan_error{reason:invalid_window, field:Name, value:Window}).

require_gap(gap(Min, Max)) :-
    integer(Min),
    integer(Max),
    Min >= 0,
    Max >= Min,
    !.
require_gap(Gap) :- throw(rig_plan_error{reason:invalid_gap, value:Gap}).

require_seed(Seed) :-
    ground(Seed),
    !.
require_seed(Seed) :- throw(rig_plan_error{reason:ungrounded_seed, value:Seed}).

require_action(Action) :-
    is_dict(Action),
    get_dict(id, Action, Id),
    get_dict(kind, Action, Kind),
    get_dict(target, Action, Target),
    get_dict(identity, Action, Identity),
    get_dict(payload, Action, Payload),
    nonempty_atom(Id),
    nonempty_atom(Kind),
    nonempty_atom(Target),
    (   Identity = non_sticky
    ;   Identity = sticky(Token), nonempty_atom(Token)
    ),
    (   is_dict(Payload)
    ;   Payload == none
    ),
    !.
require_action(Action) :- throw(rig_plan_error{reason:invalid_action, value:Action}).

dget(Key, Dict, Value) :- is_dict(Dict), get_dict(Key, Dict, Value).

require_unique_ids(Steps) :-
    findall(Id, ( member(step(_, _, A), Steps), get_dict(id, A, Id) ), Ids),
    sort(Ids, Sorted),
    length(Ids, Count),
    length(Sorted, Count),
    !.
require_unique_ids(_) :- throw(rig_plan_error{reason:duplicate_action_id}).

/* Scheduling --------------------------------------------------------- */

%!  rig_schedule_next(+Plan, +Now, +History, -Outcome) is det.
%
%   Outcome is `step(Step, admitted_by(Rules))` for the next admissible step,
%   `step(Step, deferred_until(Instant))` for the earliest step that is not yet
%   ready or is window-blocked, or `idle(no_steps_left)`.
rig_schedule_next(Plan, Now, History0, Outcome) :-
    is_dict(Plan),
    get_dict(steps, Plan, Steps),
    get_dict(policy, Plan, Policy),
    must_be(list, Steps),
    must_be(number, Now),
    must_be(list, History0),
    normalize_history(History0, History),
    earliest_step(Steps, Policy, Now, History, Outcome).

normalize_history([], []) :- !.
normalize_history(History0, History) :-
    maplist(require_dispatch, History0, History).

require_dispatch(Entry, dispatch(Action, Target, Identity, At)) :-
    is_dict(Entry),
    get_dict(action, Entry, Action),
    get_dict(target, Entry, Target),
    get_dict(identity, Entry, Identity),
    get_dict(at, Entry, At),
    nonempty_atom(Action),
    nonempty_atom(Target),
    (   Identity = non_sticky
    ;   Identity = sticky(Token), nonempty_atom(Token)
    ),
    number(At),
    !.
require_dispatch(Entry, _) :- throw(rig_plan_error{reason:invalid_history_entry, value:Entry}).

earliest_step([], _, Now, _, idle(no_steps_left(Now))) :- !.
earliest_step([step(Index, Ready, Action)|Rest], Policy, Now, History, Outcome) :-
    (   Ready > Now
    ->  Outcome = step(step(Index, Ready, Action), deferred_until(Ready))
    ;   window_admits(Policy, Action, Now, History, Rules)
    ->  Outcome = step(step(Index, Ready, Action), admitted_by(Rules))
    ;   earliest_window_release(Policy, Action, Now, History, Until),
        later_or_until(Rest, Policy, Now, History, Index, Ready, Until, Outcome)
    ).

later_or_until(Rest, Policy, Now, History, Index, Ready, Until, Outcome) :-
    earliest_step(Rest, Policy, Now, History, Later),
    (   Later = step(step(LaterIndex, LaterReady, LaterAction), LaterWhy)
    ->  (   LaterReady =< Until
        ->  Outcome = step(step(LaterIndex, LaterReady, LaterAction), LaterWhy)
        ;   Outcome = step(step(Index, Ready, none), deferred_until(Until))
        )
    ;   Outcome = step(step(Index, Ready, none), deferred_until(Until))
    ).

window_admits(Policy, Action, Now, History, Rules) :-
    target_count(Policy, Action, Now, History, Count, TargetRule),
    identity_count(Policy, Action, Now, History, Votes, IdentityRule),
    TargetRule = target_window(_, TargetMax),
    IdentityRule = identity_window(_, IdentityMax),
    Count < TargetMax,
    Votes < IdentityMax,
    Rules = [TargetRule, IdentityRule].

target_count(Policy, Action, Now, History, Count,
             target_window(Seconds, Max)) :-
    get_dict(target_window, Policy, window(Seconds, Max)),
    get_dict(target, Action, Target),
    findall(x,
            ( member(dispatch(_, Target, _, At), History),
              At =< Now,
              At > Now - Seconds
            ),
            Hits),
    length(Hits, Count).

identity_count(Policy, Action, Now, History, Count,
               identity_window(Seconds, Max)) :-
    get_dict(identity_window, Policy, window(Seconds, Max)),
    get_dict(identity, Action, Identity),
    findall(x,
            ( member(dispatch(_, _, Identity, At), History),
              At =< Now,
              At > Now - Seconds
            ),
            Hits),
    length(Hits, Count).

earliest_window_release(Policy, Action, Now, History, Until) :-
    get_dict(target_window, Policy, window(TargetSeconds, _)),
    get_dict(identity_window, Policy, window(IdentitySeconds, _)),
    get_dict(target, Action, Target),
    get_dict(identity, Action, Identity),
    findall(At,
            ( member(dispatch(_, Target, _, At), History),
              At =< Now,
              At > Now - TargetSeconds
            ),
            TargetAt),
    findall(At,
            ( member(dispatch(_, _, Identity, At), History),
              At =< Now,
              At > Now - IdentitySeconds
            ),
            IdentityAt),
    oldest_release(TargetAt, TargetSeconds, Now, TargetRelease),
    oldest_release(IdentityAt, IdentitySeconds, Now, IdentityRelease),
    latest_instant(TargetRelease, IdentityRelease, Until).

oldest_release([], _, Now, Now) :- !.
oldest_release(Times, Seconds, _, Until) :-
    min_member(Oldest, Times),
    Until is Oldest + Seconds.

latest_instant(none, none, none) :- !.
latest_instant(none, Value, Value) :- !.
latest_instant(Value, none, Value) :- !.
latest_instant(A, B, A) :- A >= B, !.
latest_instant(_, B, B).

/* Lifecycle ---------------------------------------------------------- */

%!  rig_transition(+From, +Action, +To, -Outcome) is det.
%
%   Legal edges: draft->scheduled, scheduled->dispatched, dispatched->observed,
%   observed->verified, observed->retry, held->retry, verified->done.
%   A retry of a verification action must carry a `non_sticky` identity.
rig_transition(From, Action, To, Outcome) :-
    transition_edge(From, Action, To, Outcome).

transition_edge(draft, _, scheduled, ok(scheduled)) :- !.
transition_edge(scheduled, _, dispatched, ok(dispatched)) :- !.
transition_edge(dispatched, _, observed, ok(observed)) :- !.
transition_edge(observed, _, verified, ok(verified)) :- !.
transition_edge(observed, Action, retry, Outcome) :- !, retry_identity(Action, Outcome).
transition_edge(held, Action, retry, Outcome) :- !, retry_identity(Action, Outcome).
transition_edge(verified, _, done, ok(done)) :- !.
transition_edge(From, _, To, error(rig_transition_error{reason:illegal_edge, from:From, to:To})).

retry_identity(Action, Outcome) :-
    get_dict(identity, Action, Identity),
    get_dict(payload, Action, Payload),
    verification_action(Payload),
    (   Identity = non_sticky
    ->  Outcome = ok(retry(new_identity))
    ;   Outcome = error(rig_transition_error{reason:sticky_identity_for_verification,
                                             identity:Identity})
    ).

verification_action(Payload) :-
    is_dict(Payload),
    get_dict(verify, Payload, yes),
    !.

%!  rig_history_add(+History, +Dispatch, -History) is det.
rig_history_add(History0, Dispatch0, History) :-
    must_be(list, History0),
    require_dispatch(Dispatch0, Dispatch),
    History = [Dispatch|History0].

nonempty_atom(Atom) :-
    atom(Atom),
    Atom \== '',
    !.
nonempty_atom(Value) :- throw(rig_plan_error{reason:invalid_atom, value:Value}).
