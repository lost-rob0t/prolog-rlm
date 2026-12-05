:- module(rlm_rig_jsc,
          [ rlm_rig_jsc_ready/0,
            jsc_challenge/2,
            jsc_solution_url/3
          ]).

/** <module> Solver for the Reddit-style proof-of-work page challenge

Reddit's unauthenticated HTML surface answers with a small page whose only
useful content is a hidden form:

    <input type="hidden" name="solution" />
    <input type="hidden" name="js_challenge" value="1"/>
    <input type="hidden" name="jsc_token" value="<64 hex>" />
    <script>e+e)("<16 hex>")</script>

The solution is the 16-hex literal doubled. Posting `solution`, `js_challenge`,
`jsc_token` and `jsc_orig_r` as query parameters returns the real page.

Pure module: it extracts the challenge from a body and renders the solved URL.
*/

:- use_module(library(lists), [member/2]).

rlm_rig_jsc_ready.

%!  jsc_challenge(+Body, -Challenge) is semidet.
%
%   Challenge is `jsc{token:Token, literal:Literal}` when Body carries the
%   challenge form, and fails otherwise.
jsc_challenge(Body, jsc{token:Token, literal:Literal}) :-
    body_text(Body, Text),
    token_value(Text, Token),
    literal_value(Text, Literal).

body_text(Body, Text) :-
    (   atom(Body)
    ->  Text = Body
    ;   is_list(Body)
    ->  atomic_list_concat(Body, Text)
    ;   string(Body)
    ->  atom_string(Text, Body)
    ;   fail
    ).

token_value(Text, Token) :-
    sub_atom(Text, Start, _, _, 'jsc_token" value="'),
    After is Start + 18,
    sub_atom(Text, After, Rest, _, _),
    sub_atom(Text, After, _, _, Rest0),
    sub_atom(Rest0, Len, _, _, '"'),
    Len >= 32,
    sub_atom(Rest0, 0, Len, _, Token),
    atom(Token),
    !,
    _ = Rest.

literal_value(Text, Literal) :-
    sub_atom(Text, Start, _, _, 'e+e)("'),
    After is Start + 6,
    sub_atom(Text, After, _, _, Rest0),
    sub_atom(Rest0, Len, _, _, '"'),
    Len =:= 16,
    sub_atom(Rest0, 0, Len, _, Literal),
    atom(Literal),
    !.

%!  jsc_solution_url(+URL, +Challenge, -SolvedURL) is det.
jsc_solution_url(URL, jsc{token:Token, literal:Literal}, SolvedURL) :-
    atom_concat(Literal, Literal, Solution),
    (   sub_atom(URL, _, _, _, '?')
    ->  Separator = '&'
    ;   Separator = '?'
    ),
    atomic_list_concat(['solution=', Solution,
                        '&js_challenge=1&jsc_token=', Token,
                        '&jsc_orig_r='],
                       SolvedURL0),
    atomic_list_concat([URL, Separator, SolvedURL0], SolvedURL).
