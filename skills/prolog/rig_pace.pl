% Rig pace skill — pacing facts and admission rules.
%
% Load this file into a Prolog MCP session (tools.prolog.create_session) and
% query it with tools.prolog.run_goal. It is deliberately module-free and
% self-contained so `source_text` loads it without touching the filesystem.
%
% Facts carry the operator's rules verbatim; rules answer "may this action run
% now, and on what grounds".

rig_pace_skill_version(1).

%% Window rules: at most Max actions on Key inside WindowSeconds.
rig_pace_window(target, 120, 2).
rig_pace_window(identity, 60, 2).
rig_pace_window(global, 120, 1).

%% Randomised spacing between any two actions, seconds.
rig_pace_gap(120, 3600).

%% Action kinds and their verification obligations.
rig_pace_verify(comment, landed_or_held).
rig_pace_verify(vote, score_visible).
rig_pace_verify(post, landed_or_held).

%% Recovery: one action per tick, never a burst.
rig_pace_burst_forbidden(true).

%% rig_pace_admit(+Kind, +Target, +Identity, +Now, +History, -Verdict)
%
% History entries: history(Target, Identity, At, Kind).
% Verdict: admit(Reason) | defer(Until, Reason).
rig_pace_admit(Kind, Target, Identity, Now, History, Verdict) :-
    rig_pace_window(target, TWindow, TMax),
    rig_pace_window(identity, IWindow, IMax),
    rig_pace_window(global, GWindow, GMax),
    findall(A, (member(history(Target, _, A, _), History), A =< Now,
                A > Now - TWindow), TA),
    findall(A, (member(history(_, Identity, A, _), History), A =< Now,
                A > Now - IWindow), IA),
    findall(A, (member(history(_, _, A, _), History), A =< Now,
                A > Now - GWindow), GA),
    length(TA, TC), length(IA, IC), length(GA, GC),
    (   TC >= TMax
    ->  oldest(TA, Oldest), Until is Oldest + TWindow,
        Verdict = defer(Until, target_window)
    ;   IC >= IMax
    ->  oldest(IA, Oldest), Until is Oldest + IWindow,
        Verdict = defer(Until, identity_window)
    ;   GC >= GMax
    ->  oldest(GA, Oldest), Until is Oldest + GWindow,
        Verdict = defer(Until, global_gap)
    ;   Verdict = admit([kind(Kind), target_count(TC), identity_count(IC),
                        global_count(GC)])
    ).

oldest([A|As], Oldest) :- oldest_(As, A, Oldest).
oldest_([], Oldest, Oldest).
oldest_([A|As], Acc, Oldest) :-
    ( A < Acc -> Next = A ; Next = Acc ),
    oldest_(As, Next, Oldest).

%% rig_pace_budget(+Now, +History, -Remaining) — actions still allowed now.
rig_pace_budget(Now, History, Remaining) :-
    rig_pace_window(global, GWindow, GMax),
    findall(A, (member(history(_, _, A, _), History), A =< Now,
                A > Now - GWindow), GA),
    length(GA, Count),
    Remaining is max(0, GMax - Count).
