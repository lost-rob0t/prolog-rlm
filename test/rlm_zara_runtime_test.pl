:- begin_tests(rlm_zara_runtime).

:- use_module('../prolog/rlm_zara_runtime').

test(descriptor_is_backend_neutral_machine_contract) :-
    zara_runtime_descriptor(Descriptor),
    assertion(Descriptor.id == "prolog-rlm"),
    assertion(Descriptor.protocol == "ZARA-RUNTIME/1"),
    assertion(Descriptor.provenance == "prolog-rlm:local"),
    assertion(Descriptor.locality == "local_sidecar"),
    assertion(Descriptor.transport == "loopback_http"),
    assertion(Descriptor.provider_control == "runtime"),
    assertion(Descriptor.model_control == "runtime"),
    assertion(Descriptor.supports_cancel == true),
    assertion(Descriptor.supports_streaming == true).

test(health_does_not_claim_provider_credential_readiness) :-
    zara_runtime_health(Health),
    assertion(Health.runtime_id == "prolog-rlm"),
    assertion(Health.available == true),
    assertion(Health.health == "ready").

test(valid_request_id_survives_machine_boundary) :-
    rlm_zara_runtime:normalize_identifier(request_id, "not-active", RequestId),
    assertion(RequestId == "not-active").

test(control_character_request_id_fails_closed,
     [throws(zara_runtime_fault(invalid_identifier(request_id)))]) :-
    rlm_zara_runtime:normalize_identifier(request_id, "bad\nrequest", _).

test(wrapped_runtime_fault_projects_to_typed_invalid_request) :-
    rlm_zara_runtime:error_kind(
        error(zara_runtime_fault(invalid_budget(max_tokens)), context(test, bridge)),
        Kind,
        Message
    ),
    assertion(Kind == "invalid_request"),
    assertion(Message == "runtime request is invalid").

test(optional_product_profiles_are_advertised_without_changing_runtime_identity) :-
    setup_call_cleanup(
        zara_runtime_set_profiles(["agentprolog"]),
        ( zara_runtime_descriptor(Descriptor),
          assertion(Descriptor.id == "prolog-rlm"),
          assertion(Descriptor.profiles == ["agentprolog"])
        ),
        zara_runtime_set_profiles([])
    ).

test(invalid_product_profile_fails_closed,
     [throws(zara_runtime_fault(invalid_profile("Agent Prolog")))]) :-
    zara_runtime_set_profiles(["Agent Prolog"]).

test(duplicate_product_profile_fails_closed,
     [throws(zara_runtime_fault(duplicate_profile))]) :-
    zara_runtime_set_profiles(["agentprolog", "agentprolog"]).

test(incompatible_protocol_fails_closed_without_execution) :-
    Request = _{
        protocol:"ZARA-RUNTIME/99",
        request_id:"bad-protocol",
        mode:"direct",
        prompt:"must not execute"
    },
    zara_runtime_execute(Request, Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "incompatible_protocol").

test(unsupported_mode_fails_before_provider_execution) :-
    Request = _{
        protocol:"ZARA-RUNTIME/1",
        request_id:"bad-mode",
        mode:"ambient_python",
        prompt:"must not execute"
    },
    zara_runtime_execute(Request, Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "invalid_request").

test(literal_provider_secret_is_rejected_and_redacted) :-
    Secret = "TOP-SECRET-MUST-NOT-LEAK",
    Request = _{
        protocol:"ZARA-RUNTIME/1",
        request_id:"literal-secret",
        mode:"direct",
        prompt:"must not execute",
        provider:_{
            kind:"openai-compatible",
            endpoint:"http://localhost:1/v1/chat/completions",
            model:"fixture",
            api_key:Secret
        }
    },
    zara_runtime_execute(Request, Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "invalid_request"),
    term_string(Reply, Rendered),
    assertion(\+ sub_string(Rendered, _, _, _, Secret)).

test(unbounded_budget_is_rejected_before_execution) :-
    Request = _{
        protocol:"ZARA-RUNTIME/1",
        request_id:"huge-budget",
        mode:"direct",
        prompt:"must not execute",
        budgets:_{max_tokens:999999999}
    },
    zara_runtime_execute(Request, Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "invalid_request").

test(messages_are_accepted_as_normalized_host_context_until_provider_stage) :-
    Request = _{
        protocol:"ZARA-RUNTIME/1",
        request_id:"messages-invalid-provider",
        mode:"direct",
        messages:[
            _{role:"system", content:"bounded system"},
            _{role:"user", content:"bounded question"}
        ],
        provider:_{kind:"unsupported"}
    },
    zara_runtime_execute(Request, Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "invalid_request").

test(cancel_unknown_request_is_idempotent_not_found) :-
    zara_runtime_cancel("not-active", Reply),
    assertion(Reply.protocol == "ZARA-RUNTIME/1"),
    assertion(Reply.status == "not_found"),
    assertion(Reply.found == false).

test(cancel_identifier_rejects_control_characters) :-
    zara_runtime_cancel("bad\nrequest", Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "invalid_request").

test(completed_outcome_does_not_project_raw_runtime_result) :-
    Secret = "RAW-PROVIDER-SECRET-MUST-NOT-CROSS",
    Outcome = ok(_{
        response:_{
            text:"safe answer",
            provider_payload:_{authorization:Secret}
        }
    }),
    rlm_zara_runtime:project_outcome("redacted-complete", direct, Outcome, Reply),
    assertion(Reply.status == "completed"),
    assertion(Reply.text == "safe answer"),
    assertion(\+ get_dict(result, Reply, _)),
    term_string(Reply, Rendered),
    assertion(\+ sub_string(Rendered, _, _, _, Secret)).

test(failed_outcome_does_not_project_raw_runtime_error) :-
    Secret = "RAW-ERROR-SECRET-MUST-NOT-CROSS",
    Outcome = error(_{kind:provider_error, authorization:Secret}),
    rlm_zara_runtime:project_outcome("redacted-failure", direct, Outcome, Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "runtime_error"),
    assertion(\+ get_dict(detail, Reply.error, _)),
    term_string(Reply, Rendered),
    assertion(\+ sub_string(Rendered, _, _, _, Secret)).

test(invalid_outcome_does_not_project_raw_runtime_payload) :-
    Secret = "RAW-INVALID-OUTCOME-SECRET-MUST-NOT-CROSS",
    Outcome = _{unexpected:_{provider_payload:_{authorization:Secret}}},
    rlm_zara_runtime:project_outcome("redacted-invalid", direct, Outcome, Reply),
    assertion(Reply.status == "failed"),
    assertion(Reply.error.kind == "runtime_error"),
    assertion(\+ get_dict(detail, Reply.error, _)),
    term_string(Reply, Rendered),
    assertion(\+ sub_string(Rendered, _, _, _, Secret)).

/* Uploaded context documents (Zara file uploads) ----------------------- */

test(descriptor_advertises_context_documents_support) :-
    zara_runtime_descriptor(Descriptor),
    assertion(Descriptor.get(supports_context_documents) == true),
    assertion(memberchk("context.documents", Descriptor.get(capabilities))).

test(context_documents_render_as_named_opaque_blocks) :-
    rlm_zara_runtime:request_context(
        _{inline_context:"system line",
          context_documents:[_{name:"notes.txt", content:"alpha"},
                             _{name:"log.md", content:"beta"}]},
        Context),
    assertion(once(sub_string(Context, _, _, _, "system line"))),
    assertion(once(sub_string(Context, _, _, _,
                              '<<<zara-document name="notes.txt">>>'))),
    assertion(once(sub_string(Context, _, _, _,
                              '<<<zara-document name="log.md">>>'))),
    assertion(once(sub_string(Context, _, _, _, "alpha"))),
    assertion(once(sub_string(Context, _, _, _, "beta"))),
    assertion(once(sub_string(Context, _, _, _, "<<</zara-document>>>"))).

test(inline_context_without_documents_is_unchanged) :-
    rlm_zara_runtime:request_context(_{inline_context:"only"}, Context),
    assertion(Context == "only"),
    rlm_zara_runtime:request_context(_{}, Empty),
    assertion(Empty == ""),
    rlm_zara_runtime:request_context(_{context_documents:[]}, StillEmpty),
    assertion(StillEmpty == "").

test(too_many_documents_fail_closed,
     [throws(zara_runtime_fault(invalid_context_documents))]) :-
    too_many_documents(Documents),
    rlm_zara_runtime:request_context(_{context_documents:Documents}, _).

test(oversized_document_content_fail_closed,
     [throws(zara_runtime_fault(invalid_context_documents))]) :-
    uniform_text(131073, Oversized),
    rlm_zara_runtime:request_context(
        _{context_documents:[_{name:"big.txt", content:Oversized}]}, _).

test(document_name_marker_injection_fail_closed,
     [throws(zara_runtime_fault(invalid_context_documents))]) :-
    rlm_zara_runtime:request_context(
        _{context_documents:[_{name:"evil>>>x", content:"c"}]}, _).

test(document_name_control_character_fail_closed,
     [throws(zara_runtime_fault(invalid_context_documents))]) :-
    rlm_zara_runtime:request_context(
        _{context_documents:[_{name:"evil\nname", content:"c"}]}, _).

test(document_without_name_or_content_fail_closed,
     [throws(zara_runtime_fault(invalid_context_documents))]) :-
    rlm_zara_runtime:request_context(_{context_documents:[_{content:"c"}]}, _).

test(non_dict_document_fail_closed,
     [throws(zara_runtime_fault(invalid_context_documents))]) :-
    rlm_zara_runtime:request_context(_{context_documents:["not-a-document"]}, _).

test(combined_context_size_fail_closed,
     [throws(zara_runtime_fault(context_size_exceeded))]) :-
    uniform_text(131072, Big),
    rlm_zara_runtime:request_context(
        _{inline_context:"system",
          context_documents:[_{name:"a.txt", content:Big},
                             _{name:"b.txt", content:Big}]},
        _).

test(combined_context_size_boundary_is_accepted) :-
    uniform_text(131072, Big),
    rlm_zara_runtime:request_context(
        _{context_documents:[_{name:"a.txt", content:Big},
                             _{name:"b.txt", content:Big}]},
        Context),
    assertion(once(sub_string(Context, _, _, _, "<<</zara-document>>>"))).

/* Streaming generation events ------------------------------------------ */

streaming_request(RequestId, Request) :-
    Request = _{
        protocol:"ZARA-RUNTIME/1",
        request_id:RequestId,
        mode:"rlm",
        prompt:"stream this",
        inline_context:"system",
        stream:true,
        provider:_{
            kind:"openai_compatible",
            endpoint:"http://127.0.0.1:1/v1/chat/completions",
            model:"fixture",
            no_credential:true
        }
    }.

test(descriptor_advertises_streaming_support) :-
    zara_runtime_descriptor(Descriptor),
    assertion(Descriptor.get(supports_streaming) == true),
    assertion(memberchk("generation.stream", Descriptor.get(capabilities))).

test(streaming_handshake_is_immediate_and_events_show_terminal_failure) :-
    streaming_request("stream-e2e-1", Request),
    zara_runtime_execute(Request, Handshake),
    assertion(Handshake.get(status) == "streaming"),
    assertion(Handshake.get(request_id) == "stream-e2e-1"),
    rlm_zara_runtime:zara_stream_await("stream-e2e-1"),
    zara_runtime_events("stream-e2e-1", 0, Events2),
    assertion(Events2.get(status) == "failed"),
    assertion(Events2.get(reply).get(error).get(kind) == "runtime_error").

test(streaming_rejects_invalid_provider_at_handshake) :-
    rlm_zara_runtime:zara_stream_reset,
    streaming_request("stream-e2e-4", Request0),
    Request = Request0.put(_{provider:_{kind:"unsupported"}}),
    zara_runtime_execute(Request, Reply),
    assertion(Reply.get(status) == "failed"),
    assertion(Reply.get(error).get(kind) == "invalid_request"),
    zara_runtime_events("stream-e2e-4", 0, Events),
    assertion(Events.get(status) == "not_found").

test(stream_events_after_cursor_only_returns_newer_events) :-
    rlm_zara_runtime:zara_stream_reset,
    streaming_request("stream-e2e-2", Request),
    zara_runtime_execute(Request, Handshake),
    assertion(Handshake.get(status) == "streaming"),
    rlm_zara_runtime:zara_stream_emit("stream-e2e-2",
        stream_message{call:stream_call{operation:model, depth:0, seq:1},
                       phase:started, role:"assistant"}),
    rlm_zara_runtime:zara_stream_emit("stream-e2e-2",
        stream_message{call:stream_call{operation:model, depth:0, seq:2},
                       phase:delta, text:"hel"}),
    rlm_zara_runtime:zara_stream_emit("stream-e2e-2",
        stream_message{call:stream_call{operation:model, depth:1, seq:3},
                       phase:delta, text:"hidden-recursive"}),
    zara_runtime_events("stream-e2e-2", 0, Events0),
    assertion(length(Events0.get(events), 2)),
    Events0.get(events) = [First, Second],
    assertion(First.get(type) == "started"),
    assertion(Second.get(type) == "delta"),
    assertion(Second.get(text) == "hel"),
    zara_runtime_events("stream-e2e-2", 2, Events1),
    assertion(Events1.get(events) == []).

test(stream_events_unknown_request_fails_closed) :-
    zara_runtime_events("no-such-stream", 0, Events),
    assertion(Events.get(status) == "not_found").

test(stream_events_invalid_cursor_fails_closed) :-
    catch(rlm_zara_runtime:zara_runtime_events("no-such-stream", -1, _),
          zara_runtime_fault(invalid_identifier(cursor)),
          true),
    catch(rlm_zara_runtime:zara_runtime_events("x", not_a_number, _),
          zara_runtime_fault(invalid_identifier(cursor)),
          true).

test(streaming_request_rejects_duplicate_id) :-
    rlm_zara_runtime:zara_stream_reset,
    streaming_request("stream-e2e-3", Request),
    zara_runtime_execute(Request, _),
    zara_runtime_execute(Request, Reply2),
    assertion(Reply2.get(status) == "failed"),
    assertion(Reply2.get(error).get(kind) == "invalid_request").

too_many_documents(Documents) :-
    findall(Document,
            ( between(1, 17, Index),
              format(string(Name), 'doc-~d', [Index]),
              Document = _{name:Name, content:"c"}
            ),
            Documents).

uniform_text(Length, Text) :-
    length(Units, Length),
    maplist(=(0'a), Units),
    atom_codes(Text, Units).

:- end_tests(rlm_zara_runtime).
