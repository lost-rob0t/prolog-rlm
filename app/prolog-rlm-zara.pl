:- module(prolog_rlm_zara_app, []).
:- initialization(main, main).

:- use_module(library(rlm_zara_cli)).

main(Argv) :-
    rlm_zara_cli:zara_cli_main(Argv).
