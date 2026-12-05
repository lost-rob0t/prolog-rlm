:- begin_tests(rlm_rig_cli).

:- use_module(library(process)).

run_rig_cli(Args, Exit, Output) :-
    process_create(path(swipl),
                   ['-q', '-s', 'bin/rig-assemble.pl', '--' | Args],
                   [stdout(pipe(Out, [encoding(utf8)])),
                    stderr(pipe(_Err, [encoding(utf8)])),
                    process(Pid)]),
    read_string(Out, "", "", _Sep, Output),
    process_wait(Pid, Status, [timeout(60)]),
    ( Status = exit(Code) -> Exit = Code ; Exit = Status ).

test(cli_emits_a_ready_assembly) :-
    catch(make_directory('/tmp/rlm-rig-cli-test'), _, true),
    run_rig_cli(['/tmp/rlm-rig-cli-test'], Exit, Output),
    assertion(Exit == 0),
    string(Output),
    sub_string(Output, _, _, _, '"status":"ready"'),
    sub_string(Output, _, _, _, 'env(NANOGPT_API_KEY)'),
    sub_string(Output, _, _, _, 'workspace_bash'),
    sub_string(Output, _, _, _, 'action_landed').

test(cli_rejects_a_missing_root) :-
    run_rig_cli(['/tmp/rlm-rig-cli-missing-root'], Exit, _Output),
    assertion(Exit == 3).

test(cli_usage_without_root) :-
    process_create(path(swipl), ['-q', '-s', 'bin/rig-assemble.pl'],
                   [stdout(pipe(_Out, [encoding(utf8)])),
                    stderr(pipe(_Err, [encoding(utf8)])),
                    process(Pid)]),
    process_wait(Pid, Status, [timeout(60)]),
    (   Status = exit(Exit)
    ->  assertion(Exit == 2)
    ;   assertion(Status == exit(2))
    ).

:- end_tests(rlm_rig_cli).
