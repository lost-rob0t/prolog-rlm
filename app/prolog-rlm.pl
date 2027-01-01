:- module(prolog_rlm_app, []).
:- initialization(main, main).

:- use_module(library(rlm_cli)).

main(Argv) :-
    rlm_cli:cli_execute(Argv, ExitCode),
    halt(ExitCode).
