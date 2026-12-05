:- module(rlm_rig_context_hook,
          [ rlm_rig_context_hook_ready/0,
            rig_context_match/3,
            rig_context_hook/4,
            rig_context_hits/2
          ]).

/** <module> Trusted, model-free context search hook

A hook that runs *before* a model call and searches context the runtime already
retains. It never calls a model, never fetches and never mutates context: it
answers with the best N matching candidates under a byte budget so the caller
can put them in the next model call's context deliberately.

Candidates are inert data:

    context_candidate{id:Id, text:Text, kind:Kind}

Each hit carries the query words it matched, and the outcome reports the total
text bytes returned so budget accounting stays visible.

Matching is closed dispatch: the trusted host may add `rig_context_match/3`
clauses; the built-in default is a case-insensitive all-words substring match.
*/

:- use_module(library(lists), [member/2]).
:- use_module(library(apply), [exclude/3]).
:- use_module(library(sort), [predsort/3]).

:- multifile rig_context_match/3.

rlm_rig_context_hook_ready.

%!  rig_context_hook(+Query, +Budget, +Candidates, -Outcome) is det.
%
%   Outcome is `ok(context_hook_outcome{query, hits, bytes, candidates})` or
%   `error(rig_context_error{...})`. Budget bounds the returned text bytes.
rig_context_hook(Query, Budget, Candidates0, Outcome) :-
    (   valid_request(Query, Budget, Candidates0)
    ->  catch(collect_hits(Query, Budget, Candidates0, Outcome),
              Exception,
              ( invalid_candidate_error(Exception)
              -> Outcome = error(Exception)
              ;  Outcome = error(rig_context_error{reason:hook_failed,
                                                   detail:Exception})
              ))
    ;   Outcome = error(rig_context_error{reason:invalid_hook_request,
                                          query:Query,
                                          budget:Budget})
    ).

invalid_candidate_error(Exception) :-
    is_dict(Exception),
    catch(get_dict(reason, Exception, invalid_candidate), _, fail).

valid_request(Query, Budget, Candidates0) :-
    atom(Query),
    Query \== '',
    integer(Budget),
    Budget > 0,
    is_list(Candidates0),
    !.

collect_hits(Query, Budget, Candidates0, Outcome) :-
    normalize_candidates(Candidates0, Candidates),
    findall(Hit,
            ( member(Candidate, Candidates),
              rig_context_match(Query, Candidate, matched(Words)),
              Words \== [],
              Hit = context_hit{id:Candidate.id,
                                text:Candidate.text,
                                kind:Candidate.kind,
                                matched:Words}
            ),
            Hits0),
    sort_hits(Hits0, Sorted),
    take_within_budget(Sorted, Budget, Hits, Bytes),
    length(Candidates, Count),
    Outcome = ok(context_hook_outcome{query:Query,
                                      hits:Hits,
                                      bytes:Bytes,
                                      candidates:Count}).

normalize_candidates([], []).
normalize_candidates([Candidate0|Rest], [Candidate|Out]) :-
    (   is_dict(Candidate0),
        get_dict(id, Candidate0, Id),
        get_dict(text, Candidate0, Text),
        atom(Id),
        atom(Text)
    ->  ( get_dict(kind, Candidate0, Kind) -> true ; Kind = general ),
        atom(Kind),
        Candidate = context_candidate{id:Id, text:Text, kind:Kind},
        normalize_candidates(Rest, Out)
    ;   throw(rig_context_error{reason:invalid_candidate, value:Candidate0})
    ).

sort_hits(Hits0, Hits) :-
    predsort(order_hit, Hits0, Hits).

order_hit(Order, A, B) :-
    length(A.matched, Sa),
    length(B.matched, Sb),
    (   Sa > Sb -> Order = (<)
    ;   Sa < Sb -> Order = (>)
    ;   compare(Order, A.id, B.id)
    ).

take_within_budget(Hits, Budget, Taken, Bytes) :-
    take_within_budget(Hits, Budget, 0, [], Taken, Bytes).

take_within_budget([], _, Bytes, Acc, Taken, Bytes) :-
    reverse(Acc, Taken).
take_within_budget([Hit|Rest], Budget, Bytes0, Acc, Taken, Bytes) :-
    atom_length(Hit.text, Size),
    Next is Bytes0 + Size,
    (   Next =< Budget
    ->  take_within_budget(Rest, Budget, Next, [Hit|Acc], Taken, Bytes)
    ;   take_within_budget(Rest, Budget, Bytes0, Acc, Taken, Bytes)
    ).

%!  rig_context_hits(+Outcome, -Hits) is det.
rig_context_hits(ok(Outcome), Hits) :-
    !,
    Hits = Outcome.hits.
rig_context_hits(_, []).

/* Default matcher ------------------------------------------------------ */

%!  rig_context_match(+Query, +Candidate, -Verdict) is semidet.
%
%   Hosts may add clauses for their own matching policy. The default keeps a
%   candidate when every query word appears as a case-insensitive substring,
%   and reports only the words that actually matched.
rig_context_match(Query, Candidate, Verdict) :-
    is_dict(Candidate),
    get_dict(text, Candidate, Text),
    atom(Text),
    lower_text(Text, Lower),
    lower_text(Query, LowerQuery),
    split_string(LowerQuery, " ", " ", Words0),
    exclude(==(""), Words0, WordStrings),
    maplist(atom_string, Words, WordStrings),
    Words \== [],
    partition_present(Words, Lower, Present, Missing),
    (   Missing == []
    ->  Verdict = matched(Present)
    ;   Verdict = unmatched
    ).

lower_text(Text, Lower) :-
    atom_string(Text, String),
    string_lower(String, LowerString),
    atom_string(Lower, LowerString).

partition_present([], _, [], []).
partition_present([W|Ws], Text, [W|P], M) :-
    sub_atom(Text, _, _, _, W),
    !,
    partition_present(Ws, Text, P, M).
partition_present([W|Ws], Text, P, [W|M]) :-
    partition_present(Ws, Text, P, M).
