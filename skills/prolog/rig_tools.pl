% Rig tools skill — what each rig tool is allowed to do.
%
% Load into a Prolog MCP session and query the contract before invoking a tool
% whose authority you are unsure about:
%   rig_tool(workspace_bash, Caps, Effect).
%   rig_tool_effect_write(T).

rig_tools_skill_version(1).

rig_tool(workspace_read, [tool(workspace_read)], read).
rig_tool(workspace_write, [tool(workspace_write)], write).
rig_tool(workspace_diff, [tool(workspace_diff)], write).
rig_tool(workspace_bash, [tool(workspace_bash)], process).
rig_tool(workspace_git, [tool(workspace_git)], repository_mutation).
rig_tool(web_render, [tool(web_render)], read).

rig_tool_effect_write(T) :- rig_tool(T, _, E), rig_tool_effect_class(E).
rig_tool_effect_class(write).
rig_tool_effect_class(repository_mutation).
rig_tool_effect_class(process).

%% Tools that require an open effect store before they can execute.
rig_tool_requires_effect_store(T) :-
    rig_tool(T, _, E),
    E \== read.

%% Tools whose argv must be a list of atoms (no shell strings).
rig_tool_argv_list(workspace_bash).
rig_tool_argv_list(workspace_git).

%% Git subcommands the rig accepts.
rig_tool_git_allowed(status).
rig_tool_git_allowed(diff).
rig_tool_git_allowed(log).
rig_tool_git_allowed(show).
rig_tool_git_allowed(add).
rig_tool_git_allowed(commit).
rig_tool_git_allowed(worktree).
rig_tool_git_allowed(rev_parse).
rig_tool_git_allowed(branch).
rig_tool_git_allowed(stash).
rig_tool_git_allowed(ls_files).

%% Hosts the renderer may reach.
rig_tool_host('reddit.com').
rig_tool_host('www.reddit.com').
rig_tool_host('old.reddit.com').
rig_tool_host('i.redd.it').
rig_tool_host('v.redd.it').
rig_tool_host('127.0.0.1').
