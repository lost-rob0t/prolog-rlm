:- module(rlm_rig_web_tool,
          [ rlm_rig_web_tool_ready/0,
            rig_register_render_tool/2,
            rig_render_tool_schema/1,
            render_preflight/3,
            render_execute/2
          ]).

/** <module> `web_render` as an ordinary, capability-gated read tool

Registration makes the tool discoverable; it grants no capability. Invocation
goes through the same schema validation, capability authorization and authority
mediation as every other tool. Only allowlisted http/https hosts are reachable,
and a failed render returns closed `render_result` data with empty text.
*/

:- use_module(library(lists), [memberchk/2]).
:- use_module(rlm_tool).
:- use_module(rlm_rig_http).
:- use_module(rlm_rig_render_text).

rlm_rig_web_tool_ready.

rig_render_tool_schema(
    tool_schema{
        name:web_render,
        description:"Render an allowlisted page and return its visible text",
        capability:tool(web_render),
        effect:read,
        arguments:_{type:object,
                    required:[url],
                    additional_properties:false,
                    properties:_{url:_{type:string},
                                  selector:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:25.0, max_output_bytes:8388608}
    }).

%!  rig_register_render_tool(+Registry, -Outcome) is det.
rig_register_render_tool(Registry, Outcome) :-
    rig_render_tool_schema(Schema),
    tool_register(Registry, Schema,
                  tool_handler(rlm_rig_web_tool:render_preflight,
                               rlm_rig_web_tool:render_execute),
                  Outcome).

render_preflight(Args0, Args, operation_details{}) :-
    must_be(dict, Args0),
    dict_pairs(Args0, _, Pairs),
    forall(member(Key-_, Pairs), memberchk(Key, [url, selector])),
    get_dict(url, Args0, URL0),
    url_text(URL0, URL),
    render_validate(URL, ok(_)),
    put_dict(url, Args0, URL, Args).

url_text(Value, Text) :-
    ( atom(Value) -> Text = Value
    ; string(Value) -> atom_string(Text, Value)
    ; throw(rig_render_error{reason:invalid_url, value:Value})
    ).

render_execute(Args, Result) :-
    URL = Args.url,
    rig_render_transport(render, Transport),
    call(Transport, URL, _{}, Rendered),
    render_result_of(Rendered, URL, Result).

render_result_of(rendered{url:URL, status:Status, body:Body}, _,
                 render_result{url:URL, status:Status, text:Text}) :-
    !,
    (   atom(Body)
    ->  rig_visible_text(Body, Text)
    ;   Text = ''
    ).
render_result_of(failed{url:URL, status:Status}, _,
                 render_result{url:URL, status:Status, text:''}).
