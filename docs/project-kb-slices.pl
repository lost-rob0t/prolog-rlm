/* Project-KB delivery slices and agent/worktree assignments.
 *
 * Query the plan:
 *   swipl -q -s docs/project-kb-slices.pl -g show_plan -t halt
 * Validate worktree paths and ownership collisions:
 *   swipl -q -s docs/project-kb-slices.pl -g validate_plan -t halt
 *
 * Scope: project-KB freshness (#99), project-KB expert as a deterministic
 * read-only tool auto-invoked from model tool-call output (#418), the
 * downstream retrieval/evidence expert (#417), and codemode API alignment in
 * the existing feat/codemode-package-plan worktree. No downstream product
 * (Zara) work belongs here.
 */

:- module(project_kb_slices,
          [ slice/6,
            agent/3,
            worktree/4,
            slice_depends/2,
            slice_owns/2,
            slice_api/3,
            slice_gate/2,
            slice_avoid/2,
            slice_deliverable/2,
            slice_note/2,
            parallel_worktree/3,
            validate_plan/0,
            show_plan/0
          ]).

/* slice(Id, Issue, Agent, Branch, WorktreePath, Phase) */
slice(freshness, 99, project_kb_freshness_agent,
      'fix/issue-99-freshness',
      '/home/unseen/git/worktrees/prolog-rlm-fix-issue-99-freshness',
      phase1).
slice(project_kb_expert, 418, project_kb_expert_agent,
      'feat/issue-418-project-kb-expert',
      '/home/unseen/git/worktrees/prolog-rlm-feat-issue-418-project-kb-expert',
      phase1).
slice(codemode_api, none, codemode_api_agent,
      'feat/codemode-package-plan',
      '/home/unseen/git/worktrees/prolog-rlm-feat-codemode-package-plan',
      phase1).
slice(retrieval_expert, 417, project_kb_retrieval_agent,
      'feat/issue-417-retrieval-expert',
      '/home/unseen/git/worktrees/prolog-rlm-feat-issue-417-retrieval-expert',
      phase2).

/* agent(Agent, Role, Summary) */
agent(project_kb_freshness_agent, worker,
      'Implement #99 incremental Tree-sitter edit/reparse, invalidation, coherent snapshots, and project-KB freshness APIs.').
agent(project_kb_expert_agent, worker,
      'Implement #418 deterministic read-only project-KB expert projected as a canonical tool and auto-invoked by model tool-call output.').
agent(codemode_api_agent, api_steward,
      'Keep the codemode worktree on the canonical public project-KB/snapshot/expert-tool APIs; own API contract tests/docs there and do not fork a parser/index.').
agent(project_kb_retrieval_agent, worker,
      'Implement #417 deterministic retrieval/evidence expert over the project-KB expert contract and closed evidence outcomes.').

/* worktree(Agent, Path, Branch, Base) */
worktree(project_kb_freshness_agent,
         '/home/unseen/git/worktrees/prolog-rlm-fix-issue-99-freshness',
         'fix/issue-99-freshness', main).
worktree(project_kb_expert_agent,
         '/home/unseen/git/worktrees/prolog-rlm-feat-issue-418-project-kb-expert',
         'feat/issue-418-project-kb-expert', main).
worktree(codemode_api_agent,
         '/home/unseen/git/worktrees/prolog-rlm-feat-codemode-package-plan',
         'feat/codemode-package-plan', main).
worktree(project_kb_retrieval_agent,
         '/home/unseen/git/worktrees/prolog-rlm-feat-issue-417-retrieval-expert',
         'feat/issue-417-retrieval-expert', main).

/* Dependencies are between slice ids; phase2 waits for the frozen phase1 APIs. */
slice_depends(project_kb_expert, freshness).
slice_depends(codemode_api, freshness).
slice_depends(codemode_api, project_kb_expert).
slice_depends(retrieval_expert, project_kb_expert).

/* Owned paths: one writer per slice. Shared manifest files stay with the
 * integrator/landing PR so parallel branches do not fight over them. */
slice_owns(freshness, 'c/rlm_tree_sitter.c').
slice_owns(freshness, 'c/rlm_tree_sitter_query.c').
slice_owns(freshness, 'prolog/rlm_tree_sitter.pl').
slice_owns(freshness, 'prolog/rlm_project_source.pl').
slice_owns(freshness, 'prolog/rlm_project_syntax.pl').
slice_owns(freshness, 'prolog/rlm_project_query.pl').
slice_owns(freshness, 'prolog/rlm_project_query_persist.pl').
slice_owns(freshness, 'prolog/rlm_project_semantic.pl').
slice_owns(freshness, 'prolog/rlm_project_semantic_pack.pl').
slice_owns(freshness, 'prolog/rlm_project_semantic_persist.pl').
slice_owns(freshness, 'prolog/rlm_project_snapshot.pl').
slice_owns(freshness, 'test/rlm_tree_sitter_test.pl').
slice_owns(freshness, 'test/rlm_project_source_test.pl').
slice_owns(freshness, 'test/rlm_project_syntax_test.pl').
slice_owns(freshness, 'test/rlm_project_query_test.pl').
slice_owns(freshness, 'test/rlm_project_query_restart_test.pl').
slice_owns(freshness, 'test/rlm_project_semantic_test.pl').
slice_owns(freshness, 'test/rlm_project_semantic_restart_test.pl').
slice_owns(freshness, 'test/rlm_project_snapshot_test.pl').
slice_owns(freshness, 'docs/tree-sitter-ffi.md').
slice_owns(freshness, 'docs/project-source-registry.md').
slice_owns(freshness, 'docs/project-syntax.md').
slice_owns(freshness, 'docs/project-query.md').
slice_owns(freshness, 'docs/project-semantic.md').
slice_owns(freshness, 'docs/project-snapshot.md').

slice_owns(project_kb_expert, 'prolog/rlm_project_kb_expert.pl').
slice_owns(project_kb_expert, 'prolog/rlm_expert_tool.pl').
slice_owns(project_kb_expert, 'test/rlm_project_kb_expert_test.pl').
slice_owns(project_kb_expert, 'docs/project-kb-expert.md').

slice_owns(codemode_api, 'docs/codemode-project-kb-api.md').
slice_owns(codemode_api, 'test/rlm_codemode_project_kb_api_test.pl').
slice_owns(codemode_api, 'prolog/rlm_codemode_project_kb_bridge.pl').

slice_owns(retrieval_expert, 'prolog/rlm_retrieval_expert.pl').
slice_owns(retrieval_expert, 'test/rlm_retrieval_expert_test.pl').
slice_owns(retrieval_expert, 'docs/retrieval-expert.md').

/* Shared files must not be concurrently edited by workers. */
slice_avoid(freshness, 'prolog/rlm.pl').
slice_avoid(freshness, 'test/load_all.pl').
slice_avoid(freshness, 'test/deterministic_corpus.pl').
slice_avoid(freshness, 'docs/prolog-agent-roadmap.md').
slice_avoid(freshness, 'TODO.md').
slice_avoid(freshness, '.prolog/').

slice_avoid(project_kb_expert, 'prolog/rlm.pl').
slice_avoid(project_kb_expert, 'prolog/rlm_plan_graph.pl').
slice_avoid(project_kb_expert, 'docs/expert-tools.md').
slice_avoid(project_kb_expert, 'test/load_all.pl').
slice_avoid(project_kb_expert, 'test/deterministic_corpus.pl').
slice_avoid(project_kb_expert, 'docs/prolog-agent-roadmap.md').
slice_avoid(project_kb_expert, 'TODO.md').
slice_avoid(project_kb_expert, '.prolog/').

slice_avoid(codemode_api, 'prolog/rlm_project_*.pl').
slice_avoid(codemode_api, 'prolog/rlm_expert.pl').
slice_avoid(codemode_api, 'prolog/rlm_tool.pl').
slice_avoid(codemode_api, 'prolog/rlm_prompt_compiler.pl').
slice_avoid(codemode_api, 'test/load_all.pl').
slice_avoid(codemode_api, 'test/deterministic_corpus.pl').

slice_avoid(retrieval_expert, 'prolog/rlm.pl').
slice_avoid(retrieval_expert, 'prolog/rlm_project_kb_expert.pl').
slice_avoid(retrieval_expert, 'test/load_all.pl').
slice_avoid(retrieval_expert, 'test/deterministic_corpus.pl').
slice_avoid(retrieval_expert, 'docs/prolog-agent-roadmap.md').
slice_avoid(retrieval_expert, 'TODO.md').
slice_avoid(retrieval_expert, '.prolog/').

/* Frozen public API contracts. Implementations may add helpers but these
 * signatures/shapes are the seams other slices may depend on. */
slice_api(freshness, tree_sitter_incremental,
          'rlm_tree_sitter: ts_tree_edit/3, ts_reparse/4, ts_changed_ranges/3; closed edit dict start_byte/old_end_byte/new_end_byte/start_point/old_end_point/new_end_point').
slice_api(freshness, project_file_update,
          'rlm_project_source: project_source_file_update/4 updates an existing file identity with a new content hash/generation; changed file cannot leave old facts current').
slice_api(freshness, snapshot_read,
          'rlm_project_snapshot: project_kb_snapshot/3 -> ok(project_snapshot{project,revision,source_digest,parser_set,grammar_set,pack_versions,normalization_version,coherence,files,created_at}) | error(project_snapshot_error{...})').
slice_api(freshness, snapshot_refresh,
          'rlm_project_snapshot: project_kb_refresh/4 and project_kb_invalidate/4 with closed scope file/File | file_edit/File,Edit | changed_range/File,Start,End | pack/Language,Purpose | grammar/Language | project').
slice_api(freshness, coherence,
          'coherence is complete | partial(stale(Files), unindexed(Files), pending(Files), failed(Files)); partial/failed cannot satisfy a strict current query or VERIFY as complete evidence').
slice_api(freshness, verify_adapter,
          'canonical snapshot evidence adapter emits project_kb(Snapshot, Facts) / observer fields source_class:project_kb, snapshot, freshness, coherence, state_ref, provenance').

slice_api(project_kb_expert, contract,
          'prolog/rlm_project_kb_expert: expert_contract id project_knowledge, accepts [project_kb/1], effects [], fallback none, requires [] or declared bounded capability set, deterministic zero-model read-only').
slice_api(project_kb_expert, registration,
          'rlm_project_kb_expert: project_kb_expert_register(+Tools,+Experts,+ProjectRegistry,+Project,+Options,-Outcome) binds host-fixed project/registry/root; registers expert + projects canonical tool project_kb_query via rlm_expert_tool:expert_tool_register/5').
slice_api(project_kb_expert, tool_invocation,
          'model tool-call output invokes tool project_kb_query with arguments:[project_query{op: resolve_symbol|definitions|references|calls|imports|exports|dependencies|impact|evidence|state|why, ...}], closed safe data only; no handler/root/registry/capability from model').
slice_api(project_kb_expert, tool_schema,
          'closed model-facing input schema documents the op vocabulary and argument fields; invocation still re-validates closed data in handler and fails closed on unknown fields').
slice_api(project_kb_expert, result_contract,
          'expert_outcome.result is a closed answer dict with query, status(resolved|ambiguous|unresolved|external|stale|incomplete|unknown|blocked|error), matches/definitions/dependency_path/provenance_path/evidence as relevant, snapshot revision, freshness, coherence, truncated, optional next_cursor').
slice_api(project_kb_expert, freshness_policy,
          'answers requiring current state require coherent complete snapshot; stale/partial/missing snapshot returns explicit stale/incomplete/blocked outcome, never silent success; resolution preserves ambiguous/unresolved/external/incomplete').

slice_api(codemode_api, boundary,
          'codemode worktree consumes only exported project-KB/snapshot/expert-tool APIs; no direct internal predicates, no parallel parser/index/Project model, no second expert/tool/scheduler path').
slice_api(codemode_api, project_kb_bridge,
          'rlm_codemode_project_kb_bridge: thin adapter from codemode package requests to project_kb_snapshot/3 and project_kb_query tool result contracts; pin snapshot revision per request and surface stale/partial outcomes unchanged').
slice_api(codemode_api, alignment_test,
          'contract test proves codemode bridge uses only public APIs, requires tool(project_kb_query), preserves provenance/freshness/coherence, and rejects raw read substitution').

slice_api(retrieval_expert, contract,
          'rlm_retrieval_expert: deterministic read-only retrieval/evidence expert; consults project-KB expert before external retrieval; zero model calls in normal planning; closed strategy and evidence outcomes').
slice_api(retrieval_expert, result_contract,
          'structured evidence distinguishes retrieved observation/derived relation/candidate/corroborated/conflicting/stale/missing and preserves provenance/snapshot refs; same canonical tool projection ABI').

slice_deliverable(freshness,
                  'Implement #99 with deterministic tests covering insertion/deletion/replacement/unicode/syntax-error adjacency/scope-changing edit/grammar+pack+normalizer upgrade/concurrent reader/failed reindex/fallback full-file invalidation and fresh-process restart.').
slice_deliverable(freshness,
                  'Expose coherent project snapshot and canonical project_kb observation/evidence adapter; update project docs and report shared-file wiring needed by integrator.').
slice_deliverable(project_kb_expert,
                  'Implement #418 contract/registration/adapter, closed op vocabulary/args/result, model-tool invocation tests (direct and typed-plan tool paths), stale/partial/ambiguous/unresolved/external outcomes, provenance/why/dependency closure, zero model calls, two-project isolation.').
slice_deliverable(project_kb_expert,
                  'Document tool schema/auto-invocation contract; keep docs/expert-tools.md consistent with #513 work; report shared-file wiring needed by integrator.').
slice_deliverable(codemode_api,
                  'Produce docs/codemode-project-kb-api.md, thin bridge module, and API conformance test in the existing codemode worktree; report missing upstream APIs instead of creating parallel implementations.').
slice_deliverable(retrieval_expert,
                  'Implement #417 against the frozen project-KB expert contract; exact/structural/graph/lexical/vector strategy selection fixtures with zero model calls; conflict/staleness/gap outcomes preserved; tests green.').

slice_gate(_, 'swipl -q -s test/load_all.pl').
slice_gate(_, 'swipl -q -s test/run_tests.pl').
slice_gate(_, 'git diff --check').
slice_gate(freshness, 'swipl -q -s test/rlm_tree_sitter_test.pl').
slice_gate(freshness, 'swipl -q -s test/rlm_project_snapshot_test.pl').
slice_gate(project_kb_expert, 'swipl -q -s test/rlm_project_kb_expert_test.pl').
slice_gate(codemode_api, 'swipl -q -s test/rlm_codemode_project_kb_api_test.pl').
slice_gate(retrieval_expert, 'swipl -q -s test/rlm_retrieval_expert_test.pl').

slice_note(freshness,
           'Verified installed Tree-sitter headers expose TSInputEdit/TSRange, ts_tree_edit, ts_parser_parse with old tree, ts_tree_get_changed_ranges, ts_node_edit, ts_point_edit, ts_range_edit.').
slice_note(project_kb_expert,
           'Can start against the frozen snapshot/api contract; full strict-current acceptance waits on freshness slice wiring.').
slice_note(codemode_api,
           'Can start immediately in the existing codemode worktree; consumes frozen contracts and reports missing upstream APIs instead of forking core').
slice_note(retrieval_expert,
           'Phase 2: spawn after project_kb_expert contract lands or is present in its worktree; reuse the same expert_tool_register/5 path').

/* Other live branches/worktrees touched by unrelated slices. Do not edit their
 * dirty/unmerged paths; reconcile shared manifests at landing time. */
parallel_worktree(feat/experts-tools-symbolic-runtime,
                  '/home/unseen/git/worktrees/prolog-rlm-feat-experts-tools-symbolic-runtime',
                  ['docs/expert-tools.md', 'prolog/rlm.pl', 'test/load_all.pl',
                   'test/deterministic_corpus.pl', 'docs/prolog-agent-roadmap.md']).
parallel_worktree(feat/plan-graph-expert-tool-boundary,
                  '/home/unseen/git/worktrees/prolog-rlm-feat-plan-graph-expert-tool-boundary',
                  ['prolog/rlm_plan_graph.pl', 'docs/expert-tools.md',
                   'test/load_all.pl', 'test/deterministic_corpus.pl']).
parallel_worktree(feat/output-progress-collapse,
                  '/home/unseen/git/worktrees/prolog-rlm-feat-output-progress-collapse',
                  ['prolog/rlm_native_tool.pl', 'docs/tools.md',
                   'test/load_all.pl', 'test/deterministic_corpus.pl']).

/* Validation: worktrees exist, paths are unique, dependencids resolve,
 * owned paths do not collide between slices. */
validate_plan :-
    forall(slice(Id, Issue, Agent, Branch, Path, Phase),
           check_slice(Id, Issue, Agent, Branch, Path, Phase)),
    forall(worktree(Agent, Path, Branch, _),
           ( exists_directory(Path)
           -> true
           ; format(user_error, 'missing worktree for ~w: ~w~n', [Agent, Path]),
             fail
           )),
    forall((slice_owns(A, P), slice_owns(B, P), A @< B),
           ( format(user_error, 'owned path collision ~w: ~w and ~w~n', [P, A, B]),
             fail
           )),
    forall(slice_depends(Id, Dep),
           ( slice(Dep, _, _, _, _, _)
           -> true
           ; format(user_error, 'unknown dependency ~w -> ~w~n', [Id, Dep]), fail
           )),
    format('project-kb slice plan valid~n').

check_slice(Id, Issue, Agent, Branch, Path, Phase) :-
    atom(Id),
    ( integer(Issue) ; Issue == none ),
    atom(Agent), atom(Branch), atom(Path), atom(Phase),
    worktree(Agent, Path, Branch, _).

show_plan :-
    forall(slice(Id, Issue, Agent, Branch, Path, Phase),
           ( findall(D, slice_depends(Id, D), Deps),
             format('~w [~w] phase=~w issue=#~w~n  agent=~w~n  worktree=~w~n  branch=~w~n  depends=~w~n',
                    [Id, Agent, Phase, Issue, Agent, Path, Branch, Deps]) )).
