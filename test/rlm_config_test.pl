:- begin_tests(rlm_config).

:- use_module('../prolog/rlm_config').
:- use_module('../prolog/rlm_closed_data').

:- multifile rlm_config:config_package/2.

:- dynamic duplicate_package_enabled/0.
:- dynamic variable_loader_enabled/0.
:- dynamic failing_package_enabled/0.
:- dynamic throwing_package_enabled/0.
:- dynamic failing_predicate_package_enabled/0.
:- dynamic invalid_outcome_package_enabled/0.
:- dynamic unclosed_outcome_package_enabled/0.
:- dynamic package_calls/1.

rlm_config:config_package(config_fixture_good,
                          plunit_rlm_config:load_good_package).
rlm_config:config_package(config_fixture_parallel,
                          plunit_rlm_config:load_parallel_package).
rlm_config:config_package(config_fixture_failing,
                          plunit_rlm_config:load_failing_package) :-
    failing_package_enabled.
rlm_config:config_package(config_fixture_throwing,
                          plunit_rlm_config:load_throwing_package) :-
    throwing_package_enabled.
rlm_config:config_package(config_fixture_failing_predicate,
                          plunit_rlm_config:load_failing_predicate_package) :-
    failing_predicate_package_enabled.
rlm_config:config_package(config_fixture_invalid_outcome,
                          plunit_rlm_config:load_invalid_outcome_package) :-
    invalid_outcome_package_enabled.
rlm_config:config_package(config_fixture_unclosed_outcome,
                          plunit_rlm_config:load_unclosed_outcome_package) :-
    unclosed_outcome_package_enabled.
rlm_config:config_package(config_fixture_duplicate,
                          plunit_rlm_config:load_good_package) :-
    duplicate_package_enabled.
rlm_config:config_package(config_fixture_duplicate,
                          plunit_rlm_config:load_parallel_package) :-
    duplicate_package_enabled.
rlm_config:config_package(config_fixture_variable_loader, Loader) :-
    variable_loader_enabled,
    var(Loader).

reset_config_fixture :-
    config_reset,
    retractall(duplicate_package_enabled),
    retractall(variable_loader_enabled),
    retractall(failing_package_enabled),
    retractall(throwing_package_enabled),
    retractall(failing_predicate_package_enabled),
    retractall(invalid_outcome_package_enabled),
    retractall(unclosed_outcome_package_enabled),
    retractall(package_calls(_)),
    assertz(package_calls(0)).

bump_package_calls :-
    retract(package_calls(Current)),
    Next is Current+1,
    assertz(package_calls(Next)).

load_good_package(Outcome) :-
    bump_package_calls,
    config_set(shared_fixture_key, package_value, ok(_)),
    config_set(good_fixture_key, good, ok(_)),
    config_add_hook(fixture_hook, plunit_rlm_config:hook_low, ok(_)),
    config_define_agent(reviewer,
                        _{mode:review,
                          capabilities:[tool(read_only)]},
                        ok(_)),
    Outcome = ok(good_fixture_result).

load_parallel_package(Outcome) :-
    bump_package_calls,
    config_set(parallel_fixture_key, parallel, ok(_)),
    config_define_agent(builder, _{mode:build}, ok(_)),
    Outcome = ok(parallel_fixture_result).

load_failing_package(Outcome) :-
    bump_package_calls,
    config_set(shared_fixture_key, failed_value, ok(_)),
    config_set(failed_fixture_key, leak, ok(_)),
    config_add_hook(fixture_hook, plunit_rlm_config:hook_low, ok(_)),
    config_define_agent(failed_agent, _{mode:fail}, ok(_)),
    Outcome = error(package_fixture_failed).

load_throwing_package(_) :-
    bump_package_calls,
    config_set(shared_fixture_key, thrown_value, ok(_)),
    config_set(thrown_fixture_key, leak, ok(_)),
    throw(package_fixture_boom).

load_failing_predicate_package(_) :-
    bump_package_calls,
    config_set(failing_predicate_key, leak, ok(_)),
    fail.

load_invalid_outcome_package(Outcome) :-
    bump_package_calls,
    config_set(invalid_outcome_key, leak, ok(_)),
    Outcome = not_an_outcome.

load_unclosed_outcome_package(Outcome) :-
    bump_package_calls,
    config_set(unclosed_outcome_key, leak, ok(_)),
    Outcome = ok(_{value:_}).

hook_low(Input, ok(Next)) :-
    Next is Input+1.

hook_high(Input, ok(Next)) :-
    Next is Input*2.

hook_rejects(_,
             error(config_fixture_rejected)).

hook_fails(_, _) :-
    fail.

hook_throws(_, _) :-
    throw(hook_fixture_boom).

test(settings_set_get_override_and_unset, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_set(alpha, 1, ok(SetHost)),
    assertion(SetHost.origin == host),
    assertion(SetHost.value == 1),
    config_set(alpha, 2, ok(SetOverride)),
    assertion(SetOverride.origin == host),
    config_set(completion:model, "fixture-model", ok(_)),
    config_get(alpha, 2),
    config_get(completion:model, "fixture-model"),
    config_unset(alpha, ok(Unset)),
    assertion(Unset.removed == 2),
    assertion(\+ config_get(alpha, _)),
    config_get(completion:model, "fixture-model").

test(settings_reject_unclosed_and_invalid_values, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_set(bad_key, _, error(VarError)),
    assertion(VarError.kind == invalid_value),
    Cycle = cycle(Cycle),
    config_set(bad_key, Cycle, error(CycleError)),
    assertion(CycleError.kind == invalid_value),
    config_set('', ok, error(KeyError)),
    assertion(KeyError.kind == invalid_key).

test(settings_canonicalize_anonymous_dict, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_set(anonymous_setting, _{b:1, a:2}, ok(_)),
    config_get(anonymous_setting, Value),
    assertion(is_dict(Value, rlm_anonymous_dict)),
    assertion(Value.a == 2),
    assertion(Value.b == 1).

test(hooks_run_in_priority_order_and_transform, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_add_hook(fixture_hook, plunit_rlm_config:hook_low,
                    [priority(200)], ok(_)),
    config_add_hook(fixture_hook, plunit_rlm_config:hook_high,
                    [priority(10)], ok(_)),
    config_hooks(fixture_hook,
                 [plunit_rlm_config:hook_high,
                  plunit_rlm_config:hook_low]),
    config_run_hooks(fixture_hook, 3, ok(Result)),
    assertion(Result =:= 7),
    config_remove_hook(fixture_hook, plunit_rlm_config:hook_high, ok(_)),
    config_run_hooks(fixture_hook, 3, ok(ResultAfterRemove)),
    assertion(ResultAfterRemove =:= 4).

test(hooks_reject_invalid_handlers_and_duplicates, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_add_hook(fixture_hook, hook_low, [], error(Unqualified)),
    assertion(Unqualified.kind == invalid_handler),
    config_add_hook(fixture_hook, plunit_rlm_config:hook_low, ok(_)),
    config_add_hook(fixture_hook, plunit_rlm_config:hook_low, error(Duplicate)),
    assertion(Duplicate.kind == duplicate_hook_handler),
    config_add_hook(fixture_hook, plunit_rlm_config:hook_high,
                    [bogus_option], error(OptionError)),
    assertion(OptionError.kind == invalid_hook_option),
    config_remove_hook(fixture_hook, plunit_rlm_config:hook_low, ok(_)),
    config_remove_hook(fixture_hook, plunit_rlm_config:hook_low, error(Missing)),
    assertion(Missing.kind == hook_handler_not_found).

test(hook_failures_are_structured_and_stop_chain, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_add_hook(failure_hook, plunit_rlm_config:hook_rejects, ok(_)),
    config_add_hook(failure_hook, plunit_rlm_config:hook_low, ok(_)),
    config_run_hooks(failure_hook, 5, error(Rejected)),
    assertion(Rejected.kind == hook_rejected),
    assertion(Rejected.hook == failure_hook),
    assertion(Rejected.handler == plunit_rlm_config:hook_rejects),
    config_reset,
    config_add_hook(failure_hook, plunit_rlm_config:hook_fails, ok(_)),
    config_run_hooks(failure_hook, 5, error(Failed)),
    assertion(Failed.kind == hook_failed),
    config_reset,
    config_add_hook(failure_hook, plunit_rlm_config:hook_throws, ok(_)),
    config_run_hooks(failure_hook, 5, error(Thrown)),
    assertion(Thrown.kind == hook_exception).

test(agents_define_lookup_list_and_undefine, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_define_agent(builder, _{mode:build, max_steps:4}, ok(Defined)),
    assertion(Defined.name == builder),
    assertion(Defined.origin == host),
    config_agent(builder, Spec),
    assertion(Spec.mode == build),
    assertion(Spec.max_steps == 4),
    config_agents(Agents),
    assertion(Agents == [config_agent{name:builder,
                                      spec:Spec,
                                      origin:host}]),
    config_define_agent(builder, _{mode:again}, error(Duplicate)),
    assertion(Duplicate.kind == duplicate_agent),
    config_undefine_agent(builder, ok(_)),
    assertion(\+ config_agent(builder, _)),
    config_undefine_agent(builder, error(Missing)),
    assertion(Missing.kind == unknown_agent).

test(agent_specs_must_be_closed_data, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_define_agent(bad_agent, _{mode:_, steps:1}, error(Error)),
    assertion(Error.kind == invalid_spec).

test(package_load_applies_entries_and_unload_restores_host_state, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_set(shared_fixture_key, host_value, ok(_)),
    config_load_package(config_fixture_good, ok(Loaded)),
    assertion(Loaded.package == config_fixture_good),
    assertion(Loaded.status == loaded),
    assertion(Loaded.result == good_fixture_result),
    config_get(shared_fixture_key, package_value),
    config_get(good_fixture_key, good),
    config_agent(reviewer, ReviewerSpec),
    assertion(ReviewerSpec.mode == review),
    config_hooks(fixture_hook, [plunit_rlm_config:hook_low]),
    package_calls(CallsAfterLoad),
    assertion(CallsAfterLoad =:= 1),
    config_load_package(config_fixture_good, ok(Reused)),
    assertion(Reused.status == reused),
    package_calls(CallsAfterReuse),
    assertion(CallsAfterReuse =:= 1),
    config_unload_package(config_fixture_good, ok(Unloaded)),
    assertion(Unloaded.package == config_fixture_good),
    config_get(shared_fixture_key, host_value),
    assertion(\+ config_get(good_fixture_key, _)),
    assertion(\+ config_agent(reviewer, _)),
    config_hooks(fixture_hook, []),
    config_unload_package(config_fixture_good, error(NotLoaded)),
    assertion(NotLoaded.kind == unknown_loaded_package),
    config_load_package(config_fixture_good, ok(Reloaded)),
    assertion(Reloaded.status == loaded),
    package_calls(CallsAfterReload),
    assertion(CallsAfterReload =:= 2).

test(package_error_and_exception_roll_back_partial_entries, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    assertz(failing_package_enabled),
    assertz(throwing_package_enabled),
    assertz(failing_predicate_package_enabled),
    assertz(invalid_outcome_package_enabled),
    assertz(unclosed_outcome_package_enabled),
    config_set(shared_fixture_key, host_value, ok(_)),
    config_load_package(config_fixture_failing, error(package_fixture_failed)),
    config_get(shared_fixture_key, host_value),
    assertion(\+ config_get(failed_fixture_key, _)),
    assertion(\+ config_agent(failed_agent, _)),
    config_hooks(fixture_hook, []),
    config_load_package(config_fixture_failing, error(package_fixture_failed)),
    package_calls(CallsAfterFailure),
    assertion(CallsAfterFailure =:= 2),
    config_load_package(config_fixture_throwing, error(Thrown)),
    assertion(Thrown.kind == loader_exception),
    assertion(Thrown.package == config_fixture_throwing),
    config_get(shared_fixture_key, host_value),
    assertion(\+ config_get(thrown_fixture_key, _)),
    config_load_package(config_fixture_failing_predicate,
                        error(FailedPredicate)),
    assertion(FailedPredicate.kind == loader_failed),
    assertion(\+ config_get(failing_predicate_key, _)),
    config_load_package(config_fixture_invalid_outcome, error(InvalidOutcome)),
    assertion(InvalidOutcome.kind == invalid_loader_outcome),
    assertion(\+ config_get(invalid_outcome_key, _)),
    config_load_package(config_fixture_unclosed_outcome, error(UnclosedOutcome)),
    assertion(UnclosedOutcome.kind == invalid_loader_outcome),
    assertion(\+ config_get(unclosed_outcome_key, _)),
    assertion(\+ config_package_loaded(_)).

test(package_declaration_errors_fail_closed, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_load_package(no_such_fixture_package, error(Unknown)),
    assertion(Unknown.kind == unknown_config_package),
    assertz(duplicate_package_enabled),
    config_load_package(config_fixture_duplicate, error(Duplicate)),
    assertion(Duplicate.kind == ambiguous_config_package),
    retractall(duplicate_package_enabled),
    assertz(variable_loader_enabled),
    config_load_package(config_fixture_variable_loader, error(VariableLoader)),
    assertion(VariableLoader.kind == invalid_package_loader).

test(load_all_packages_is_deterministic_and_tracked, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_load_all_packages(ok(All)),
    assertion(length(All.packages, 2)),
    config_package_loaded(config_fixture_good),
    config_package_loaded(config_fixture_parallel),
    package_calls(Calls),
    assertion(Calls =:= 2),
    config_load_all_packages(ok(Again)),
    assertion(length(Again.packages, 2)),
    forall(member(Entry, Again.packages),
           assertion(Entry.status == reused)),
    package_calls(CallsAfterReuse),
    assertion(CallsAfterReuse =:= 2).

test(snapshot_and_generation_track_provenance, [setup(reset_config_fixture), cleanup(reset_config_fixture)]) :-
    config_generation(Start),
    config_set(origin_key, host_value, ok(_)),
    config_add_hook(origin_hook, plunit_rlm_config:hook_low, ok(_)),
    config_define_agent(origin_agent, _{mode:origin}, ok(_)),
    config_snapshot(Snapshot),
    assertion(Snapshot.generation > Start),
    assertion(member(config_setting{key:origin_key,
                                    value:host_value,
                                    origin:host,
                                    sequence:_},
                     Snapshot.settings)),
    assertion(member(config_hook_entry{hook:origin_hook,
                                       priority:100,
                                       handler:plunit_rlm_config:hook_low,
                                       origin:host,
                                       sequence:_},
                     Snapshot.hooks)),
    assertion(member(config_agent{name:origin_agent,
                                  spec:_{mode:origin},
                                  origin:host},
                     Snapshot.agents)),
    assertion(Snapshot.packages == []),
    config_load_package(config_fixture_good, ok(_)),
    config_snapshot(AfterPackage),
    member(LoadedEntry, AfterPackage.packages),
    assertion(LoadedEntry.package == config_fixture_good),
    once(( member(PackageSetting, AfterPackage.settings),
           PackageSetting.key == good_fixture_key
         )),
    assertion(PackageSetting.origin == package(config_fixture_good)),
    config_reset,
    config_generation(AfterReset),
    assertion(AfterReset =:= 0),
    config_snapshot(Clean),
    assertion(Clean.settings == []),
    assertion(Clean.hooks == []),
    assertion(Clean.agents == []),
    assertion(Clean.packages == []).

:- end_tests(rlm_config).
