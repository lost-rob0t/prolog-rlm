:- begin_tests(rlm_rig_tools).

:- use_module('../prolog/rlm_tool').
:- use_module('../prolog/rlm_rig_web_tool').
:- use_module('../prolog/rlm_rig_http').

:- dynamic test_render/3.

fixture_render(URL, _Options,
               rendered{url:URL, status:200,
                        body:'<div>hello</div><p>below 300k</p>'}).

reset_transport :-
    retractall(rlm_rig_http:rig_render_transport(render, _)).

set_fixture_transport :-
    reset_transport,
    assertz(rlm_rig_http:rig_render_transport(
                render, plunit_rlm_rig_tools:fixture_render)).

restore_transport :-
    reset_transport,
    assertz(rlm_rig_http:rig_render_transport(
                render, rlm_rig_http:render_fetch)).

capabilities([tool(web_render)]).

test(render_schema_is_a_read_tool_with_its_own_capability) :-
    rig_render_tool_schema(Schema),
    assertion(Schema.name == web_render),
    assertion(Schema.capability == tool(web_render)),
    assertion(Schema.effect == read),
    dget(arguments, Schema, Arguments),
    assertion(Arguments.required == [url]).

test(render_tool_registers) :-
    tool_registry_create(Registry),
    rig_register_render_tool(Registry, ok(Descriptor)),
    assertion(Descriptor.name == web_render),
    tool_lookup(Registry, web_render, Lookup),
    Lookup = ok(Stored),
    assertion(Stored.effect == read),
    tool_registry_destroy(Registry).

test(render_tool_refuses_without_capability) :-
    tool_registry_create(Registry),
    rig_register_render_tool(Registry, ok(_)),
    tool_invoke(Registry, [], web_render,
                _{url:"https://www.reddit.com/r/x"}, [], Outcome, _),
    assertion(Outcome \= ok(_)),
    tool_registry_destroy(Registry).

test(render_tool_refuses_non_allowlisted_host) :-
    tool_registry_create(Registry),
    rig_register_render_tool(Registry, ok(_)),
    capabilities(Caps),
    tool_invoke(Registry, Caps, web_render,
                _{url:"https://evil.example/r/x"}, [], Outcome, _),
    assertion(Outcome \= ok(_)),
    tool_registry_destroy(Registry).

test(render_tool_returns_visible_text) :-
    set_fixture_transport,
    tool_registry_create(Registry),
    rig_register_render_tool(Registry, ok(_)),
    capabilities(Caps),
    tool_invoke(Registry, Caps, web_render,
                _{url:"https://www.reddit.com/r/x"}, [], Outcome, _),
    restore_transport,
    tool_registry_destroy(Registry),
    (   Outcome = ok(ToolExecution),
        dget(value, ToolExecution, Result)
    ->  true
    ;   print(actual=Outcome),
        fail
    ),
    assertion(Result.url == 'https://www.reddit.com/r/x'),
    assertion(Result.status == 200),
    assertion(Result.text == 'hello below 300k').

test(preflight_normalizes_string_url) :-
    render_preflight(_{url:"https://www.reddit.com/x"}, Args,
                     operation_details{}),
    assertion(Args.url == 'https://www.reddit.com/x').

dget(Key, Dict, Value) :- get_dict(Key, Dict, Value).

:- end_tests(rlm_rig_tools).
