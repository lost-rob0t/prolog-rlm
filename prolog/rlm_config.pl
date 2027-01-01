:- module(rlm_config,
          [ rlm_config_ready/0,
            config_packages/1,
            config_load_package/2,
            config_load_all_packages/1,
            config_unload_package/2,
            config_package_loaded/1,
            config_reset/0,
            config_generation/1,
            config_snapshot/1,
            config_set/3,
            config_get/2,
            config_unset/2,
            config_settings/1,
            config_add_hook/3,
            config_add_hook/4,
            config_remove_hook/3,
            config_hooks/2,
            config_run_hooks/3,
            config_define_agent/3,
            config_undefine_agent/2,
            config_agent/2,
            config_agents/1
          ]).

/** <module> Trusted, package-scoped runtime configuration

This is a small Emacs-like configuration runtime for trusted host code:

  * `config_set/3` and `config_get/2` hold closed ground settings;
  * `config_add_hook/4` and `config_run_hooks/3` hold ordered trusted hooks;
  * `config_define_agent/3` and `config_agent/2` hold named agent specs;
  * `config_package/2` declares a trusted configuration package whose loader
    calls the same API.

Configuration code is ordinary trusted host Prolog, not a sandboxed DSL. Only
a trusted host may declare or load packages and call the mutation API; model
output, KB data, project text, and tool results never become configuration
calls. Package loaders are explicitly loaded by the host through
`config_load_package/2` and never discovered from an ambient directory.

Configuration changes never grant capabilities or authority. Runtime consumers
still apply their own capability, authority, schema, confinement, and effect
boundaries to whatever a trusted configuration selects.
*/

:- use_module(library(lists)).
:- use_module(rlm_closed_data,
              [closed_data_normalize/2]).

:- multifile config_package/2.

:- dynamic config_sequence/1.
:- dynamic config_setting_entry/4.
:- dynamic config_hook_entry/5.
:- dynamic config_agent_entry/4.
:- dynamic config_package_loaded/2.
:- thread_local config_load_origin/1.

rlm_config_ready.

/* Public settings ------------------------------------------------------- */

config_set(Key, Value0, Outcome) :-
    catch(config_set_(Key, Value0, Outcome),
          Exception,
          config_exception(set, Exception, Outcome)).

config_set_(Key, Value0, Outcome) :-
    require_key(Key),
    require_closed_value(Value0, Value, invalid_value),
    current_origin(Origin),
    with_mutex(rlm_config_state,
               ( next_sequence(Generation),
                 assertz(config_setting_entry(Key, Generation, Value, Origin)),
                 Outcome = ok(config_setting{key:Key,
                                             value:Value,
                                             origin:Origin,
                                             generation:Generation})
               )).

config_get(Key, Value) :-
    valid_key(Key),
    findall(Sequence-EntryValue,
            config_setting_entry(Key, Sequence, EntryValue, _),
            Entries),
    Entries \== [],
    keysort(Entries, Sorted),
    last(Sorted, _-Value).

config_unset(Key, Outcome) :-
    catch(config_unset_(Key, Outcome),
          Exception,
          config_exception(unset, Exception, Outcome)).

config_unset_(Key, Outcome) :-
    require_key(Key),
    current_origin(Origin),
    with_mutex(rlm_config_state,
               ( findall(_, config_setting_entry(Key, _, _, Origin), Matches),
                 length(Matches, Removed),
                 retractall(config_setting_entry(Key, _, _, Origin)),
                 ( Removed > 0 -> next_sequence(Generation)
                 ; current_sequence(Generation)
                 ),
                 Outcome = ok(config_unset{key:Key,
                                           removed:Removed,
                                           origin:Origin,
                                           generation:Generation})
               )).

config_settings(Settings) :-
    findall(Key,
            ( config_setting_entry(Key, _, _, _),
              valid_key(Key)
            ),
            Keys0),
    sort(Keys0, Keys),
    findall(Key-Value,
            ( member(Key, Keys),
              config_get(Key, Value)
            ),
            Settings).

/* Hooks ----------------------------------------------------------------- */

config_add_hook(Hook, Handler, Outcome) :-
    config_add_hook(Hook, Handler, [], Outcome).

config_add_hook(Hook, Handler, Options, Outcome) :-
    catch(config_add_hook_(Hook, Handler, Options, Outcome),
          Exception,
          config_exception(hook_add, Exception, Outcome)).

config_add_hook_(Hook, Handler, Options, Outcome) :-
    require_name(hook, Hook),
    require_handler(Handler),
    hook_options(Options, Priority),
    current_origin(Origin),
    with_mutex(rlm_config_state,
               ( config_hook_entry(Hook, _, _, Handler, _)
               -> throw(config_fault(duplicate_hook_handler,
                                     _{hook:Hook, handler:Handler}))
               ;  next_sequence(Generation),
                  assertz(config_hook_entry(Hook, Generation, Priority,
                                            Handler, Origin)),
                  Outcome = ok(config_hook{name:Hook,
                                           handler:Handler,
                                           priority:Priority,
                                           origin:Origin,
                                           generation:Generation})
               )).

config_remove_hook(Hook, Handler, Outcome) :-
    catch(config_remove_hook_(Hook, Handler, Outcome),
          Exception,
          config_exception(hook_remove, Exception, Outcome)).

config_remove_hook_(Hook, Handler, Outcome) :-
    require_name(hook, Hook),
    require_handler(Handler),
    with_mutex(rlm_config_state,
               ( findall(Sequence,
                         config_hook_entry(Hook, Sequence, _, Handler, _),
                         Sequences),
                 ( Sequences == []
                 -> throw(config_fault(hook_handler_not_found,
                                       _{hook:Hook, handler:Handler}))
                 ;  retractall(config_hook_entry(Hook, _, _, Handler, _)),
                    next_sequence(Generation),
                    length(Sequences, Removed),
                    Outcome = ok(config_hook_removed{name:Hook,
                                                     handler:Handler,
                                                     removed:Removed,
                                                     generation:Generation})
                 )
               )).

config_hooks(Hook, Handlers) :-
    valid_name(Hook),
    findall(Priority-Sequence-Handler,
            config_hook_entry(Hook, Sequence, Priority, Handler, _),
            Entries0),
    keysort(Entries0, Entries),
    pairs_values(Entries, Handlers).

config_run_hooks(Hook, Input, Outcome) :-
    catch(config_run_hooks_(Hook, Input, Outcome),
          Exception,
          config_exception(hook_run, Exception, Outcome)).

config_run_hooks_(Hook, Input, Outcome) :-
    require_name(hook, Hook),
    config_hooks(Hook, Handlers),
    run_hook_chain(Handlers, Hook, Input, Outcome).

run_hook_chain([], _, Value, ok(Value)) :- !.
run_hook_chain([Handler|Handlers], Hook, Value, Outcome) :-
    run_one_hook(Handler, Hook, Value, One),
    (   One = ok(Next)
    ->  run_hook_chain(Handlers, Hook, Next, Outcome)
    ;   One = error(Error)
    ->  Outcome = error(Error)
    ).

run_one_hook(Handler, Hook, Input, Outcome) :-
    catch(( call(Handler, Input, RawOutcome)
          -> hook_outcome(Handler, Hook, RawOutcome, Outcome)
          ;  Outcome = error(config_error{phase:hook_run,
                                         kind:hook_failed,
                                         hook:Hook,
                                         handler:Handler,
                                         message:"configuration hook failed without an outcome"})
          ),
          Exception,
          hook_exception(Handler, Hook, Exception, Outcome)).

hook_outcome(_, _, ok(Next), ok(Next)) :- !.
hook_outcome(Handler, Hook, error(Error),
             error(config_error{phase:hook_run,
                                kind:hook_rejected,
                                hook:Hook,
                                handler:Handler,
                                cause:Error,
                                message:"configuration hook rejected the value"})) :- !.
hook_outcome(Handler, Hook, Raw,
             error(config_error{phase:hook_run,
                                kind:invalid_hook_outcome,
                                hook:Hook,
                                handler:Handler,
                                shape:Shape,
                                message:"configuration hook must return ok/1 or error/1"})) :-
    value_shape(Raw, Shape).

hook_exception(Handler, Hook, Exception, Outcome) :-
    (   control_exception(Exception)
    ->  throw(Exception)
    ;   term_string(Exception, Safe, [quoted(true), numbervars(true)]),
        Outcome = error(config_error{phase:hook_run,
                                     kind:hook_exception,
                                     hook:Hook,
                                     handler:Handler,
                                     exception:Safe,
                                     message:"configuration hook raised an exception"})
    ).

/* Agents ---------------------------------------------------------------- */

config_define_agent(Name, Spec0, Outcome) :-
    catch(config_define_agent_(Name, Spec0, Outcome),
          Exception,
          config_exception(agent_define, Exception, Outcome)).

config_define_agent_(Name, Spec0, Outcome) :-
    require_name(agent, Name),
    require_closed_value(Spec0, Spec, invalid_spec),
    current_origin(Origin),
    with_mutex(rlm_config_state,
               ( config_agent_entry(Name, _, _, _)
               -> throw(config_fault(duplicate_agent, _{agent:Name}))
               ;  next_sequence(Generation),
                  assertz(config_agent_entry(Name, Generation, Spec, Origin)),
                  Outcome = ok(config_agent{name:Name,
                                            spec:Spec,
                                            origin:Origin,
                                            generation:Generation})
               )).

config_undefine_agent(Name, Outcome) :-
    catch(config_undefine_agent_(Name, Outcome),
          Exception,
          config_exception(agent_undefine, Exception, Outcome)).

config_undefine_agent_(Name, Outcome) :-
    require_name(agent, Name),
    current_origin(Origin),
    with_mutex(rlm_config_state,
               ( ( config_agent_entry(Name, _, _, Origin)
                 -> retractall(config_agent_entry(Name, _, _, Origin)),
                    next_sequence(Generation),
                    Outcome = ok(config_agent_removed{agent:Name,
                                                      origin:Origin,
                                                      generation:Generation})
                 ; throw(config_fault(unknown_agent,
                                      _{agent:Name, origin:Origin}))
                 )
               )).

config_agent(Name, Spec) :-
    valid_name(Name),
    once(config_agent_entry(Name, _, Spec, _)).

config_agents(Agents) :-
    findall(Name-Entry,
            ( config_agent_entry(Name, _, Spec, Origin),
              Entry = config_agent{name:Name, spec:Spec, origin:Origin}
            ),
            Pairs0),
    keysort(Pairs0, Pairs),
    pairs_values(Pairs, Agents).

/* Configuration packages ------------------------------------------------ */

config_packages(Packages) :-
    findall(Name,
            ( config_package(Name, _),
              valid_name(Name)
            ),
            Names0),
    sort(Names0, Packages).

config_package_loaded(Name) :-
    valid_name(Name),
    config_package_loaded(Name, _).

config_load_package(Name, Outcome) :-
    catch(config_load_package_(Name, Outcome),
          Exception,
          config_exception(package_load, Exception, Outcome)).

config_load_package_(Name, Outcome) :-
    require_name(package, Name),
    with_mutex(rlm_config_package,
               load_package_locked(Name, Outcome)).

load_package_locked(Name, Outcome) :-
    config_package_loaded(Name, Existing),
    !,
    config_generation(Generation),
    Outcome = ok(config_package_load{package:Name,
                                     status:reused,
                                     result:Existing,
                                     generation:Generation}).
load_package_locked(Name, Outcome) :-
    (   config_load_origin(_)
    ->  throw(config_fault(nested_package_load, _{package:Name}))
    ;   findall(Loader, config_package(Name, Loader), Loaders),
        load_package_declarations(Name, Loaders, Outcome)
    ).

load_package_declarations(Name, [], _) :-
    throw(config_fault(unknown_config_package, _{package:Name})).
load_package_declarations(Name, [Loader], Outcome) :-
    require_package_loader(Loader),
    call_package_loader(Name, Loader, Outcome).
load_package_declarations(Name, Loaders, _) :-
    length(Loaders, Count),
    throw(config_fault(ambiguous_config_package,
                       _{package:Name, declarations:Count})).

call_package_loader(Name, Loader, Outcome) :-
    setup_call_cleanup(
        assertz(config_load_origin(package(Name))),
        catch(( call(Loader, Raw)
              -> package_loader_outcome(Name, Raw, Outcome)
              ;  rollback_package(Name),
                 Outcome = error(config_error{
                                     phase:package_load,
                                     kind:loader_failed,
                                     package:Name,
                                     message:"configuration package loader failed without an outcome"
                                 })
              ),
              Exception,
              package_loader_exception(Name, Exception, Outcome)),
        retractall(config_load_origin(_))).

package_loader_exception(Name, Exception, Outcome) :-
    (   control_exception(Exception)
    ->  rollback_package(Name),
        throw(Exception)
    ;   term_string(Exception, Safe, [quoted(true), numbervars(true)]),
        rollback_package(Name),
        Outcome = error(config_error{phase:package_load,
                                     kind:loader_exception,
                                     package:Name,
                                     exception:Safe,
                                     message:"configuration package loader raised an exception"})
    ).

package_loader_outcome(Name, ok(Value0), Outcome) :-
    !,
    package_value_outcome(Name, Value0, Outcome).
package_loader_outcome(Name, error(Error), error(Error)) :-
    !,
    rollback_package(Name).
package_loader_outcome(Name, Raw,
                       error(config_error{phase:package_load,
                                          kind:invalid_loader_outcome,
                                          package:Name,
                                          shape:Shape,
                                          message:"configuration package loader must return ok/1 or error/1"})) :-
    rollback_package(Name),
    value_shape(Raw, Shape).

package_value_outcome(Name, Value0, Outcome) :-
    normalize_closed_result(Value0, Result),
    (   Result = ok(Value)
    ->  with_mutex(rlm_config_state,
                   ( next_sequence(Generation),
                     assertz(config_package_loaded(Name, Value)),
                     Outcome = ok(config_package_load{package:Name,
                                                      status:loaded,
                                                      result:Value,
                                                      generation:Generation})
                   ))
    ;   Result = error(Detail),
        rollback_package(Name),
        Outcome = error(config_error{phase:package_load,
                                     kind:invalid_loader_outcome,
                                     package:Name,
                                     detail:Detail,
                                     message:"configuration package result must be closed ground data"})
    ).

normalize_closed_result(Value0, Result) :-
    catch(( closed_data_normalize(Value0, Value),
            Result = ok(Value)
          ),
          rlm_closed_data_fault(Detail),
          Result = error(Detail)).

config_unload_package(Name, Outcome) :-
    catch(config_unload_package_(Name, Outcome),
          Exception,
          config_exception(package_unload, Exception, Outcome)).

config_unload_package_(Name, Outcome) :-
    require_name(package, Name),
    with_mutex(rlm_config_package,
               with_mutex(rlm_config_state,
                          unload_package_locked(Name, Outcome))).

unload_package_locked(Name, Outcome) :-
    (   config_package_loaded(Name, _)
    ->  remove_package_entries(Name, Removed),
        retractall(config_package_loaded(Name, _)),
        next_sequence(Generation),
        Outcome = ok(config_package_unload{package:Name,
                                           status:unloaded,
                                           removed:Removed,
                                           generation:Generation})
    ;   throw(config_fault(unknown_loaded_package, _{package:Name}))
    ).

remove_package_entries(Name, Removed) :-
    Origin = package(Name),
    findall(config_setting,
            config_setting_entry(_, _, _, Origin),
            Settings),
    findall(config_hook,
            config_hook_entry(_, _, _, _, Origin),
            Hooks),
    findall(config_agent,
            config_agent_entry(_, _, _, Origin),
            Agents),
    retractall(config_setting_entry(_, _, _, Origin)),
    retractall(config_hook_entry(_, _, _, _, Origin)),
    retractall(config_agent_entry(_, _, _, Origin)),
    append([Settings, Hooks, Agents], Entries),
    length(Entries, Removed).

rollback_package(Name) :-
    with_mutex(rlm_config_state,
               ( remove_package_entries(Name, _),
                 retractall(config_package_loaded(Name, _))
               )).

config_load_all_packages(Outcome) :-
    catch(config_load_all_packages_(Outcome),
          Exception,
          config_exception(package_load_all, Exception, Outcome)).

config_load_all_packages_(Outcome) :-
    config_packages(Packages),
    load_package_sequence(Packages, [], _, Outcome).

load_package_sequence([], OutcomesRev, Outcomes,
                      ok(config_package_load_all{packages:Outcomes})) :-
    reverse(OutcomesRev, Outcomes).
load_package_sequence([Package|Packages], OutcomesRev, Outcomes, Outcome) :-
    config_load_package(Package, One),
    (   One = ok(Loaded)
    ->  load_package_sequence(Packages, [Loaded|OutcomesRev], Outcomes, Outcome)
    ;   One = error(Error)
    ->  Outcomes = [],
        Outcome = error(Error)
    ).

/* Introspection and lifecycle ------------------------------------------ */

config_reset :-
    with_mutex(rlm_config_state,
               ( retractall(config_setting_entry(_, _, _, _)),
                 retractall(config_hook_entry(_, _, _, _, _)),
                 retractall(config_agent_entry(_, _, _, _)),
                 retractall(config_package_loaded(_, _)),
                 retractall(config_sequence(_)),
                 retractall(config_load_origin(_))
               )).

config_generation(Generation) :-
    with_mutex(rlm_config_state, current_sequence(Generation)).

config_snapshot(Snapshot) :-
    with_mutex(rlm_config_state,
               snapshot_locked(Snapshot)).

snapshot_locked(config_snapshot{generation:Generation,
                                settings:Settings,
                                hooks:Hooks,
                                agents:Agents,
                                packages:Packages}) :-
    current_sequence(Generation),
    findall(Sequence-Entry,
            ( config_setting_entry(Key, Sequence, Value, Origin),
              Entry = config_setting{key:Key,
                                     value:Value,
                                     origin:Origin,
                                     sequence:Sequence}
            ),
            SettingPairs0),
    keysort(SettingPairs0, SettingPairs),
    pairs_values(SettingPairs, Settings),
    findall(key(Hook, Priority, Sequence)-Entry,
            ( config_hook_entry(Hook, Sequence, Priority, Handler, Origin),
              Entry = config_hook_entry{hook:Hook,
                                        priority:Priority,
                                        handler:Handler,
                                        origin:Origin,
                                        sequence:Sequence}
            ),
            HookPairs0),
    keysort(HookPairs0, HookPairs),
    pairs_values(HookPairs, Hooks),
    findall(Name-Entry,
            ( config_agent_entry(Name, _, Spec, Origin),
              Entry = config_agent{name:Name,
                                   spec:Spec,
                                   origin:Origin}
            ),
            AgentPairs0),
    keysort(AgentPairs0, AgentPairs),
    pairs_values(AgentPairs, Agents),
    findall(Name-Entry,
            ( config_package_loaded(Name, Result),
              Entry = config_package_loaded{package:Name, result:Result}
            ),
            PackagePairs0),
    keysort(PackagePairs0, PackagePairs),
    pairs_values(PackagePairs, Packages).

/* Validation and helpers ------------------------------------------------ */

require_key(Key) :-
    (   valid_key(Key)
    ->  true
    ;   field_term(Key, Description),
        throw(config_fault(invalid_key, _{key:Description}))
    ).

valid_key(Key) :-
    atom(Key),
    Key \== '',
    atom_length(Key, Length),
    Length =< 128.
valid_key(Namespace:Name) :-
    atom(Namespace),
    Namespace \== '',
    atom(Name),
    Name \== '',
    atom_length(Namespace, NamespaceLength),
    NamespaceLength =< 64,
    atom_length(Name, NameLength),
    NameLength =< 64.

require_name(Field, Name) :-
    (   valid_name(Name)
    ->  true
    ;   field_term(Name, Description),
        throw(config_fault(invalid_name, _{field:Field, value:Description}))
    ).

valid_name(Name) :-
    atom(Name),
    Name \== '',
    atom_length(Name, Length),
    Length =< 128.

require_handler(Handler) :-
    (   qualified_callable(Handler)
    ->  true
    ;   field_term(Handler, Description),
        throw(config_fault(invalid_handler, _{handler:Description}))
    ).

require_package_loader(Loader) :-
    (   qualified_callable(Loader)
    ->  true
    ;   field_term(Loader, Description),
        throw(config_fault(invalid_package_loader, _{loader:Description}))
    ).

qualified_callable(Module:Closure) :-
    atom(Module),
    Module \== '',
    callable(Closure),
    ground(Module:Closure).

require_closed_value(Value0, Value, Kind) :-
    normalize_closed_result(Value0, Result),
    (   Result = ok(Value)
    ->  true
    ;   Result = error(Detail),
        throw(config_fault(Kind, _{detail:Detail}))
    ).

hook_options(Options, Priority) :-
    (   is_list(Options)
    ->  true
    ;   field_term(Options, Description),
        throw(config_fault(invalid_hook_option, _{option:Description}))
    ),
    findall(PriorityValue,
            ( member(Option, Options),
              nonvar(Option),
              Option = priority(PriorityValue)
            ),
            Priorities),
    exclude(is_priority_option, Options, Unknown),
    (   Unknown == []
    ->  true
    ;   Unknown = [Bad|_],
        field_term(Bad, Description),
        throw(config_fault(invalid_hook_option, _{option:Description}))
    ),
    hook_priority(Priorities, Priority).

hook_priority([], 100) :- !.
hook_priority([Priority], Priority) :-
    !,
    (   integer(Priority)
    ->  true
    ;   throw(config_fault(invalid_hook_option,
                            _{option:priority(Priority)}))
    ).
hook_priority(Priorities, _) :-
    field_term(Priorities, Description),
    throw(config_fault(invalid_hook_option,
                       _{option:duplicate_priority_options,
                         value:Description})).

is_priority_option(priority(_)).

next_sequence(Sequence) :-
    (   retract(config_sequence(Current))
    ->  true
    ;   Current = 0
    ),
    Sequence is Current+1,
    assertz(config_sequence(Sequence)).

current_sequence(Sequence) :-
    (   config_sequence(Sequence)
    ->  true
    ;   Sequence = 0
    ).

current_origin(Origin) :-
    (   config_load_origin(package(Name))
    ->  Origin = package(Name)
    ;   Origin = host
    ).

field_term(Term, variable) :-
    var(Term),
    !.
field_term(Term, Term).

value_shape(Value, variable) :- var(Value), !.
value_shape(Value, dict) :- is_dict(Value), !.
value_shape(Value, list) :- is_list(Value), !.
value_shape(Value, Name/Arity) :- compound(Value), !, functor(Value, Name, Arity).
value_shape(Value, atom) :- atom(Value), !.
value_shape(Value, string) :- string(Value), !.
value_shape(Value, number) :- number(Value), !.
value_shape(_, other).

control_exception(rlm_async_cancelled(_)).
control_exception(rlm_cancelled(_)).
control_exception(chain_cancelled(_)).
control_exception(graph_cancelled(_)).
control_exception(cancelled(_)).
control_exception('$aborted').
control_exception(abort).

config_exception(_, Exception, _) :-
    control_exception(Exception),
    !,
    throw(Exception).
config_exception(Phase, config_fault(Kind, Fields), error(Error)) :-
    !,
    format(string(Message), "configuration operation failed: ~w", [Kind]),
    Error0 = config_error{phase:Phase,
                          kind:Kind,
                          message:Message},
    put_dict(Fields, Error0, Error).
config_exception(Phase, Exception, error(config_error{phase:Phase,
                                                     kind:exception,
                                                     exception:Safe,
                                                     message:"configuration operation raised an exception"})) :-
    term_string(Exception, Safe, [quoted(true), numbervars(true)]).
