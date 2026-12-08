/* ZARA-RUNTIME/1 adapter contract (rlm_zara_runtime.pl).
   Verified 2026-12-08 on branch prolog-rlm commit fff2d60 while landing
   structured context_documents for Zara uploaded-file context. */

zara_runtime_protocol('ZARA-RUNTIME/1').
zara_runtime_default_port(18765).
zara_runtime_entrypoint('bin/prolog-rlm-zara.pl').
% Args meant for the entrypoint script must follow "--":
%   swipl -q -s bin/prolog-rlm-zara.pl -- --port 18791
% Without the separator swipl consumes --port itself and prints usage.
entrypoint_args_need_separator(true).

% Uploaded context arrives as context_documents [{name, content}] and is
% projected into stable opaque markers the RLM search/slice can address:
%   <<<zara-document name="N">>> ... <<</zara-document>>>
% Inline context stays a plain string; documents are appended after it.
context_documents_marker_open('<<<zara-document name="~w">>>').
context_documents_marker_close('<<</zara-document>>>').

% Fail-closed bounds, enforced in request_context_documents/2 and
% render_context/3 before any provider work happens.
context_document_bound(max_documents, 16).
context_document_bound(max_content_chars, 131072).
context_document_bound(max_name_chars, 256).
context_document_bound(max_combined_chars, 262144).
% Names reject marker/control injection: quote, newline, CR, '>>>'.
context_document_name_rejections([quote, newline, carriage_return, marker_injection]).

% Validation order inside zara_runtime_execute_/2: request_context runs
% BEFORE request_provider, so documents bounds fail closed even when the
% provider spec is invalid or missing. Error projections:
%   invalid_context_documents -> "context_documents payload is invalid"
%   context_size_exceeded     -> "combined context exceeds the size limit"
context_validation_precedes_provider(true).

% Descriptor contract consumed by the Zara client
% (zara/runtime/prolog_rlm.py): supports_context_documents:true plus the
% "context.documents" capability string. An old sidecar without the flag
% makes Zara refuse to send documents (client-side RuntimeError).
descriptor_context_documents_flag(supports_context_documents).
descriptor_context_documents_capability('context.documents').

% Test-harness hazard: run_tests.pl must run from the repository root.
% Launched from another CWD, ~31 workspace/effect tests fail on relative
% paths (rlm_mcp_boundary, rlm_tool, rlm_tool_effect, rlm_effect_restart).
% Machine-observed 2026-12-08: green from repo root, 31 failures from a
% foreign CWD. Gate form:
%   bash -c 'cd <worktree> && swipl -q -s test/run_tests.pl'
run_tests_requires_repo_cwd(true).
