% Verification skill — the "is it really there" rules.
%
% Load into a Prolog MCP session and query, e.g.
%   rig_verify_verdict(landed, V).
%   rig_verify_obligation(comment, O).
%   rig_verify_needs_fresh_identity(V).
%
% The four verdicts are exhaustive and order matters: banned beats landed,
% landed beats held, held beats unknown.

rig_verify_skill_version(1).

rig_verify_verdict(alive, 'profile rendered, no ban banner').
rig_verify_verdict(banned, 'ban or suspension banner present').
rig_verify_verdict(landed, 'action marker visible on the thread page').
rig_verify_verdict(held, 'thread rendered, marker absent: crowd control or review').
rig_verify_verdict(inconclusive, 'surface unrenderable: no evidence either way').

rig_verify_obligation(comment, landed_or_held).
rig_verify_obligation(vote, score_visible).
rig_verify_obligation(post, landed_or_held).

%% Client-side "posted" is not evidence; only an outsider surface counts.
rig_verify_client_verdict(client_posted, not_evidence).
rig_verify_client_verdict(outsider_landed, evidence).

%% Which verdicts force a fresh (non-sticky) identity for the retry.
rig_verify_needs_fresh_identity(held).
rig_verify_needs_fresh_identity(inconclusive).

%% Which verdicts stop the account (operator: report immediately).
rig_verify_stops_account(banned).

%% rig_verify_outcome(+AliveVerdict, +LandedVerdict, -Report)
%  Ordering: banned first, then confirmed, then held/inconclusive/incomplete.
rig_verify_outcome(banned, _, account_banned).
rig_verify_outcome(alive, landed, confirmed).
rig_verify_outcome(alive, held, held).
rig_verify_outcome(alive, inconclusive, inconclusive).
rig_verify_outcome(alive, unknown, incomplete).
