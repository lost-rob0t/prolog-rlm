:- module(rlm_zara_runtime,
          [ zara_runtime_protocol/1,
            zara_runtime_descriptor/1,
            zara_runtime_health/1,
            zara_runtime_execute/2,
            zara_runtime_cancel/2,
            zara_runtime_events/3,
            zara_runtime_set_profiles/1,
            zara_runtime_server_start/1,
            zara_runtime_server_stop/0
          ]).

/** <module> ZARA-RUNTIME/1 adapter for Prolog-RLM

This module is a transport adapter over the public Prolog-RLM runtime.  It does
not own a second planner/provider/tool stack.  The HTTP facade binds to
localhost only and accepts provider credentials by environment-variable name;
literal secrets are never accepted on the wire.

The first bridge slice is buffered HTTP plus request cancellation.  The
descriptor therefore reports streaming=false until the ordered event/SSE
surface is implemented and tested.
*/

:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_json)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(apply)).
:- use_module(library(lists)).
:- use_module(rlm).
:- use_module(rlm_async).
:- use_module(rlm_chain,
              [ openrouter_provider/2,
                openai_compatible_provider/4,
                default_openrouter_model/1
              ]).

:- dynamic zara_server_port/1.
:- dynamic zara_request_token/2.
:- dynamic zara_runtime_profile/1.
:- dynamic zara_stream_status/3.
:- dynamic zara_stream_event/3.
:- dynamic zara_stream_future/2.
:- dynamic zara_stream_finished/2.

:- http_handler(root('zara-runtime/v1/discover'),
                zara_discover_handler,
                [method(get)]).
:- http_handler(root('zara-runtime/v1/health'),
                zara_health_handler,
                [method(get)]).
:- http_handler(root('zara-runtime/v1/generate'),
                zara_generate_handler,
                [method(post)]).
:- http_handler(root('zara-runtime/v1/cancel'),
                zara_cancel_handler,
                [method(post)]).
:- http_handler(root('zara-runtime/v1/events'),
                zara_events_handler,
                [method(post)]).

zara_stream_max_events(4096).
zara_stream_max_active(8).
zara_stream_terminal_ttl(60.0).

zara_runtime_protocol("ZARA-RUNTIME/1").

zara_runtime_descriptor(Descriptor) :-
    rlm:rlm_version(Version0),
    text_string(Version0, Version),
    zara_runtime_protocol(Protocol),
    findall(Profile, zara_runtime_profile(Profile), Profiles),
    Descriptor = _{
        id:"prolog-rlm",
        display_name:"Prolog-RLM",
        protocol:Protocol,
        runtime_version:Version,
        implementation_version:Version,
        installed:true,
        available:true,
        health:"ready",
        locality:"local_sidecar",
        transport:"loopback_http",
        capabilities:["direct", "rlm", "context.inline", "context.documents",
                      "generation.stream", "cancel", "trace"],
        profiles:Profiles,
        provider_control:"runtime",
        model_control:"runtime",
        supports_streaming:true,
        supports_cancel:true,
        supports_context_documents:true,
        supports_context_handles:false,
        supports_host_tools:false,
        provenance:"prolog-rlm:local"
    }.

zara_runtime_health(Health) :-
    zara_runtime_descriptor(Descriptor),
    Health = _{
        protocol:Descriptor.protocol,
        runtime_id:Descriptor.id,
        health:Descriptor.health,
        available:Descriptor.available
    }.

zara_runtime_execute(Request, Reply) :-
    catch(zara_runtime_execute_(Request, Reply),
          Error,
          zara_exception_reply(Request, Error, Reply)).

zara_runtime_execute_(Request, Reply) :-
    require_request_dict(Request),
    require_protocol(Request),
    (   get_dict(stream, Request, true)
    ->  zara_stream_execute_(Request, Reply)
    ;   zara_buffered_execute_(Request, Reply)
    ).

zara_buffered_execute_(Request, Reply) :-
    request_id(Request, RequestId),
    request_mode(Request, Mode),
    request_prompt(Request, Prompt),
    request_context(Request, Context),
    request_provider(Request, ProviderName, Provider),
    request_budget(Request, Budget, MaxTokens),
    rlm:rlm_cancellation_token(Token),
    setup_call_cleanup(
        register_request(RequestId, Token),
        execute_mode(Mode,
                     RequestId,
                     Prompt,
                     Context,
                     ProviderName,
                     Provider,
                     Budget,
                     MaxTokens,
                     Token,
                     Reply),
        unregister_request(RequestId, Token)).

/* Streaming generation: the handshake returns immediately, the RLM
   executes on a scheduler worker, and text deltas from the depth-0 model
   call are delivered through the bounded cursor-polled events route.
   Streaming applies to rlm mode; direct stays buffered. */
zara_stream_execute_(Request, Handshake) :-
    request_id(Request, RequestId),
    request_mode(Request, Mode),
    (   Mode == rlm
    ->  true
    ;   throw(zara_runtime_fault(unsupported_mode(Mode)))
    ),
    request_prompt(Request, Prompt),
    request_context(Request, Context),
    request_provider(Request, ProviderName, Provider),
    request_budget(Request, Budget, MaxTokens),
    zara_stream_gc,
    rlm:rlm_cancellation_token(Token),
    register_request(RequestId, Token),
    register_stream(RequestId),
    assertz(zara_stream_status(RequestId, pending, none)),
    rlm_async_submit(
        rlm_zara_runtime:zara_stream_run(RequestId,
                                         Prompt,
                                         Context,
                                         ProviderName,
                                         Provider,
                                         Budget,
                                         MaxTokens,
                                         Token),
        async_metadata{operation:zara_stream,
                       trace_id:RequestId,
                       session_id:none},
        Future),
    assertz(zara_stream_future(RequestId, Future)),
    Handshake = _{
        protocol:"ZARA-RUNTIME/1",
        runtime_id:"prolog-rlm",
        request_id:RequestId,
        status:"streaming"
    }.

register_stream(RequestId) :-
    with_mutex(zara_runtime_streams,
               ( count_active_streams(Count),
                 zara_stream_max_active(Maximum),
                 (   Count >= Maximum
                 ->  unregister_request(RequestId, _),
                     throw(zara_runtime_fault(stream_limit_exceeded))
                 ;   true
                 )
               )).

count_active_streams(Count) :-
    findall(RequestId,
            ( zara_stream_status(RequestId, pending, _),
              \+ zara_stream_finished(RequestId, _)
            ),
            Active),
    length(Active, Count).

count_stream_events(RequestId, Count) :-
    findall(Seq, zara_stream_event(RequestId, Seq, _), Events),
    length(Events, Count).

zara_stream_run(RequestId, Prompt, Context, ProviderName, Provider,
                Budget, MaxTokens, Token, ok(done)) :-
    zara_stream_run_body(RequestId, Prompt, Context, ProviderName, Provider,
                         Budget, MaxTokens, Token).

zara_stream_run_body(RequestId, Prompt, Context, ProviderName, Provider,
                     Budget, MaxTokens, Token) :-
    runtime_options(RequestId,
                    ProviderName,
                    Provider,
                    Budget,
                    MaxTokens,
                    Token,
                    Options0),
    Options = [text_delta_handler(zara_stream_deliver(RequestId))|Options0],
    zara_stream_execute_guarded(RequestId, Prompt, Context, Options, Status, Reply0),
    with_mutex(zara_runtime_streams,
               ( retract(zara_stream_status(RequestId, pending, none)),
                 assertz(zara_stream_status(RequestId, Status, Reply0)),
                 get_time(Now),
                 assertz(zara_stream_finished(RequestId, Now))
               )),
    unregister_request(RequestId, Token).

zara_stream_execute_guarded(RequestId, Prompt, Context, Options, Status, Reply) :-
    catch(( execute_mode_outcome(rlm, Prompt, Context, Options, Outcome),
            project_outcome(RequestId, rlm, Outcome, Reply),
            get_dict(status, Reply, Status)
          ),
          Error,
          ( zara_exception_reply(_{request_id:RequestId}, Error, Reply),
            get_dict(status, Reply, Status)
          )).

/* Delivery happens on the scheduler worker inside the completion pump.
   Failures are swallowed: events are display-only observations and the
   projected reply stays the authoritative outcome. */
zara_stream_deliver(RequestId, Message) :-
    catch(zara_stream_emit(RequestId, Message), _, true).

zara_stream_emit(RequestId, Message) :-
    is_dict(Message),
    get_dict(phase, Message, Phase),
    Phase \== delta,
    phase_event_type(Phase, Type),
    get_dict(call, Message, CallRef),
    get_dict(operation, CallRef, model),
    get_dict(depth, CallRef, 0),
    !,
    zara_stream_append(RequestId, _{type:Type}).

zara_stream_emit(RequestId, Message) :-
    is_dict(Message),
    get_dict(phase, Message, delta),
    get_dict(call, Message, CallRef),
    get_dict(operation, CallRef, model),
    get_dict(depth, CallRef, 0),
    get_dict(text, Message, Text),
    !,
    zara_stream_append(RequestId, _{type:"delta", text:Text}).

zara_stream_emit(_, _).

phase_event_type(started, "started").
phase_event_type(delta, "delta").

zara_stream_append(RequestId, Event0) :-
    with_mutex(zara_runtime_streams,
               ( zara_stream_max_events(Maximum),
                 count_stream_events(RequestId, Count),
                 (   Count >= Maximum
                 ->  true
                 ;   zara_stream_next_seq(RequestId, Seq),
                     put_dict(seq, Event0, Seq, Event),
                     assertz(zara_stream_event(RequestId, Seq, Event))
                 )
               )).

zara_stream_next_seq(RequestId, Seq) :-
    (   retract(zara_stream_seq(RequestId, Last))
    ->  true
    ;   Last = 0
    ),
    Seq is Last + 1,
    assertz(zara_stream_seq(RequestId, Seq)).

/* Cursor-polled events: returns every event newer than the cursor plus
   the current stream status and, once terminal, the authoritative reply. */
zara_runtime_events(RequestId0, After0, Reply) :-
    normalize_identifier(request_id, RequestId0, RequestId),
    stream_cursor(After0, After),
    zara_stream_gc,
    findall(Event,
            (   zara_stream_event(RequestId, Seq, Event),
                Seq > After
            ),
            Events0),
    sort_events_by_seq(Events0, Events),
    (   zara_stream_status(RequestId, Status, Result),
        Status \== pending
    ->  Reply = _{
            protocol:"ZARA-RUNTIME/1",
            runtime_id:"prolog-rlm",
            request_id:RequestId,
            status:Status,
            events:Events,
            reply:Result
        }
    ;   zara_stream_status(RequestId, pending, _)
    ->  Reply = _{
            protocol:"ZARA-RUNTIME/1",
            runtime_id:"prolog-rlm",
            request_id:RequestId,
            status:"pending",
            events:Events
        }
    ;   Reply = _{
            protocol:"ZARA-RUNTIME/1",
            runtime_id:"prolog-rlm",
            request_id:RequestId,
            status:"not_found",
            events:[]
        }
    ).

stream_cursor(After, After) :-
    integer(After),
    After >= 0,
    !.
stream_cursor(_, _) :-
    throw(zara_runtime_fault(invalid_identifier(cursor))).

sort_events_by_seq(Events, Sorted) :-
    tag_by_seq(Events, Tagged),
    keysort(Tagged, Ordered),
    untag_by_seq(Ordered, Sorted).

tag_by_seq([], []).
tag_by_seq([Event|Rest], [Seq-Event|Tagged]) :-
    get_dict(seq, Event, Seq),
    tag_by_seq(Rest, Tagged).
untag_by_seq([], []).
untag_by_seq([_-Event|Rest], [Event|Stripped]) :-
    untag_by_seq(Rest, Stripped).

/* Lazy garbage collection: terminal streams expire after the TTL; the
   events and future records go with them. */
zara_stream_gc :-
    zara_stream_terminal_ttl(Ttl),
    get_time(Now),
    Expiry is Now - Ttl,
    forall(( zara_stream_finished(RequestId, At),
             At =< Expiry
           ),
           expire_stream(RequestId)).

expire_stream(RequestId) :-
    with_mutex(zara_runtime_streams,
               ( retractall(zara_stream_event(RequestId, _, _)),
                 retractall(zara_stream_status(RequestId, _, _)),
                 retractall(zara_stream_seq(RequestId, _)),
                 retractall(zara_stream_finished(RequestId, _)),
                 (   retract(zara_stream_future(RequestId, Future))
                 ->  rlm_async:rlm_future_destroy(Future)
                 ;   true
                 )
               )).

zara_stream_await(RequestId) :-
    (   zara_stream_future(RequestId, Future)
    ->  rlm_async:rlm_future_await(Future, _)
    ;   true
    ).

zara_stream_reset :-
    with_mutex(zara_runtime_streams,
               ( retractall(zara_stream_status(_, _, _)),
                 retractall(zara_stream_event(_, _, _)),
                 retractall(zara_stream_seq(_, _)),
                 retractall(zara_stream_finished(_, _)),
                 forall(retract(zara_stream_future(_, Future)),
                        rlm_async:rlm_future_destroy(Future))
               )).

zara_events_handler(HttpRequest) :-
    catch(( http_read_json_dict(HttpRequest, Body, [value_string_as(string)]),
            get_dict(request_id, Body, RequestId0),
            (   get_dict(after, Body, After0)
            ->  true
            ;   After0 = 0
            ),
            zara_runtime_events(RequestId0, After0, Reply)
          ),
          _,
          Reply = _{
              protocol:"ZARA-RUNTIME/1",
              runtime_id:"prolog-rlm",
              request_id:"unknown",
              status:"failed",
              error:_{kind:"invalid_request",
                      message:"events request is invalid"}
          }),
    reply_json_dict(Reply).

zara_runtime_set_profiles(Profiles0) :-
    (   is_list(Profiles0),
        length(Profiles0, Count),
        Count =< 16
    ->  maplist(normalize_profile, Profiles0, Profiles),
        sort(Profiles, Unique),
        ( length(Unique, Count)
        -> true
        ;  throw(zara_runtime_fault(duplicate_profile))
        ),
        with_mutex(zara_runtime_profiles,
                   ( retractall(zara_runtime_profile(_)),
                     maplist(assert_runtime_profile, Profiles)
                   ))
    ;   throw(zara_runtime_fault(invalid_profiles))
    ).

normalize_profile(Value, Profile) :-
    normalize_identifier(profile, Value, Profile),
    ( valid_runtime_name(Profile)
    -> true
    ;  throw(zara_runtime_fault(invalid_profile(Profile)))
    ).

valid_runtime_name(Text) :-
    string_codes(Text, [First|Rest]),
    runtime_name_start(First),
    maplist(runtime_name_code, Rest).

runtime_name_start(Code) :-
    Code >= 0'a,
    Code =< 0'z,
    !.
runtime_name_start(Code) :-
    Code >= 0'0,
    Code =< 0'9.

runtime_name_code(Code) :-
    runtime_name_start(Code),
    !.
runtime_name_code(0'.).
runtime_name_code(0'_).
runtime_name_code(0'-).

assert_runtime_profile(Profile) :-
    assertz(zara_runtime_profile(Profile)).

zara_runtime_cancel(RequestId0, Reply) :-
    catch(( normalize_identifier(request_id, RequestId0, RequestId),
            cancel_request(RequestId, Reply)
          ),
          _,
          Reply = _{
              protocol:"ZARA-RUNTIME/1",
              runtime_id:"prolog-rlm",
              status:"failed",
              error:_{kind:"invalid_request",
                      message:"request_id is invalid"}
          }).

cancel_request(RequestId, Reply) :-
    with_mutex(zara_runtime_requests,
               ( zara_request_token(RequestId, Token)
               -> Found = true
               ;  Found = false
               )),
    (   Found == true
    ->  rlm:rlm_cancel(Token),
        Reply = _{
            protocol:"ZARA-RUNTIME/1",
            runtime_id:"prolog-rlm",
            request_id:RequestId,
            status:"cancel_requested",
            found:true
        }
    ;   Reply = _{
            protocol:"ZARA-RUNTIME/1",
            runtime_id:"prolog-rlm",
            request_id:RequestId,
            status:"not_found",
            found:false
        }
    ).

zara_runtime_server_start(Port) :-
    with_mutex(zara_runtime_server,
               start_server_locked(Port)).

start_server_locked(Port) :-
    (   zara_server_port(Current)
    ->  Port = Current
    ;   Address = localhost:Port,
        http_server(http_dispatch,
                    [ port(Address),
                      workers(4),
                      timeout(30),
                      keep_alive_timeout(2),
                      silent(true)
                    ]),
        assertz(zara_server_port(Port))
    ).

zara_runtime_server_stop :-
    with_mutex(zara_runtime_server,
               stop_server_locked).

stop_server_locked :-
    (   retract(zara_server_port(Port))
    ->  http_stop_server(Port, [])
    ;   true
    ).

/* HTTP ---------------------------------------------------------------- */

zara_discover_handler(_Request) :-
    zara_runtime_descriptor(Descriptor),
    reply_json_dict(_{runtimes:[Descriptor]}).

zara_health_handler(_Request) :-
    zara_runtime_health(Health),
    reply_json_dict(Health).

zara_generate_handler(HttpRequest) :-
    catch(( http_read_json_dict(HttpRequest, Body,
                                [value_string_as(string)]),
            zara_runtime_execute(Body, Reply)
          ),
          _,
          Reply = _{
              protocol:"ZARA-RUNTIME/1",
              runtime_id:"prolog-rlm",
              status:"failed",
              error:_{kind:"invalid_request",
                      message:"request body is invalid"}
          }),
    reply_json_dict(Reply).

zara_cancel_handler(HttpRequest) :-
    catch(( http_read_json_dict(HttpRequest, Body,
                                [value_string_as(string)]),
            get_dict(request_id, Body, RequestId),
            zara_runtime_cancel(RequestId, Reply)
          ),
          _,
          Reply = _{
              protocol:"ZARA-RUNTIME/1",
              runtime_id:"prolog-rlm",
              status:"failed",
              error:_{kind:"invalid_request",
                      message:"cancel request is invalid"}
          }),
    reply_json_dict(Reply).

/* Execution ----------------------------------------------------------- */

execute_mode(Mode,
             RequestId,
             Prompt,
             Context,
             ProviderName,
             Provider,
             Budget,
             MaxTokens,
             Token,
             Reply) :-
    runtime_options(RequestId,
                    ProviderName,
                    Provider,
                    Budget,
                    MaxTokens,
                    Token,
                    Options),
    execute_mode_outcome(Mode, Prompt, Context, Options, Outcome),
    project_outcome(RequestId, Mode, Outcome, Reply).

execute_mode_outcome(direct, Prompt, _Context, Options, Outcome) :-
    !,
    rlm:llm_query(Prompt, Options, Outcome).
execute_mode_outcome(rlm, Prompt, Context, Options, Outcome) :-
    !,
    rlm:rlm_completion(Prompt, text(Context), Options, Outcome).
execute_mode_outcome(Mode, _, _, _, _) :-
    throw(zara_runtime_fault(unsupported_mode(Mode))).

runtime_options(RequestId,
                ProviderName,
                Provider,
                Budget,
                MaxTokens,
                Token,
                [ provider(Provider),
                  provider_name(ProviderName),
                  planner_max_tokens(MaxTokens),
                  cancel_token(Token),
                  trace_id(RequestId),
                  capabilities([rlm,
                                context(peek),
                                context(search),
                                context(slice),
                                model(ProviderName)]),
                  child_capabilities([model(ProviderName)]),
                  budget(Budget)
                ]).

project_outcome(RequestId, Mode, ok(Result), Reply) :-
    !,
    outcome_text(Mode, Result, Text),
    Reply = _{
        protocol:"ZARA-RUNTIME/1",
        runtime_id:"prolog-rlm",
        request_id:RequestId,
        status:"completed",
        text:Text
    }.
project_outcome(RequestId, _Mode, error(_Error), Reply) :-
    !,
    Reply = _{
        protocol:"ZARA-RUNTIME/1",
        runtime_id:"prolog-rlm",
        request_id:RequestId,
        status:"failed",
        error:_{kind:"runtime_error",
                message:"Prolog-RLM did not complete the request"}
    }.
project_outcome(RequestId, _Mode, _Other, Reply) :-
    Reply = _{
        protocol:"ZARA-RUNTIME/1",
        runtime_id:"prolog-rlm",
        request_id:RequestId,
        status:"failed",
        error:_{kind:"runtime_error",
                message:"Prolog-RLM returned an invalid outcome"}
    }.

outcome_text(direct, Result, Text) :-
    is_dict(Result),
    get_dict(response, Result, Response),
    response_text(Response, Text),
    !.
outcome_text(rlm, Result, Text) :-
    is_dict(Result),
    get_dict(value, Result, Value),
    response_text(Value, Text),
    !.
outcome_text(_, _, "").

response_text(Value, Value) :-
    string(Value),
    !.
response_text(Value, Text) :-
    atom(Value),
    !,
    atom_string(Value, Text).
response_text(Value, Text) :-
    is_dict(Value),
    get_dict(text, Value, Text),
    string(Text),
    !.
response_text(Value, Text) :-
    is_dict(Value),
    get_dict(reasoning, Value, Text),
    string(Text).

/* Request validation -------------------------------------------------- */

require_request_dict(Request) :-
    (   is_dict(Request)
    ->  true
    ;   throw(zara_runtime_fault(invalid_request_object))
    ).

require_protocol(Request) :-
    (   get_dict(protocol, Request, Protocol0)
    ->  text_string(Protocol0, Protocol),
        zara_runtime_protocol(Expected),
        ( Protocol == Expected
        -> true
        ;  throw(zara_runtime_fault(incompatible_protocol(Protocol)))
        )
    ;   throw(zara_runtime_fault(missing_field(protocol)))
    ).

request_id(Request, RequestId) :-
    (   get_dict(request_id, Request, RequestId0)
    ->  normalize_identifier(request_id, RequestId0, RequestId)
    ;   throw(zara_runtime_fault(missing_field(request_id)))
    ).

request_mode(Request, Mode) :-
    (   get_dict(mode, Request, Mode0)
    ->  normalize_atom(mode, Mode0, Mode)
    ;   Mode = rlm
    ),
    ( memberchk(Mode, [direct, rlm])
    -> true
    ;  throw(zara_runtime_fault(unsupported_mode(Mode)))
    ).

request_prompt(Request, Prompt) :-
    (   get_dict(prompt, Request, Prompt0)
    ->  bounded_text(prompt, Prompt0, 131072, Prompt)
    ;   get_dict(messages, Request, Messages)
    ->  messages_prompt(Messages, Prompt)
    ;   throw(zara_runtime_fault(missing_field(prompt)))
    ).

messages_prompt(Messages, Prompt) :-
    (   is_list(Messages),
        Messages \== []
    ->  maplist(message_line, Messages, Lines),
        atomics_to_string(Lines, "\n", Prompt0),
        bounded_text(messages, Prompt0, 131072, Prompt)
    ;   throw(zara_runtime_fault(invalid_messages))
    ).

message_line(Message, Line) :-
    is_dict(Message),
    get_dict(role, Message, Role0),
    get_dict(content, Message, Content0),
    normalize_atom(role, Role0, Role),
    memberchk(Role, [system, user, assistant]),
    bounded_text(content, Content0, 65536, Content),
    format(string(Line), '~w: ~s', [Role, Content]),
    !.
message_line(_, _) :-
    throw(zara_runtime_fault(invalid_message)).

request_context(Request, Context) :-
    (   get_dict(inline_context, Request, Context0)
    ->  bounded_text(inline_context, Context0, 262144, Inline)
    ;   Inline = ""
    ),
    request_context_documents(Request, Documents),
    render_context(Inline, Documents, Context).

/* Uploaded context documents arrive as structured name/content pairs and are
   projected into stable opaque blocks.  The RLM model inspects, searches, and
   slices this text; nothing is injected into the prompt.  Names are bounded
   and reject marker or control-character injection; every document and the
   combined context are size-bounded, failing closed. */
request_context_documents(Request, Documents) :-
    (   get_dict(context_documents, Request, Raw)
    ->  (   is_list(Raw),
            length(Raw, Count),
            Count =< 16
        ->  maplist(context_document, Raw, Documents)
        ;   throw(zara_runtime_fault(invalid_context_documents))
        )
    ;   Documents = []
    ).

context_document(Document0, document(Name, Content)) :-
    (   is_dict(Document0),
        get_dict(name, Document0, Name0),
        text_string(Name0, Name),
        string_length(Name, NameLength),
        NameLength > 0,
        NameLength =< 256,
        \+ (   sub_string(Name0, _, _, _, "\"")
           ;   sub_string(Name0, _, _, _, "\n")
           ;   sub_string(Name0, _, _, _, "\r")
           ;   sub_string(Name0, _, _, _, ">>>")
           ),
        get_dict(content, Document0, Content0),
        text_string(Content0, Content),
        string_length(Content, ContentLength),
        ContentLength =< 131072
    ->  true
    ;   throw(zara_runtime_fault(invalid_context_documents))
    ).

render_context(Inline, [], Inline) :-
    !.
render_context(Inline, Documents, Context) :-
    context_length(Inline, 0, Total0),
    foldl(document_length, Documents, Total0, Total),
    (   Total =< 262144
    ->  true
    ;   throw(zara_runtime_fault(context_size_exceeded))
    ),
    maplist(document_block, Documents, Blocks),
    atomics_to_string(Blocks, "\n", DocumentsText),
    (   Inline == ""
    ->  Context = DocumentsText
    ;   atomics_to_string([Inline, DocumentsText], "\n\n", Context)
    ).

context_length(Text, Accum, Length) :-
    string_length(Text, TextLength),
    Length is Accum + TextLength.

document_length(document(_, Content), Accum, Length) :-
    string_length(Content, ContentLength),
    Length is Accum + ContentLength.

document_block(document(Name, Content), Block) :-
    format(string(Block),
           '<<<zara-document name="~w">>>~n~s~n<<</zara-document>>>',
           [Name, Content]).

request_provider(Request, ProviderName, Provider) :-
    (   get_dict(provider, Request, Spec)
    ->  provider_spec(Spec, ProviderName, Provider)
    ;   request_openrouter_model(Request, Model),
        ProviderName = openrouter,
        openrouter_provider(Model, Provider)
    ).

provider_spec(Spec, _, _) :-
    is_dict(Spec),
    ( get_dict(api_key, Spec, _)
    ; get_dict(credential, Spec, _)
    ),
    !,
    throw(zara_runtime_fault(literal_credentials_forbidden)).
provider_spec(Spec, openrouter, Provider) :-
    is_dict(Spec),
    get_dict(kind, Spec, Kind0),
    normalize_atom(provider_kind, Kind0, openrouter),
    !,
    (   get_dict(model, Spec, Model0)
    ->  normalize_atom(model, Model0, Model)
    ;   default_openrouter_model(Model)
    ),
    openrouter_provider(Model, Provider).
provider_spec(Spec, openai_compatible, Provider) :-
    is_dict(Spec),
    get_dict(kind, Spec, Kind0),
    normalize_atom(provider_kind, Kind0, Kind),
    memberchk(Kind, [openai_compatible, 'openai-compatible']),
    !,
    required_provider_atom(Spec, endpoint, Endpoint),
    required_provider_atom(Spec, model, Model),
    provider_credential(Spec, Credential),
    openai_compatible_provider(Endpoint, Credential, Model, Provider).
provider_spec(_, _, _) :-
    throw(zara_runtime_fault(invalid_provider)).

request_openrouter_model(Request, Model) :-
    (   get_dict(model, Request, Model0)
    ->  normalize_atom(model, Model0, Model)
    ;   default_openrouter_model(Model)
    ).

required_provider_atom(Spec, Key, Atom) :-
    (   get_dict(Key, Spec, Value)
    ->  normalize_atom(Key, Value, Atom)
    ;   throw(zara_runtime_fault(missing_provider_field(Key)))
    ).

provider_credential(Spec, none) :-
    get_dict(no_credential, Spec, true),
    !.
provider_credential(Spec, env(Name)) :-
    (   get_dict(credential_env, Spec, Name0)
    ->  normalize_atom(credential_env, Name0, Name),
        valid_env_name(Name)
    ;   Name = 'OPENAI_API_KEY'
    ).

valid_env_name(Name) :-
    atom_chars(Name, [First|Rest]),
    ( char_type(First, alpha) ; First == '_' ),
    maplist(env_char, Rest),
    atom_length(Name, Length),
    Length =< 64,
    !.
valid_env_name(_) :-
    throw(zara_runtime_fault(invalid_credential_env)).

env_char(Char) :-
    char_type(Char, alnum),
    !.
env_char('_').

request_budget(Request, Budget, MaxTokens) :-
    rlm:default_completion_budget(Default),
    (   get_dict(budgets, Request, Requested),
        is_dict(Requested)
    ->  true
    ;   Requested = _{}
    ),
    bounded_budget_integer(Requested,
                           max_tokens,
                           1,
                           Default.max_total_tokens,
                           1024,
                           MaxTokens),
    bounded_budget_integer(Requested,
                           max_output_bytes,
                           1024,
                           Default.max_output_bytes,
                           Default.max_output_bytes,
                           MaxOutputBytes),
    bounded_budget_integer(Requested,
                           max_model_calls,
                           1,
                           Default.max_model_calls,
                           Default.max_model_calls,
                           MaxModelCalls),
    bounded_budget_integer(Requested,
                           max_tool_calls,
                           0,
                           Default.max_tool_calls,
                           Default.max_tool_calls,
                           MaxToolCalls),
    bounded_budget_integer(Requested,
                           max_recursion_depth,
                           0,
                           Default.max_recursion_depth,
                           Default.max_recursion_depth,
                           MaxDepth),
    bounded_wall_time(Requested, Default.time_limit, TimeLimit),
    bounded_cost(Requested, Default.max_cost_usd, MaxCost),
    TotalTokens is min(Default.max_total_tokens, max(512, MaxTokens*4)),
    put_dict(_{
                 max_total_tokens:TotalTokens,
                 max_output_bytes:MaxOutputBytes,
                 max_model_calls:MaxModelCalls,
                 max_tool_calls:MaxToolCalls,
                 max_recursion_depth:MaxDepth,
                 time_limit:TimeLimit,
                 max_cost_usd:MaxCost
             },
             Default,
             Budget).

bounded_budget_integer(Dict, Key, Minimum, Maximum, Default, Value) :-
    (   get_dict(Key, Dict, Requested)
    ->  ( integer(Requested),
          Requested >= Minimum,
          Requested =< Maximum
        -> Value = Requested
        ;  throw(zara_runtime_fault(invalid_budget(Key)))
        )
    ;   Value = Default
    ).

bounded_wall_time(Dict, MaximumSeconds, TimeLimit) :-
    (   get_dict(wall_time_ms, Dict, Milliseconds)
    ->  ( number(Milliseconds),
          Milliseconds > 0,
          Milliseconds =< MaximumSeconds*1000
        -> TimeLimit is Milliseconds/1000.0
        ;  throw(zara_runtime_fault(invalid_budget(wall_time_ms)))
        )
    ;   TimeLimit = MaximumSeconds
    ).

bounded_cost(Dict, Maximum, Cost) :-
    (   get_dict(max_cost_usd, Dict, Requested)
    ->  ( number(Requested),
          Requested >= 0,
          Requested =< Maximum
        -> Cost = Requested
        ;  throw(zara_runtime_fault(invalid_budget(max_cost_usd)))
        )
    ;   Cost = Maximum
    ).

register_request(RequestId, Token) :-
    with_mutex(zara_runtime_requests,
               ( zara_request_token(RequestId, _)
               -> throw(zara_runtime_fault(duplicate_request_id))
               ;  assertz(zara_request_token(RequestId, Token))
               )).

unregister_request(RequestId, Token) :-
    with_mutex(zara_runtime_requests,
               retractall(zara_request_token(RequestId, Token))).

/* Safe projection ----------------------------------------------------- */

zara_exception_reply(Request, Error, Reply) :-
    request_id_or_unknown(Request, RequestId),
    error_kind(Error, Kind, Message),
    Reply = _{
        protocol:"ZARA-RUNTIME/1",
        runtime_id:"prolog-rlm",
        request_id:RequestId,
        status:"failed",
        error:_{kind:Kind, message:Message}
    }.

request_id_or_unknown(Request, RequestId) :-
    is_dict(Request),
    get_dict(request_id, Request, Value),
    catch(normalize_identifier(request_id, Value, RequestId), _, fail),
    !.
request_id_or_unknown(_, "unknown").

error_kind(error(Inner, _Context), Kind, Message) :-
    !,
    error_kind(Inner, Kind, Message).
error_kind(zara_runtime_fault(incompatible_protocol(_)),
           "incompatible_protocol",
           "runtime protocol is incompatible") :- !.
error_kind(zara_runtime_fault(literal_credentials_forbidden),
           "invalid_request",
           "literal provider credentials are forbidden") :- !.
error_kind(zara_runtime_fault(unsupported_mode(_)),
           "invalid_request",
           "runtime mode is unsupported") :- !.
error_kind(zara_runtime_fault(invalid_context_documents),
           "invalid_request",
           "context_documents payload is invalid") :- !.
error_kind(zara_runtime_fault(context_size_exceeded),
           "invalid_request",
           "combined context exceeds the size limit") :- !.
error_kind(zara_runtime_fault(stream_limit_exceeded),
           "invalid_request",
           "too many active streams") :- !.
error_kind(zara_runtime_fault(_),
           "invalid_request",
           "runtime request is invalid") :- !.
error_kind(error(rlm_cancelled(_), _),
           "cancelled",
           "request was cancelled") :- !.
error_kind(rlm_cancelled(_),
           "cancelled",
           "request was cancelled") :- !.
error_kind(time_limit_exceeded,
           "timeout",
           "runtime request timed out") :- !.
error_kind(_, "runtime_error", "Prolog-RLM runtime request failed").

normalize_identifier(Field, Value, Text) :-
    (   text_string(Value, Candidate),
        string_length(Candidate, Length),
        Length > 0,
        Length =< 128,
        string_codes(Candidate, Codes),
        \+ ( member(Code, Codes),
             Code < 32
           )
    ->  Text = Candidate
    ;   throw(zara_runtime_fault(invalid_identifier(Field)))
    ).

normalize_atom(_Field, Value, Atom) :-
    atom(Value),
    !,
    Atom = Value.
normalize_atom(_Field, Value, Atom) :-
    string(Value),
    Value \== "",
    !,
    atom_string(Atom, Value).
normalize_atom(Field, _, _) :-
    throw(zara_runtime_fault(invalid_atom(Field))).

bounded_text(_Field, Value, Maximum, Text) :-
    text_string(Value, Text),
    string_length(Text, Length),
    Length =< Maximum,
    !.
bounded_text(Field, _, _, _) :-
    throw(zara_runtime_fault(invalid_text(Field))).

text_string(Value, Value) :-
    string(Value),
    !.
text_string(Value, Text) :-
    atom(Value),
    !,
    atom_string(Value, Text).
text_string(_, _) :-
    fail.
