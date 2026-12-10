:- set_prolog_flag(on_error, status).
:- initialization(main, main).

:- use_module('../prolog/rlm').
:- use_module('../prolog/rlm_expert_tool', []).
:- use_module('../prolog/rlm_context_budget', []).
:- use_module('../prolog/rlm_conversation', []).
:- use_module('../prolog/rlm_conversation_warm', []).
:- use_module('../prolog/rlm_conversation_runtime', []).
:- use_module('../prolog/rlm_prompt_compiler', []).
:- use_module('../prolog/rlm_symbolic_tool', []).
:- use_module('../prolog/rlm_prompt_command', []).
:- use_module('../prolog/rlm_skill_graph', []).
:- use_module('../prolog/rlm_delegation_runtime', []).
:- use_module('../prolog/rlm_subagent', []).
:- use_module('../prolog/rlm_evolution', []).
:- use_module('../prolog/rlm_rig', []).
:- use_module('../prolog/rlm_rig_outcome', []).
:- use_module('../prolog/rlm_rig_psyop', []).
:- use_module('../prolog/rlm_rig_http', []).
:- use_module('../prolog/rlm_rig_render_text', []).
:- use_module('../prolog/rlm_rig_jsc', []).
:- use_module('../prolog/rlm_rig_context_hook', []).
:- use_module('../prolog/rlm_rig_web_tool', []).
:- use_module('../prolog/rlm_rig_probe', []).
:- use_module('../prolog/rlm_rig_expert', []).
:- use_module('../prolog/rlm_rig_workspace', []).
:- use_module('../prolog/rlm_rig_assemble', []).
:- use_module('../prolog/rlm_rig_provider', []).
:- use_module('../prolog/rlm_effect', []).
:- use_module('../prolog/rlm_effect_authority', []).
:- use_module('../prolog/rlm_effect_executor', []).
:- use_module('../prolog/rlm_effect_persist', []).
:- use_module('../prolog/rlm_effect_migration', []).
:- use_module('../prolog/rlm_effects', []).
:- use_module('../prolog/rlm_tool_loader', []).
:- use_module('../prolog/rlm_mcp_policy', []).
:- use_module('../prolog/rlm_mcp_server', []).
:- use_module('../prolog/rlm_mcp_tool', []).
:- use_module('../prolog/rlm_mcp_tool_pack', []).
:- use_module('../prolog/rlm_browser', []).
:- use_module('../prolog/rlm_browser_tool_pack', []).
:- use_module('../prolog/rlm_image', []).
:- use_module('../prolog/rlm_image_tool_pack', []).
:- use_module('../prolog/rlm_evidence', []).
:- use_module('../prolog/rlm_assertion', []).
:- use_module('../prolog/rlm_spec', []).
:- use_module('../prolog/rlm_spec_lang', []).
:- use_module('../prolog/rlm_verify', []).
:- use_module('../prolog/rlm_result_accept', []).
:- use_module('../prolog/rlm_spec_workflow', []).
:- use_module('../prolog/rlm_spec_strategy', []).
:- use_module('../prolog/rlm_plan_graph', []).
:- use_module('../prolog/rlm_project_source', []).
:- use_module('../prolog/rlm_project_grammar_pack', []).
:- use_module('../prolog/rlm_project_syntax', []).
:- use_module('../prolog/rlm_project_query', []).
:- use_module('../prolog/rlm_project_semantic_pack', []).
:- use_module('../prolog/rlm_project_semantic', []).
:- use_module('../prolog/rlm_style_overlay', []).
:- use_module('../prolog/rlm_runtime_status', []).
:- use_module('../prolog/prolog_agent_ui_v1', []).
:- use_module('../prolog/prolog_agent_ui_facade', []).

main(_) :-
    (   rlm:rlm_ready,
        rlm_context_budget:rlm_context_budget_ready,
        rlm_conversation:rlm_conversation_ready,
        rlm_conversation_warm:rlm_conversation_warm_ready,
        rlm_conversation_runtime:rlm_conversation_runtime_ready,
        rlm_prompt_compiler:rlm_prompt_compiler_ready,
        rlm_symbolic_tool:rlm_symbolic_tool_ready,
        rlm_skill_graph:rlm_skill_graph_ready,
        rlm_delegation_runtime:rlm_delegation_runtime_ready,
        rlm_evidence:rlm_evidence_ready,
        rlm_assertion:rlm_assertion_ready,
        rlm_spec:rlm_spec_ready,
        rlm_spec_lang:rlm_spec_lang_ready,
        rlm_verify:rlm_verify_ready,
        rlm_spec_workflow:rlm_spec_workflow_ready,
        rlm_spec_strategy:rlm_spec_strategy_ready,
        rlm_project_source:rlm_project_source_ready,
        rlm_project_grammar_pack:rlm_project_grammar_pack_ready,
        rlm_project_syntax:rlm_project_syntax_ready,
        rlm_project_query:rlm_project_query_ready,
        rlm_project_semantic_pack:rlm_project_semantic_pack_ready,
        rlm_project_semantic:rlm_project_semantic_ready,
        rlm_style_overlay:rlm_style_overlay_ready,
        rlm_runtime_status:rlm_runtime_status_ready,
        prolog_agent_ui_v1:ui_v1_ready,
        prolog_agent_ui_facade:ui_facade_ready,
        rlm_rig:rlm_rig_ready,
        rlm_rig_outcome:rlm_rig_outcome_ready,
        rlm_rig_psyop:rlm_rig_psyop_ready,
        rlm_rig_http:rlm_rig_http_ready,
        rlm_rig_render_text:rlm_rig_render_text_ready,
        rlm_rig_web_tool:rlm_rig_web_tool_ready,
        rlm_rig_jsc:rlm_rig_jsc_ready,
        rlm_rig_context_hook:rlm_rig_context_hook_ready,
        rlm_rig_probe:rlm_rig_probe_ready,
        rlm_rig_expert:rlm_rig_expert_ready,
        rlm_rig_workspace:rlm_rig_workspace_ready,
        rlm_rig_assemble:rlm_rig_assemble_ready,
        rlm_rig_provider:rlm_rig_provider_ready
    ->  halt
    ;   halt(1)
    ).
