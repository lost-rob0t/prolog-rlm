:- begin_tests(rlm_rig_curl).

:- use_module('../prolog/rlm_rig_http').

test(curl_args_are_built_for_a_plain_url) :-
    rlm_rig_http:curl_arguments('https://www.reddit.com/x', '/tmp/jar', 1000, Args),
    atom_string(Text, Args),
    assertion(sub_string(Text, _, _, _, 'curl')),
    assertion(sub_string(Text, _, _, _, '-L')),
    assertion(sub_string(Text, _, _, _, 'https://www.reddit.com/x')).

test(curl_fetch_is_reachable_when_network_is_available) :-
    rlm_rig_http:curl_fetch('https://www.reddit.com/user/tmp_rig_probe_does_not_exist/',
                            '/tmp/rlm-jar-probe', 200000, Status, Body),
    assertion(integer(Status)),
    assertion(atom(Body)).

:- end_tests(rlm_rig_curl).
