% Psyop focus skill — who the reply is aimed at.
%
% Pure Prolog 3: load into a Prolog MCP session and query.
%   rig_focus_percentile(P).                    -> P = 0.01
%   rig_focus_rank([a/5/0, b/50/10, c/1/0], R)  -> ranked list
%   rig_focus_reply(on, b, R, V)                -> V = reply(b)
%
% Rank entry: rank(Rank, User, Engagement). Engagement = score + 2*comments.
% Requires library(apply) (ceiling/1) which is autoloaded by SWI.

rig_focus_skill_version(1).
rig_focus_percentile(0.01).
rig_focus_weight(score, 1).
rig_focus_weight(comments, 2).

%% rig_focus_rank(+Authors, -Ranked)
rig_focus_rank(Authors, Ranked) :-
    findall(E-U, (member(A, Authors), rig_focus_engagement(A, E, U)), Pairs),
    sort(0, @>=, Pairs, Sorted),
    length(Sorted, Total),
    rig_focus_percentile(P),
    Keep is max(1, ceiling(Total * P)),
    findall(rank(R, U, E),
            ( nth1(R, Sorted, E-U), R =< Keep ),
            Ranked).

rig_focus_engagement(author(U, Score, Comments), E, U) :-
    rig_focus_weight(score, W1),
    rig_focus_weight(comments, W2),
    E is Score * W1 + Comments * W2.

%% rig_focus_reply(+Mode, +User, +Ranked, -Verdict)
rig_focus_reply(off, User, _, reply(User)).
rig_focus_reply(on, User, Ranked, reply(User)) :-
    member(rank(_, User, _), Ranked), !.
rig_focus_reply(on, User, _, skip(User, outside_focus)).
