:- module(rlm_rig_provider,
          [ rlm_rig_provider_ready/0,
            nano_gpt_provider/1,
            nano_gpt_endpoint/1,
            nano_gpt_model/1
          ]).

/** <module> NanoGPT as the rig's only model provider

Trusted host configuration, not core runtime. The rig lane talks to exactly
one endpoint and one credential source, so a failed provider is a diagnostic
instead of a fallback chain.

    nano_gpt_provider(Provider)

builds an OpenAI-compatible provider on `https://api.nano-gpt.com/api/v1`
with credential `env('NANOGPT_API_KEY')`. The credential is resolved only while
executing a request and is never returned in results or traces.
*/

:- use_module(rlm_chain, [openai_compatible_provider/4]).

rlm_rig_provider_ready.

nano_gpt_endpoint('https://api.nano-gpt.com/api/v1/chat/completions').

nano_gpt_model('z-ai/glm-5.3-uncensored').

nano_gpt_provider(Provider) :-
    nano_gpt_endpoint(Endpoint),
    nano_gpt_model(Model),
    openai_compatible_provider(Endpoint, env('NANOGPT_API_KEY'), Model,
                               Provider0),
    Provider = Provider0.
