% Rig operator doctrine — what the rig is for and what it must never do.
%
% Load into a Prolog MCP session and query:
%   rig_doctrine(no_shell_strings, Rule).
%   rig_doctrine_requires_verification(A).
%
% Facts only; no executable hooks.

rig_doctrine_skill_version(1).

rig_doctrine(client_verdict_is_evidence, 'a client-side "posted" only becomes proof after an outsider render shows the marker').
rig_doctrine(sticky_verification, 'the session that performed the action cannot also verify it; probes run on non-sticky identities unless allow_sticky(true)').
rig_doctrine(no_bursts, 'one action per tick; spacing is drawn from the recorded seed and never exceeded').
rig_doctrine(no_shell_strings, 'argv lists only; a second command cannot hide inside quoting').
rig_doctrine(confined_paths, 'every file path resolves inside the single trusted root').
rig_doctrine(held_is_not_gone, 'held means crowd control or review, not removal; it must not be retried on the same identity').
rig_doctrine(no_implicit_network, 'the renderer reaches only allowlisted hosts, and only through a registered capability').

rig_doctrine_requires_verification(comment).
rig_doctrine_requires_verification(post).
rig_doctrine_requires_verification(vote).

rig_doctrine_retry_needs_new_identity(held).
rig_doctrine_retry_needs_new_identity(inconclusive).

rig_doctrine_stop_condition(banned, account).
rig_doctrine_stop_condition(two_accounts_same_restriction, whole_operation).
