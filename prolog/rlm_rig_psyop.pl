:- module(rlm_rig_psyop,
          [ rlm_rig_psyop_ready/0,
            rig_psyop_mode/1,
            rig_psyop_rank/3,
            rig_psyop_top/3,
            rig_psyop_target/4
          ]).

/** <module> Engagement-weighted author focus for psyop mode

Pure bookkeeping over inert public data. `rig_author{user, score, comments}` is
whatever an outsider surface already exposed; this module never fetches, votes
or replies. It answers: given the visible authors of a thread, who is in the
top percentile by observable engagement, and which author should a reply target
under psyop mode.

The intent is stated explicitly so a caller can audit it:

  psyop_mode(on)  replies may only target authors admitted by rig_psyop_rank/3
  psyop_mode(off) reply targeting is unconstrained (organic behaviour)
*/

rlm_rig_psyop_ready.

rig_psyop_mode(on).
rig_psyop_mode(off).

%!  rig_psyop_rank(+Authors, +Percentile, -Ranked) is det.
%
%   Ranked is `rank{user, engagement, rank, percentile, focus}` ordered by
%   descending engagement. Percentile is the fraction of the thread kept, e.g.
%   0.01 for the top 1%. `focus` is `reply` for authors inside the kept set and
%   `ignore` otherwise. Ties are broken by user atom so results are stable.
rig_psyop_rank(Authors0, Percentile, Ranked) :-
    must_be(list, Authors0),
    must_be(number, Percentile),
    Percentile > 0,
    Percentile =< 1,
    maplist(normalize_author, Authors0, Authors),
    length(Authors, Total),
    Total > 0,
    compute_engagement(Authors, Weighted),
    predsort(order_engagement, Weighted, Ordered),
    Keep is max(1, ceiling(Total * Percentile)),
    rank_entries(Ordered, 1, Keep, Ranked).

normalize_author(Entry, Author) :-
    is_dict(Entry),
    get_dict(user, Entry, User),
    get_dict(score, Entry, Score),
    get_dict(comments, Entry, Comments),
    must_be(atom, User),
    User \== '',
    must_be(integer, Score),
    must_be(integer, Comments),
    Author = author(User, Score, Comments).

compute_engagement(Authors, Weighted) :-
    findall(User-Score-Comments,
            member(author(User, Score, Comments), Authors),
            Pairs),
    maplist(weight, Pairs, Weighted).

weight(User-Score-Comments, weighted(User, Engagement)) :-
    Engagement is Score + 2 * Comments.

order_engagement(Order, weighted(UserA, EA), weighted(UserB, EB)) :-
    compare(UserOrder, UserA, UserB),
    (   EA > EB -> Order = (<)
    ;   EA < EB -> Order = (>)
    ;   Order = UserOrder
    ).

rank_entries([], _, _, []).
rank_entries([weighted(User, Engagement)|Rest], Rank, Keep, [Entry|Entries]) :-
    focus_of(Rank, Keep, Focus),
    Entry = rank{user:User, engagement:Engagement, rank:Rank, focus:Focus},
    Next is Rank + 1,
    rank_entries(Rest, Next, Keep, Entries).

focus_of(Rank, Keep, Focus) :-
    ( Rank =< Keep -> Focus = reply ; Focus = ignore ).

%!  rig_psyop_top(+Authors, +Percentile, -Users) is det.
rig_psyop_top(Authors, Percentile, Users) :-
    rig_psyop_rank(Authors, Percentile, Ranked),
    findall(User,
            ( member(Entry, Ranked),
              get_dict(user, Entry, User),
              get_dict(focus, Entry, reply)
            ),
            Users).

%!  rig_psyop_target(+Mode, +Author, +Ranked, -Outcome) is det.
%
%   Outcome is `reply(User)` when the mode and ranking admit the author,
%   `skip(User, Reason)` otherwise. This is the only target decision a runner
%   needs; it never mutates mode.
rig_psyop_target(off, Author, _, reply(User)) :-
    must_be(atom, Author),
    User = Author.
rig_psyop_target(on, Author, Ranked, Outcome) :-
    ( member_ranked(Author, Ranked) -> Outcome = reply(Author)
    ; Outcome = skip(Author, outside_target_percentile)
    ).

rig_psyop_target(Mode, _, _, reply(Mode)) :-
    Mode \= on,
    Mode \= off,
    throw(rig_psyop_error{reason:invalid_mode, value:Mode}).

member_ranked(Author, Ranked) :-
    member(Entry, Ranked),
    get_dict(user, Entry, Author),
    get_dict(focus, Entry, reply),
    !.
