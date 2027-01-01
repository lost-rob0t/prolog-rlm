/* Trusted configuration package subsystem (rlm_config), verified 2027-01-01.
   Evidence: test/rlm_config_test.pl 13/13 green. */

runtime_surface(rlm_config,
    'prolog/rlm_config.pl: config_package/2 multifile declarations plus config_load_package/2, config_load_all_packages/1, config_unload_package/2; host/PROLOG trusted code only, never model-callable. State: closed settings (config_set/3, config_get/2, config_unset/2, config_settings/1), ordered hooks (config_add_hook/3,4, config_remove_hook/3, config_hooks/2, config_run_hooks/3), named agents (config_define_agent/3, config_agent/2, config_agents/1, config_undefine_agent/2), snapshot/generation/reset. Entries carry origin host|package(Name); package failure/exception/invalid outcome rolls back package-origin entries; unload restores earlier host/package entries.').

configuration_invariant(package_loader_abi,
    'config_package(Name, Module:Loader); call(Loader, Outcome) must return ok(ClosedValue) or error(Error). ClosedValue is normalized by rlm_closed_data; malformed/non-closed outcomes roll back.').

configuration_invariant(hook_abi,
    'Handler is ground Module:Closure, called call(Handler, Input, Outcome) returning ok(Next)|error(Error). Order ascending priority then insertion sequence; empty hook runs ok(Input); failure/exception invalid outcome fail closed.').

plunit_semantics(begin_tests_setup_cleanup_scope,
    'SWI plunit begin_tests(Name,[setup(G),cleanup(G)]) does not provide per-test setup/cleanup isolation for mutable global state; put [setup(G),cleanup(G)] on each test (or reset in test body). Shared mutable config tables leaked across tests caused false order-dependent failures.').
