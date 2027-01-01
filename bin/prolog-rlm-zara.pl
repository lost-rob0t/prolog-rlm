:- initialization(main, main).

:- use_module('../prolog/rlm_zara_cli').

main(Argv) :-
    rlm_zara_cli:zara_cli_main(Argv).
