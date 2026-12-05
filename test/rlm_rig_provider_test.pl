:- begin_tests(rlm_rig_provider).

:- use_module('../prolog/rlm_rig_provider').
:- use_module('../prolog/rlm_chain').

test(provider_is_openai_compatible_and_credential_is_referenced) :-
    nano_gpt_provider(Provider),
    Provider = provider(openai_compatible, Options),
    memberchk(endpoint('https://api.nano-gpt.com/api/v1/chat/completions'), Options),
    memberchk(credential(env('NANOGPT_API_KEY')), Options),
    memberchk(model(_), Options).

test(model_is_pinned) :-
    nano_gpt_model(Model),
    assertion(atom(Model)),
    assertion(Model == 'z-ai/glm-5.3-uncensored').

test(no_other_provider_is_configured) :-
    nano_gpt_provider(Provider),
    Provider = provider(Class, _),
    assertion(Class == openai_compatible).

:- end_tests(rlm_rig_provider).
