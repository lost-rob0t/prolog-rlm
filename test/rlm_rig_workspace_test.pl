:- begin_tests(rlm_rig_workspace).

:- use_module(library(filesex), [directory_file_path/3]).
:- use_module(library(lists), [member/2]).
:- use_module('../prolog/rlm_tool').
:- use_module('../prolog/rlm_rig_workspace').
:- use_module('../prolog/rlm_effect').
:- use_module('../prolog/rlm_authority').

:- dynamic sandbox_counter/1.

create_sandbox(Root) :-
    (   retract(sandbox_counter(N))
    ->  Next is N + 1
    ;   Next = 1
    ),
    assertz(sandbox_counter(Next)),
    format(atom(Dir), '/tmp/rlm-rig-ws-~w', [Next]),
    catch(make_directory(Dir), _, true),
    Root = Dir.

remove_sandbox(Dir) :-
    (   exists_directory(Dir)
    ->  directory_files(Dir, Entries),
        forall(member(Entry, Entries),
               (   Entry \= '.',
                   Entry \= '..'
               ->  directory_file_path(Dir, Entry, Path),
                   (   exists_directory(Path)
                   ->  remove_sandbox(Path)
                   ;   catch(delete_file(Path), _, true)
                   )
               ;   true
               )),
        catch(delete_directory(Dir), _, true)
    ;   true
    ).

capabilities([tool(workspace_read), tool(workspace_write), tool(workspace_diff),
              tool(workspace_bash), tool(workspace_git)]).

invoke(Registry, Tool, Args, Outcome) :-
    capabilities(Caps),
    rlm_authority:rlm_set_authority(Registry, allow_session, _),
    tool_invoke(Registry, Caps, Tool, Args, [], Outcome, _).

value(Outcome, Value) :-
    Outcome = ok(ToolExecution),
    get_dict(value, ToolExecution, Value).

assert_text(Value, Expected) :-
    (   string(Value)
    ->  atom_string(Atom, Value)
    ;   Atom = Value
    ),
    assertion(Atom == Expected).

assert_failed(Outcome) :-
    (   Outcome = ok(_)
    ->  throw(test_failure(unexpected_success(Outcome)))
    ;   true
    ).

open_ws(Registry, Root) :-
    create_sandbox(Root),
    effect_store(),
    tool_registry_create(Registry),
    rig_register_workspace_tools(Registry, Root, ok(_)).

close_ws(Registry, Root) :-
    tool_registry_destroy(Registry),
    close_effect_store,
    remove_sandbox(Root).

effect_store :-
    (   rlm_effect_store_attached(true)
    ->  true
    ;   get_time(Now),
        Stamp is round(Now * 1000000),
        format(atom(Ledger), '/tmp/rlm-rig-ws-ledger-~w.pl', [Stamp]),
        open_ledger(Ledger)
    ).

open_ledger(Ledger) :-
    rlm_effect_store_open(Ledger).

close_effect_store :- true.

test(write_then_read_round_trips) :-
    open_ws(Registry, Root),
    invoke(Registry, workspace_write, _{path:'notes/a.txt', content:'hello'},
           WriteOutcome),
    value(WriteOutcome, _),
    invoke(Registry, workspace_read, _{path:'notes/a.txt'}, ReadOutcome),
    value(ReadOutcome, Read),
    close_ws(Registry, Root),
    assert_text(Read.content, 'hello'),
    assertion(Read.size == 5).

test(read_missing_file_is_an_error) :-
    open_ws(Registry, Root),
    invoke(Registry, workspace_read, _{path:'nope.txt'}, Outcome),
    assert_failed(Outcome),
    close_ws(Registry, Root).

test(apply_unified_diff_to_existing_file) :-
    open_ws(Registry, Root),
    invoke(Registry, workspace_write, _{path:'f.txt', content:'one\ntwo\nthree'}, _),
    atom_string('@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three', DiffAtom),
    invoke(Registry, workspace_diff, _{path:'f.txt', diff:DiffAtom}, DiffOutcome),
    value(DiffOutcome, _),
    print(d=DiffOutcome), nl,
    invoke(Registry, workspace_read, _{path:'f.txt'}, ReadOutcome),
    value(ReadOutcome, Read),
    close_ws(Registry, Root),
    assert_text(Read.content, 'one\nTWO\nthree').

test(diff_with_wrong_context_fails_without_writing) :-
    open_ws(Registry, Root),
    invoke(Registry, workspace_write, _{path:'f.txt', content:'one\ntwo'}, _),
    atom_string('@@ -1,2 +1,2 @@\n one\n-THREE\n+four', DiffAtom),
    invoke(Registry, workspace_diff, _{path:'f.txt', diff:DiffAtom}, Outcome),
    assert_failed(Outcome),
    invoke(Registry, workspace_read, _{path:'f.txt'}, ReadOutcome),
    value(ReadOutcome, Read),
    close_ws(Registry, Root),
    assert_text(Read.content, 'one\ntwo').

test(bash_runs_argv_without_a_shell) :-
    open_ws(Registry, Root),
    invoke(Registry, workspace_bash,
           _{argv:[echo, 'hello world']}, Outcome),
    value(Outcome, Result),
    close_ws(Registry, Root),
    assertion(Result.status == 0),
    assert_text(Result.stdout, 'hello world').

test(bash_rejects_a_non_argv_payload) :-
    open_ws(Registry, Root),
    invoke(Registry, workspace_bash, _{argv:'echo hi'}, Outcome),
    assert_failed(Outcome),
    close_ws(Registry, Root).

git_init(Root) :-
    rlm_rig_workspace:ws_run(Root, ['git', init, '--quiet'], 5000, _).

test(git_status_runs_in_the_root) :-
    open_ws(Registry, Root),
    git_init(Root),
    invoke(Registry, workspace_git, _{argv:[status, '--short']}, Outcome),
    value(Outcome, Result),
    close_ws(Registry, Root),
    assertion(Result.status == 0).

test(git_rejects_unknown_subcommand) :-
    open_ws(Registry, Root),
    invoke(Registry, workspace_git, _{argv:[push, origin, main]}, Outcome),
    assert_failed(Outcome),
    close_ws(Registry, Root).

:- end_tests(rlm_rig_workspace).
