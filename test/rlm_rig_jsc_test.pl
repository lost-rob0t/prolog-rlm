:- begin_tests(rlm_rig_jsc).

:- use_module('../prolog/rlm_rig_jsc').

challenge_body(Body) :-
    atomic_list_concat(
        ['<form hidden method="GET" action="/x">',
         '<input type="hidden" name="js_challenge" value="1"/>',
         '<input type="hidden" name="jsc_token" value="2824be10929bdc604753c70a67a1c3319c7373f19066ed766dfebb3497955a8c"/>',
         '<script>e+e)("9f114558148bb7cc")</script>',
         '</form>'],
        '\n', Body0),
    atom_string(Body, Body0).

test(extracts_token_and_literal) :-
    challenge_body(Body),
    jsc_challenge(Body, jsc{token:Token, literal:Literal}),
    assertion(Token == '2824be10929bdc604753c70a67a1c3319c7373f19066ed766dfebb3497955a8c'),
    assertion(Literal == '9f114558148bb7cc').

test(fails_without_challenge) :-
    ( jsc_challenge('<p>a normal page</p>', _) -> fail ; true ).

test(solution_doubles_the_literal) :-
    Challenge = jsc{token:'abc', literal:'9f114558148bb7cc'},
    jsc_solution_url('https://www.reddit.com/r/antiai/comments/1ycci02/',
                     Challenge, URL),
    assertion(URL == 'https://www.reddit.com/r/antiai/comments/1ycci02/?solution=9f114558148bb7cc9f114558148bb7cc&js_challenge=1&jsc_token=abc&jsc_orig_r=').

test(solution_uses_ampersand_when_query_exists) :-
    Challenge = jsc{token:'abc', literal:'0011223344556677'},
    jsc_solution_url('https://www.reddit.com/x?y=1', Challenge, URL),
    atomic_list_concat(Parts, '?', URL),
    Parts = ['https://www.reddit.com/x', 'y=1&solution=00112233445566770011223344556677&js_challenge=1&jsc_token=abc&jsc_orig_r='].

:- end_tests(rlm_rig_jsc).
