:- begin_tests(rlm_rig_skills).

:- use_module(library(filesex), [directory_file_path/3]).

skill_path(Name, Path) :-
    source_file(skill_path(_, _), Source),
    file_directory_name(Source, TestDir),
    directory_file_path(TestDir, '..', Root),
    directory_file_path(Root, 'skills/prolog', SkillDir),
    directory_file_path(SkillDir, Name, Path).

test(skills_are_loadable_facts) :-
    forall(member(Name, ['rig_pace.pl', 'rig_verify.pl', 'rig_psyop.pl',
                         'rig_tools.pl']),
           ( skill_path(Name, Path),
             exists_file(Path),
             read_file_to_string(Path, Text, []),
             sub_atom(Text, _, _, _, 'skill_version(')
           )).

test(rig_verify_verdicts_are_closed) :-
    skill_path('rig_verify.pl', Path),
    consult(Path),
    findall(V, rig_verify_verdict(V, _), Verdicts),
    assertion(Verdicts == [alive, banned, landed, held, inconclusive]),
    assertion(rig_verify_needs_fresh_identity(held)),
    assertion(rig_verify_stops_account(banned)).

test(rig_pace_windows_match_the_operator_rule) :-
    skill_path('rig_pace.pl', Path),
    consult(Path),
    assertion(rig_pace_window(target, 120, 2)),
    assertion(rig_pace_window(identity, 60, 2)),
    assertion(rig_pace_window(global, 120, 1)),
    assertion(rig_pace_gap(120, 3600)).

test(rig_tools_contracts_are_closed) :-
    skill_path('rig_tools.pl', Path),
    consult(Path),
    assertion(rig_tool(workspace_bash, [tool(workspace_bash)], process)),
    assertion(rig_tool_requires_effect_store(workspace_write)),
    \+ rig_tool_requires_effect_store(web_render),
    assertion(rig_tool_git_allowed(status)),
    \+ ( rig_tool_git_allowed(push) ).

test(rig_psyop_focus_is_top_percentile) :-
    skill_path('rig_psyop.pl', Path),
    consult(Path),
    rig_focus_rank([author(a, 5, 0), author(b, 50, 10), author(c, 1, 0)], R),
    assertion(R == [rank(1, b, 70)]),
    assertion(rig_focus_reply(on, b, R, reply(b))),
    assertion(rig_focus_reply(on, a, R, skip(a, outside_focus))).

:- end_tests(rlm_rig_skills).
