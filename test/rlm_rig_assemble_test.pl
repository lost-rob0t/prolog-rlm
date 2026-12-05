:- begin_tests(rlm_rig_assemble).

:- use_module(library(lists), [memberchk/2]).
:- use_module('../prolog/rlm_rig_assemble').
:- use_module('../prolog/rlm_tool').

test(rejects_a_missing_root) :-
    rig_assemble(_{root:'/definitely/not/here'}, none, Outcome),
    Outcome = error(Error),
    get_dict(reason, Error, invalid_root).

test(assembles_tools_capabilities_and_checks) :-
    catch(make_directory('/tmp/rlm-rig-assemble'), _, true),
    rig_assemble(_{root:'/tmp/rlm-rig-assemble'}, Assembly, Outcome),
    Outcome = ok(assembly_ready),
    get_dict(capabilities, Assembly, Caps),
    get_dict(tools, Assembly, Tools),
    get_dict(checks, Assembly, Checks),
    assertion(memberchk(tool(web_render), Caps)),
    assertion(memberchk(tool(workspace_bash), Caps)),
    assertion(memberchk(action_landed, Checks)),
    tool_lookup(Tools, workspace_git, Lookup),
    Lookup = ok(Schema),
    assertion(Schema.effect == repository_mutation),
    tool_registry_destroy(Tools).

test(assembly_can_skip_experts) :-
    catch(make_directory('/tmp/rlm-rig-assemble2'), _, true),
    rig_assemble(_{root:'/tmp/rlm-rig-assemble2', experts:false}, Assembly,
                 Outcome),
    Outcome = ok(assembly_ready),
    get_dict(experts, Assembly, none),
    get_dict(tools, Assembly, Tools),
    tool_registry_destroy(Tools).

test(checks_are_the_verification_loop) :-
    catch(make_directory('/tmp/rlm-rig-assemble3'), _, true),
    rig_assemble(_{root:'/tmp/rlm-rig-assemble3'}, Assembly, ok(assembly_ready)),
    rig_assemble_checks(Assembly, Checks),
    assertion(Checks == [render_reachable, account_alive, action_landed,
                         evidence_recorded]),
    get_dict(tools, Assembly, Tools),
    tool_registry_destroy(Tools).

:- end_tests(rlm_rig_assemble).
