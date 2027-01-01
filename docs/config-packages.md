# Trusted configuration packages

`rlm_config` is the runtime's small Emacs-like configuration package layer.
Trusted host code can install closed settings, ordered hooks, and named agent
definitions, and can declare a configuration package whose loader calls the same
API.

Configuration packages are ordinary trusted Prolog code. They are not a
sandboxed preferences language: a package can define predicates and run normal
Prolog when the host explicitly loads it. Never consult or load a configuration
package from model output, retrieved content, tool results, KB data, or an
untrusted project checkout.

## Package declaration and loading

A loaded library declares a package through the existing multifile convention:

```prolog
:- module(my_config_package, [configure/1]).

:- multifile rlm_config:config_package/2.
rlm_config:config_package(project_defaults, my_config_package:configure).

configure(Outcome) :-
    config_set(completion:model, "openrouter/free", _),
    config_add_hook(completion:before_request,
                    my_config_package:add_context,
                    [priority(50)],
                    _),
    config_define_agent(reviewer,
                        _{mode:direct,
                          capabilities:[context(peek)],
                          skills:[review]},
                        _),
    Outcome = ok(project_defaults_applied).

add_context(Request, ok(NextRequest)) :-
    put_dict(extra_context, Request, "Review with provenance.", NextRequest).
```

The host loads the module (or attaches its SWI-Prolog pack) and explicitly
applies the package:

```prolog
?- use_module(library(rlm)).
?- use_module(my_config_package).
?- config_load_package(project_defaults, Outcome).
```

`config_load_package/2` is idempotent and reports
`config_package_load{package,status,result,generation}` with `status:loaded` or
`status:reused`. `config_load_all_packages/1` loads every declared package in
deterministic sorted order. `config_unload_package/2` removes all entries that
the package contributed and restores earlier host/package entries.

A loader is a ground module-qualified callable invoked as
`call(Loader, Outcome)`. It must return `ok(ClosedValue)` or `error(Error)`.
`ClosedValue` is normalized through `rlm_closed_data`; a failed predicate,
malformed outcome, non-closed value, or raised exception fails closed and rolls
back every configuration entry tagged with that package. Package loading is
serialized and nested package loads are rejected.

No directory convention is scanned automatically. Every declaration and every
load is an explicit trusted host action, and configuration code never becomes a
model-callable tool.

## Settings

Settings are arbitrary bounded keys (`atom` or `Namespace:Name`) with closed
ground values:

```prolog
config_set(completion:max_attempts, 3, Outcome).
config_get(completion:max_attempts, Value).     % fails when unset
config_unset(completion:max_attempts, Outcome).
config_settings(EffectivePairs).
```

Entries are layered by sequence; `config_get/2` returns the newest value. Each
entry records its origin (`host` or `package(Name)`) and sequence in
`config_snapshot/1`. `config_unset/2` removes entries for the caller's origin,
so a host `unset` does not silently erase a loaded package's contribution;
unload the package instead.

## Hooks

Hooks are named atoms with ordered, trusted handlers:

```prolog
config_add_hook(Name, Handler, Outcome).
config_add_hook(Name, Handler, [priority(100)], Outcome).
config_remove_hook(Name, Handler, Outcome).
config_hooks(Name, OrderedHandlers).
config_run_hooks(Name, Input, Outcome).
```

A handler is a ground module-qualified callable invoked as
`call(Handler, Input, HandlerOutcome)`. It returns `ok(Next)` to transform the
value passed to the next handler, or `error(Error)` to stop the chain. Handlers
run by ascending priority, then by insertion sequence; duplicate registration
of the same handler on a hook fails. Failure, exception, and an invalid handler
outcome return structured `config_error{}` values with `kind:hook_failed`,
`kind:hook_exception`, or `kind:invalid_hook_outcome`; `error(Error)` is wrapped
as `kind:hook_rejected` with `cause:Error`. Empty hook chains return
`ok(Input)`.

## Named agents

Named agents are closed trusted definitions, not an execution engine:

```prolog
config_define_agent(Name, Spec, Outcome).
config_agent(Name, Spec).                 % fails when absent
config_agents(Definitions).
config_undefine_agent(Name, Outcome).
```

`Spec` is closed ground data designed by the consuming runtime; `rlm_config`
does not interpret capabilities, tools, models, or budgets from it. Defining a
name that already exists fails rather than shadowing. `config_undefine_agent/2`
removes the caller's definition only; package unload removes package-defined
agents.

## Lifecycle and introspection

```prolog
config_packages(Packages).
config_package_loaded(Name).
config_generation(Generation).
config_snapshot(Snapshot).
config_reset.
```

`config_snapshot/1` returns effective settings, hooks, agents, and loaded
packages with provenance. `config_reset/0` is a trusted host/test lifecycle
operation that clears runtime configuration state without unloading loaded
modules. Configuration state is in-process only; durable project/user settings
and their trust decisions remain downstream product concerns.

## Guarantee boundary

- Configuration changes only change trusted runtime defaults and definitions.
  They never grant capabilities or authority, bypass tool schema validation,
  change confinement, or admit an effect.
- Consumers must still apply their own capability, authority, schema, and
  effect boundaries to whatever a configuration selects.
- A loaded package is executable host code with the privileges of the
  Prolog process. Review it and treat its trust decision as explicit and
  separate from runtime operation authority.
- This layer is not a second scheduler, persistence store, project trust
  policy, or concrete tool catalog.
- Downstream products own how their settings, agents, hooks, and config files
  map onto these APIs; `prolog-rlm` does not auto-load product config files.
