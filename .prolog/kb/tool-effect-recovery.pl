% Durable design plan for closing the rlm_tool effectful write crash-recovery
% gap. Companion AgentProlog design/worktree is recorded in its .prolog KB.

gap_summary(rlm_tool_effect_adapter, 'rlm_tool registers only effect_adapter_submit/4; no reconcile/cancel hooks; fresh process cannot resolve ephemeral registry binding after crash.').
recommended_approach(rlm_tool_adapter, 'Extend generic rlm_tool adapter with static code-owned recovery hooks and trusted effect context; do not introduce dedicated git/forgejo adapters.').
rejected_approach(schema_hooks, 'Schemas are model-facing declarative contracts; recovery callbacks must not live in schema or model data.').
rejected_approach(live_registry_lookup, 'Fresh process has different registry id and callables are never persisted; recovery cannot depend on live registry state.').
rejected_approach(resolution_only, 'Explicit host resolution remains an escape hatch for genuinely unprovable outcomes, not the primary recovery path.').

api_design(tool_effect_handler, 'tool_register(Registry, Schema, tool_effect_handler(Preflight, Execute), Outcome); Execute(+Args, +EffectContext, -Value); Preflight keeps Preflight(+Args,-Normalized,-Details).').
api_design(effect_context, 'Ground trusted dict effect_context{attempt_id, call_id, idempotency_key, fingerprint}; never model-supplied.').
api_design(existing_handlers, 'Existing tool_handler/2 handlers keep current behavior and fingerprints.').
api_design(recovery_hooks, 'Static multifile rlm_tool:tool_effect_reconcile/4 and rlm_tool:tool_effect_cancel/4; args ToolExecutorKey, Attempt, Request, Outcome; Outcome observed|in_progress|indeterminate.').
api_design(executor_key, 'Stable non-callable descriptor derived from trusted binding entrypoints/version; persisted in tool_effect_metadata as tool_executor_key; never built from model data, schema, args, or live registry.').
api_design(adapter_clauses, 'rlm_effect_executor:effect_adapter_reconcile(rlm_tool,...) and effect_adapter_cancel(rlm_tool,...) read persisted key, invoke exact static hook, fail closed missing/malformed key.').
api_design(auto_recovery, 'On fresh tool_invoke reconciliation_required: probe static hook; call effect_reconcile inside existing worker; observed -> replay recovered result status replayed with no handler rerun/new attempt/new authority; in_progress/indeterminate -> keep blocked/indeterminate; no hook -> preserve effect_reconciliation_required.').
api_design(explicit_resolution, 'Keep rlm_effect_resolve_indeterminate/3 for retry_authorized/abandoned; reconciliation never creates a child attempt.').

invariant(preserve_identity, 'Adapter identity rlm_tool and existing /2 binding executable digests unchanged.').
invariant(async_direction, 'Recovery runs inside existing tool_invoke_execute worker via direct effect_reconcile; no nested Future wait or second scheduler.').
invariant(store_lifecycle, 'Reconciliation uses existing effect-store lease; local observation short-circuits hooks; observations immutable.').
invariant(authority, 'No new authority tiers; recovery consumes no new allow_once; recovered observation mints no retry authority.').
invariant(cancellation, 'Unknown cancellation remains indeterminate; confirmed cancel observed(cancelled); no rollback.').
invariant(redaction, 'No credentials in Request.details or observations; hook exceptions become bounded safe terms.').

files_to_change(rlm_tool_runtime, prolog/rlm_tool.pl).
files_to_change(docs, 'docs/effect-adapters.md, docs/effect-runtime.md, docs/authority-runtime.md, docs/tool-packs.md or external-tool docs').
files_to_change(tests, 'test/rlm_tool_effect_test.pl, test/support/tool_effect_test_support.pl, new test/support/tool_effect_recovery_support.pl, test/tool_effect_recovery_crash_phase1.pl, phase2_reconcile, phase2_indeterminate').
no_core_store_change('prolog/rlm_effect.pl, rlm_effect_executor.pl, rlm_effect_authority.pl, rlm_effect_persist.pl and store schema require no production change for this slice.').

test_oracle(observed_no_rerun, 'static reconcile returns observed result without second handler invocation; replay trace; one attempt; handler count 1; mutation count 1.').
test_oracle(missing_hook, 'missing hook preserves current effect_reconciliation_required.').
test_oracle(in_progress_indeterminate, 'in_progress and indeterminate never resubmit.').
test_oracle(capability_precedence, 'capability denial happens before recovery hook; model-supplied fields cannot select hook.').
test_oracle(allow_once, 'recovery does not consume new allow_once grant or create attempt.').
test_oracle(fresh_process_crash, 'SIGKILL after dispatch; fresh process new registry same schema/binding recovers or reports indeterminate with exactly one external mutation.').
test_oracle(cancel, 'cancel hook confirmed observed(cancelled); unknown cancellation indeterminate.').
