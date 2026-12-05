:- module(rlm_rig_assemble,
          [ rlm_rig_assemble_ready/0,
            rig_assemble/3,
            rig_assemble_checks/2
          ]).

/** <module> One-call assembly of the rig workspace

A host (AgentProlog, a rig runner, a REPL) asks for "the rig tools" and gets
every previous capability in one place: the web render tool, the five
workspace tools, the rig experts, and the verification probes.

Assembly is not a capability grant. `rig_assemble/3` registers the tools and
experts, returns the exact capability list a caller must pass to
`tool_invoke`, and lists the checks that must succeed before any public action.

    rig_assemble(Options, Assembly, Outcome)
    Options = _{root: Atom, experts: true|false}
    Assembly = assembly{tools: Registry, capabilities: [tool(..)],
                        experts: ExpertRegistry | none, checks: [Check]}

Fail-closed: a bad root, a missing effect store or a refused registration
returns `error(...)` and no caller sees a half-assembled rig.
*/

:- use_module(library(lists), [member/2, memberchk/2]).
:- use_module(rlm_tool).
:- use_module(rlm_expert).
:- use_module(rlm_rig_web_tool).
:- use_module(rlm_rig_workspace).
:- use_module(rlm_rig_expert).

rlm_rig_assemble_ready.

working_tools([workspace_read, workspace_write, workspace_diff,
               workspace_bash, workspace_git]).

checks([render_reachable, account_alive, action_landed, evidence_recorded]).

%!  rig_assemble(+Options, -Assembly, -Outcome) is det.
rig_assemble(Options, Assembly, Outcome) :-
    (   is_dict(Options),
        get_dict(root, Options, Root)
    ->  true
    ;   Root = none
    ),
    (   atom(Root),
        is_absolute_file_name(Root),
        exists_directory(Root)
    ->  assemble(Root, Options, Assembly, Outcome)
    ;   Outcome = error(rig_assemble_error{reason:invalid_root, root:Root}),
        Assembly = none
    ).

assemble(Root, Options, Assembly, Outcome) :-
    rig_experts_wanted(Options, ExpertsWanted),
    tool_registry_create(Tools),
    rig_register_render_tool(Tools, RenderOutcome),
    register_workspace(RenderOutcome, Tools, Root, ExpertsWanted, Assembly,
                       Outcome).

register_workspace(error(Error), _, _, _, none,
                   error(rig_assemble_error{reason:render_tool,
                                            detail:Error})) :- !.
register_workspace(ok(_), Tools, Root, ExpertsWanted, Assembly, Outcome) :-
    rig_register_workspace_tools(Tools, Root, WorkspaceOutcome),
    register_experts(WorkspaceOutcome, Tools, Root, ExpertsWanted, Assembly,
                     Outcome).

register_experts(error(Error), _, _, _, none,
                 error(rig_assemble_error{reason:workspace_tools,
                                          detail:Error})) :- !.
register_experts(ok(Names), Tools, Root, ExpertsWanted, Assembly, Outcome) :-
    expert_registry_create(expert_registry_options{}, ExpertRegistry),
    (   ExpertsWanted == true
    ->  rig_register_experts(ExpertRegistry, ExpertOutcome)
    ;   ExpertOutcome = ok([])
    ),
    finalize_assembly(ExpertOutcome, Names, Tools, Root, ExpertsWanted,
                      ExpertRegistry, Assembly, Outcome).

finalize_assembly(error(Error), _, _, _, _, _,
                  none,
                  error(rig_assemble_error{reason:experts,
                                           detail:Error})) :- !.
finalize_assembly(ok(ExpertIds), Names, Tools, Root, ExpertsWanted,
                  ExpertRegistry, Assembly, Outcome) :-
    maplist(tool_capability, Names, NameCaps),
    Capabilities = [tool(web_render)|NameCaps],
    Checks = [render_reachable, account_alive, action_landed, evidence_recorded],
    (   ExpertsWanted == true
    ->  ExpertField = ExpertRegistry
    ;   ExpertField = none
    ),
    Assembly = assembly{tools:Tools,
                        capabilities:Capabilities,
                        experts:ExpertField,
                        expert_ids:ExpertIds,
                        root:Root,
                        checks:Checks},
    Outcome = ok(assembly_ready).

tool_capability(Name, tool(Name)).

rig_experts_wanted(Options, Wanted) :-
    (   is_dict(Options), get_dict(experts, Options, Given)
    ->  Wanted = Given
    ;   Wanted = true
    ).

%!  rig_assemble_checks(+Assembly, -Checks) is det.
rig_assemble_checks(Assembly, Checks) :-
    (   is_dict(Assembly), get_dict(checks, Assembly, Checks)
    ->  true
    ;   Checks = []
    ).
