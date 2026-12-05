#!/usr/bin/env swipl
/** <module> Emit the rig assembly as JSON for a downstream host

Usage:

    swipl -q -s bin/rig-assemble.pl -- /path/to/workspace [--no-experts]

The output is one JSON object holding the capability list, the tool names, the
verification checks and the model provider identity. It contains no secrets and
no absolute paths beyond the root the caller supplied, so a host can store it
as configuration and pass `capabilities` back to `tool_invoke`.

Exit codes: 0 assembled, 2 usage error, 3 assembly error.
*/

:- use_module(library(http/json)).
:- use_module('../prolog/rlm_rig_assemble').
:- use_module('../prolog/rlm_rig_provider').

main(Args) :-
    (   Args = [Root|Rest],
        atom_string(RootAtom, Root)
    ->  (   memberchk('--no-experts', Rest)
        ->  Experts = false
        ;   Experts = true
        ),
        Options = _{root:RootAtom, experts:Experts},
        rig_assemble(Options, Assembly, Outcome),
        emit(Assembly, Outcome)
    ;   format(user_error, "usage: rig-assemble ROOT [--no-experts]~n", []),
        halt(2)
    ).

emit(Assembly, ok(assembly_ready)) :-
    assembly_payload(Assembly, PayloadDict),
    json_write_dict(current_output, PayloadDict, [width(0)]),
    nl,
    cleanup(Assembly),
    halt(0).
emit(none, error(Error)) :-
    format(user_error, "rig assembly failed: ~q~n", [Error]),
    halt(3).

assembly_payload(Assembly, Payload) :-
    get_dict(root, Assembly, Root),
    get_dict(capabilities, Assembly, Capabilities),
    get_dict(checks, Assembly, Checks),
    get_dict(tools, Assembly, Tools),
    tool_lookup_all(Tools, Names),
    maplist(capability_json, Capabilities, CapabilityJSON),
    nano_gpt_model(Model),
    Payload = _{status:"ready",
                root:Root,
                capabilities:CapabilityJSON,
                tools:Names,
                checks:Checks,
                provider:_{class:openai_compatible,
                            endpoint:'https://api.nano-gpt.com/api/v1/chat/completions',
                            model:Model,
                            credential:'env(NANOGPT_API_KEY)'}}.

capability_json(tool(Name), json{kind:tool, name:Name}).

tool_lookup_all(Tools, Names) :-
    rlm_tool:tool_discover(Tools, Schemas),
    maplist(tool_name_of, Schemas, All),
    sort(All, Names).

tool_name_of(Schema, Name) :-
    is_dict(Schema),
    get_dict(name, Schema, Name).

cleanup(Assembly) :-
    (   get_dict(tools, Assembly, Tools)
    ->  catch(rlm_tool:tool_registry_destroy(Tools), _, true)
    ;   true
    ).

:- initialization(main, main).
