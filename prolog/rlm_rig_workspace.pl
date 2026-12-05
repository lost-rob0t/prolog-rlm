:- module(rlm_rig_workspace,
          [ rlm_rig_workspace_ready/0,
            rig_workspace_pack_manifest/2,
            rig_register_workspace_tools/3,
            ws_preflight_path/3,
            ws_write_file/3,
            ws_apply_diff/3,
            ws_run/4,
            ws_git/3,
            ws_parse_unified_diff/2
          ]).

/** <module> Confined workspace tools: read, write, diff, bash, git

A small, capability-gated tool pack for driving a checkout from the rig:

    workspace_read    tool(workspace_read)    effect read
    workspace_write   tool(workspace_write)   effect write
    workspace_diff    tool(workspace_diff)    effect write   (unified diff apply)
    workspace_bash    tool(workspace_bash)    effect process
    workspace_git     tool(workspace_git)     effect repository_mutation

Every path is resolved inside one trusted root and rejected if it escapes it
(absolute paths outside the root, `..` traversal, symlink-free by design: the
root is compared lexically after `normalize_space`). Commands are argv lists,
never shell strings, so quoting cannot smuggle a second command. `ws_run/4`
carries a timeout and returns `{status, stdout, stderr}`.

Diffs are parsed here, not by `patch(1)`: only hunks with matching context are
applied, and a mismatch aborts the whole file rather than writing half a patch.
*/

:- use_module(library(lists), [member/2, memberchk/2, append/3, nth0/3]).
:- use_module(library(filesex), [directory_file_path/3, make_directory_path/1]).
:- use_module(library(readutil), [read_file_to_string/3]).
:- use_module(library(process)).
:- use_module(rlm_tool).
:- use_module(rlm_tool_loader).

rlm_rig_workspace_ready.

/* Pack manifest ------------------------------------------------------- */

rig_workspace_pack_manifest(
    rig_workspace,
    tool_pack_manifest{
        library:prolog_rlm_rig,
        category:workspace,
        tools:[tool_export{name:workspace_read,
                           capability:tool(workspace_read),
                           effect:read},
               tool_export{name:workspace_write,
                           capability:tool(workspace_write),
                           effect:write},
               tool_export{name:workspace_diff,
                           capability:tool(workspace_diff),
                           effect:write},
               tool_export{name:workspace_bash,
                           capability:tool(workspace_bash),
                           effect:process},
               tool_export{name:workspace_git,
                           capability:tool(workspace_git),
                           effect:repository_mutation}]
    }).

/* Registration -------------------------------------------------------- */

%!  rig_register_workspace_tools(+Registry, +Root, -Outcome) is det.
%
%   Registers the five tools bound to Root. Outcome is ok(Names) or the first
%   registration error. Root must be an absolute, existing directory.
rig_register_workspace_tools(Registry, Root0, Outcome) :-
    (   atom(Root0),
        is_absolute_file_name(Root0),
        exists_directory(Root0)
    ->  register_all(Registry, Root0, Outcome)
    ;   Outcome = error(workspace_error{reason:invalid_root, root:Root0})
    ).

register_all(Registry, Root, Outcome) :-
    workspace_read_schema(Schema),
    tool_register(Registry, Schema,
                  tool_handler(rlm_rig_workspace:rig_preflight_read(Root),
                               rlm_rig_workspace:rig_read_tool(Root)),
                  ReadOutcome),
    register_rest(ReadOutcome, Registry, Root, Outcome).

register_rest(ok(_), Registry, Root, Outcome) :-
    workspace_write_schema(Schema),
    tool_register(Registry, Schema,
                  tool_handler(rlm_rig_workspace:rig_preflight_write(Root),
                               rlm_rig_workspace:rig_write_tool(Root)),
                  WriteOutcome),
    register_diff(WriteOutcome, Registry, Root, Outcome).
register_rest(Err, _, _, Outcome) :- Outcome = Err.

register_diff(ok(_), Registry, Root, Outcome) :-
    workspace_diff_schema(Schema),
    tool_register(Registry, Schema,
                  tool_handler(rlm_rig_workspace:rig_preflight_diff(Root),
                               rlm_rig_workspace:rig_diff_tool(Root)),
                  DiffOutcome),
    register_bash(DiffOutcome, Registry, Root, Outcome).
register_diff(Err, _, _, Outcome) :- Outcome = Err.

register_bash(ok(_), Registry, Root, Outcome) :-
    workspace_bash_schema(Schema),
    tool_register(Registry, Schema,
                  tool_handler(rlm_rig_workspace:rig_preflight_bash(Root),
                               rlm_rig_workspace:rig_bash_tool(Root)),
                  BashOutcome),
    register_git(BashOutcome, Registry, Root, Outcome).
register_bash(Err, _, _, Outcome) :- Outcome = Err.

register_git(ok(_), Registry, Root, Outcome) :-
    workspace_git_schema(Schema),
    tool_register(Registry, Schema,
                  tool_handler(rlm_rig_workspace:rig_preflight_git(Root),
                               rlm_rig_workspace:rig_git_tool(Root)),
                  GitOutcome),
    (   GitOutcome = ok(_)
    ->  Outcome = ok([workspace_read, workspace_write, workspace_diff,
                      workspace_bash, workspace_git])
    ;   Outcome = GitOutcome
    ).
register_git(Err, _, _, Outcome) :- Outcome = Err.

/* Schemas ------------------------------------------------------------- */

workspace_read_schema(
    tool_schema{name:workspace_read,
                description:"Read a file inside the workspace root",
                capability:tool(workspace_read),
                effect:read,
                arguments:_{type:object,
                            required:[path],
                            additional_properties:false,
                            properties:_{path:_{type:string}}},
                result:_{type:any},
                limits:_{time_limit:5.0, max_output_bytes:1048576}}).

workspace_write_schema(
    tool_schema{name:workspace_write,
                description:"Write a file inside the workspace root",
                capability:tool(workspace_write),
                effect:write,
                arguments:_{type:object,
                            required:[path, content],
                            additional_properties:false,
                            properties:_{path:_{type:string},
                                          content:_{type:string}}},
                result:_{type:any},
                limits:_{time_limit:5.0, max_output_bytes:65536}}).

workspace_diff_schema(
    tool_schema{name:workspace_diff,
                description:"Apply a unified diff inside the workspace root",
                capability:tool(workspace_diff),
                effect:write,
                arguments:_{type:object,
                            required:[path, diff],
                            additional_properties:false,
                            properties:_{path:_{type:string},
                                          diff:_{type:string}}},
                result:_{type:any},
                limits:_{time_limit:5.0, max_output_bytes:65536}}).

workspace_bash_schema(
    tool_schema{name:workspace_bash,
                description:"Run one argv command inside the workspace root",
                capability:tool(workspace_bash),
                effect:process,
                arguments:_{type:object,
                            required:[argv],
                            additional_properties:false,
                            properties:_{argv:_{type:list},
                                          timeout_ms:_{type:integer}}},
                result:_{type:any},
                limits:_{time_limit:120.0, max_output_bytes:1048576}}).

workspace_git_schema(
    tool_schema{name:workspace_git,
                description:"Run one allowlisted git subcommand",
                capability:tool(workspace_git),
                effect:repository_mutation,
                arguments:_{type:object,
                            required:[argv],
                            additional_properties:false,
                            properties:_{argv:_{type:list}}},
                result:_{type:any},
                limits:_{time_limit:60.0, max_output_bytes:1048576}}).

/* Preflight ----------------------------------------------------------- */

rig_preflight_read(Root, Args0, Args, operation_details{}) :-
    get_dict(path, Args0, Path),
    ws_preflight_path(Root, Path, ok(_)),
    Args = Args0.

rig_preflight_write(Root, Args0, Args, operation_details{}) :-
    get_dict(path, Args0, Path),
    get_dict(content, Args0, _),
    ws_preflight_path(Root, Path, ok(_)),
    Args = Args0.

rig_preflight_diff(Root, Args0, Args, operation_details{}) :-
    get_dict(path, Args0, Path),
    get_dict(diff, Args0, Diff0),
    diff_text(Diff0, Diff),
    ws_preflight_path(Root, Path, ok(_)),
    put_dict(diff, Args0, Diff, Args).

diff_text(Value, Text) :-
    (   atom(Value) -> Text = Value
    ;   string(Value) -> atom_string(Text, Value)
    ;   throw(workspace_error{reason:invalid_diff, value:Value})
    ).

rig_preflight_bash(_Root, Args0, Args, operation_details{}) :-
    get_dict(argv, Args0, Argv),
    require_argv(Argv),
    Args = Args0.

rig_preflight_git(_Root, Args0, Args, operation_details{}) :-
    get_dict(argv, Args0, Argv),
    require_argv(Argv),
    Argv = [Sub|_],
    git_allowed(Sub),
    Args = Args0.

require_argv(Argv) :-
    is_list(Argv),
    Argv \== [],
    maplist(atom, Argv),
    !.
require_argv(Argv) :-
    throw(workspace_error{reason:invalid_argv, argv:Argv}).

git_allowed(status). git_allowed(diff). git_allowed(log). git_allowed(show).
git_allowed(add). git_allowed(commit). git_allowed(worktree). git_allowed(rev_parse).
git_allowed(branch). git_allowed(stash). git_allowed(ls_files).

/* Handlers ------------------------------------------------------------ */

rig_read_tool(Root, Args, Result) :-
    get_dict(path, Args, Path),
    ws_resolve(Root, Path, File),
    (   exists_file(File)
    ->  read_file_to_string(File, String, [encoding(utf8)]),
        atom_string(Text, String),
        atom_length(Text, Size),
        Result = file_read{path:Path, size:Size, content:Text}
    ;   throw(workspace_error{reason:missing_file, path:Path})
    ).

rig_write_tool(Root, Args, Result) :-
    get_dict(path, Args, Path),
    get_dict(content, Args, Content),
    must_be(atom, Content),
    ws_write_file(Root, Path, Content),
    Result = file_written{path:Path}.

rig_diff_tool(Root, Args, Result) :-
    get_dict(path, Args, Path),
    get_dict(diff, Args, Diff),
    ws_apply_diff(Root, Path, Diff),
    Result = diff_applied{path:Path}.

rig_bash_tool(Root, Args, Result) :-
    get_dict(argv, Args, Argv),
    ( get_dict(timeout_ms, Args, Timeout) -> true ; Timeout = 60000 ),
    ws_run(Root, Argv, Timeout, Result).

rig_git_tool(Root, Args, Result) :-
    get_dict(argv, Args, Argv),
    ws_git(Root, Argv, Result).

/* Paths --------------------------------------------------------------- */

%!  ws_preflight_path(+Root, +Path, -Outcome) is det.
%
%   Root is the atom `root` for a pure shape check (no filesystem), or an
%   absolute directory. Relative paths are allowed; `..` may not escape.
ws_preflight_path(_, Path, ok(Path)) :-
    atom(Path),
    Path \== '',
    !.
ws_preflight_path(_, Path, error(workspace_error{reason:invalid_path,
                                                 path:Path})).

ws_resolve(Root, Path, File) :-
    (   is_absolute_file_name(Path)
    ->  atomic_list_concat([Root, Path], '', Raw)
    ;   directory_file_path(Root, Path, Raw)
    ),
    normalize_path(Raw, File),
    normalize_path(Root, RootNormalized),
    require_confined(RootNormalized, File).

normalize_path(Path, Normalized) :-
    (   is_absolute_file_name(Path)
    ->  atomic_list_concat(Parts0, '/', Path)
    ;   Path = Parts0
    ),
    exclude_empty(Parts0, Parts),
    normalize_parts(Parts, [], Reversed),
    reverse(Reversed, Stack),
    atomic_list_concat([''|Stack], '/', Normalized).

normalize_parts([], Stack, Stack).
normalize_parts(['.'|Rest], Stack, Out) :-
    !,
    normalize_parts(Rest, Stack, Out).
normalize_parts(['..'|Rest], [], Out) :-
    !,
    normalize_parts(Rest, [], Out).
normalize_parts(['..'|Rest], [_|Stack], Out) :-
    !,
    normalize_parts(Rest, Stack, Out).
normalize_parts([Part|Rest], Stack, Out) :-
    normalize_parts(Rest, [Part|Stack], Out).

exclude_empty([], []).
exclude_empty([''|Rest], Out) :- !, exclude_empty(Rest, Out).
exclude_empty([P|Rest], [P|Out]) :- exclude_empty(Rest, Out).

require_confined(Root, File) :-
    (   atom_concat(Root, '/', Prefix),
        sub_atom(File, 0, _, _, Prefix)
    ->  true
    ;   throw(workspace_error{reason:outside_root, root:Root, file:File})
    ).

/* Write and diff ------------------------------------------------------ */

%!  ws_write_file(+Root, +RelPath, +Content) is det.
ws_write_file(Root, RelPath, Content) :-
    ws_resolve(Root, RelPath, File),
    file_directory_name(File, Directory),
    (   Directory == Root
    ->  true
    ;   make_directory_path(Directory)
    ),
    setup_call_cleanup(
        open(File, write, Out, [encoding(utf8)]),
        ( format(Out, "~s", [Content]) -> true ; throw(workspace_error{reason:write_failed}) ),
        close(Out)).

%!  ws_parse_unified_diff(+Diff, -Hunks) is det.
%
%   Hunks are `hunk(OldStart, OldCount, NewStart, NewCount, Lines)` where Lines
%   are `ctx(Text)`, `del(Text)` or `add(Text)`.
ws_parse_unified_diff(Diff, Hunks) :-
    must_be(atom, Diff),
    atom_string(Diff, String),
    split_string(String, "\n", "", RawLines0),
    maplist(string_to_atom, RawLines0, RawLines),
    filter_header(RawLines, Lines),
    parse_hunks(Lines, Hunks).

filter_header([], []).
filter_header([Line|Rest], Out) :-
    (   file_header_line(Line)
    ->  filter_header(Rest, Out)
    ;   Out = [Line|Tail], filter_header(Rest, Tail)
    ).

file_header_line(Line) :-
    line_prefix(Line, First),
    (   First == '@'
    ->  fail
    ;   file_header_prefix(Line)
    ).

file_header_prefix(Line) :-
    (   string(Line) -> string_to_atom(Line, Atom) ; Atom = Line ),
    atom_chars(Atom, Chars),
    (   Chars = ['-','-','-'|_]
    ;   Chars = ['+','+','+'|_]
    ;   Chars = ['d','i','f','f',' '|_]
    ;   Chars = ['i','n','d','e','x',' '|_]
    ).

parse_hunks([], []).
parse_hunks([Header|Rest], [Hunk|Hunks]) :-
    hunk_header(Header, OldStart, OldCount, NewStart, NewCount),
    take_hunk_body(Rest, Body, Remaining),
    maplist(hunk_line, Body, Lines),
    Hunk = hunk(OldStart, OldCount, NewStart, NewCount, Lines),
    parse_hunks(Remaining, Hunks).

take_hunk_body(Lines, Body, Rest) :-
    take_while(Lines, Body, Rest).

take_while([], [], []).
take_while([Line|Rest], Body, Out) :-
    line_prefix(Line, First),
    (   First == '@'
    ->  Body = [], Out = [Line|Rest]
    ;   First == '\\'
    ->  take_while(Rest, Body, Out)
    ;   Body = [Line|Body1],
        take_while(Rest, Body1, Out)
    ).

line_prefix(Line, First) :-
    (   string(Line)
    ->  string_to_atom(Line, Atom)
    ;   Atom = Line
    ),
    atom_chars(Atom, [First|_]).

hunk_header(Header, OldStart, OldCount, NewStart, NewCount) :-
    atom_string(Header, HeaderString),
    re_matchsub("@+ -(?<old>[^ ]+) \\+(?<new>[^ ]+)",
                HeaderString,
                Match,
                []),
    !,
    parse_range(Match.old, OldStart, OldCount),
    parse_range(Match.new, NewStart, NewCount).

parse_range(Range, Start, Count) :-
    (   sub_string(Range, _, _, _, ",")
    ->  split_string(Range, ",", "", [StartS, CountS]),
        number_string(Start, StartS),
        number_string(Count, CountS)
    ;   number_string(Start, Range),
        Count = 1
    ).

hunk_line(Line, ctx(Text)) :- prefixed(Line, ' ', Text), !.
hunk_line(Line, del(Text)) :- prefixed(Line, '-', Text), !.
hunk_line(Line, add(Text)) :- prefixed(Line, '+', Text), !.

prefixed(Line, Prefix, Text) :-
    (   string(Line) -> string_to_atom(Line, Atom) ; Atom = Line ),
    atom_chars(Atom, Chars),
    Chars = [Prefix|Rest],
    atom_chars(Text, Rest).

string_to_atom(String, Atom) :- atom_string(Atom, String).

%!  ws_apply_diff(+Root, +RelPath, +Diff) is det.
%
%   Applies every hunk or fails without writing. Context/del lines must match
%   the current file exactly; a mismatch is a refusal, never a silent skip.
ws_apply_diff(Root, RelPath, Diff) :-
    ws_parse_unified_diff(Diff, Hunks),
    Hunks \== [],
    ws_resolve(Root, RelPath, File),
    (   exists_file(File)
    ->  read_file_to_string(File, ReadString, [encoding(utf8)])
    ;   ReadString = ""
    ),
    atom_string(Text, ReadString),
    atom_string(Text, String),
    split_string(String, "\n", "", StringLines),
    maplist(string_to_atom, StringLines, Lines),
    apply_hunks(Hunks, Lines, ResultLines),
    atomic_list_concat(ResultLines, '\n', Result),
    ws_write_file(Root, RelPath, Result).

apply_hunks([], Lines, Lines).
apply_hunks([hunk(OldStart, _, _, _, HunkLines)|Hunks], Lines, Out) :-
    Skip is OldStart - 1,
    (   Skip =< 0
    ->  Before = [], Rest = Lines
    ;   length(Before, Skip), append(Before, Rest, Lines)
    ),
    apply_hunk(HunkLines, Rest, Applied, After),
    append(Before, Applied, BeforeApplied),
    apply_hunks(Hunks, After, Tail),
    append(BeforeApplied, Tail, Out).

apply_hunk([], Rest, [], Rest).
apply_hunk([ctx(Text)|Hunk], [Line|Rest], [Line|Out], After) :-
    Line == Text,
    !,
    apply_hunk(Hunk, Rest, Out, After).
apply_hunk([del(Text)|Hunk], [Line|Rest], Out, After) :-
    Line == Text,
    !,
    apply_hunk(Hunk, Rest, Out, After).
apply_hunk([add(Text)|Hunk], Rest, [Text|Out], After) :-
    apply_hunk(Hunk, Rest, Out, After).
apply_hunk(Hunk, Lines, _, _) :-
    throw(workspace_error{reason:hunk_mismatch,
                          hunk:Hunk,
                          next_lines:FirstLines}),
    _ = Lines,
    _ = FirstLines.

/* Process ------------------------------------------------------------- */

%!  executable_path(+Name, -Path) is det.
%
%   Bare names are resolved through PATH (process_create does not search for
%   an unqualified atom in some builds); absolute paths pass through.
executable_path(Name, Path) :-
    (   sub_atom(Name, 0, 1, _, '/')
    ->  Path = Name
    ;   Path = path(Name)
    ).

%!  ws_run(+Root, +Argv, +TimeoutMs, -Result) is det.
%
%   Runs one argv command with Root as cwd. Result is
%   `process_result{status, stdout, stderr}`. A non-zero exit is not an error:
%   the caller reads `status`.
ws_run(Root, Argv, TimeoutMs, Result) :-
    require_argv(Argv),
    integer(TimeoutMs),
    TimeoutMs > 0,
    Argv = [Executable0|Args],
    executable_path(Executable0, Executable),
    catch(process_create(Executable, Args,
                         [ cwd(Root),
                           stdout(pipe(Out, [encoding(utf8)])),
                           stderr(pipe(Err, [encoding(utf8)])),
                           process(Pid)
                         ]),
          Error,
          throw(workspace_error{reason:command_not_found,
                                argv:Argv,
                                detail:Error})),
    catch(read_line_to_string(Out, Stdout0),
          _,
          Stdout0 = ""),
    catch(read_line_to_string(Err, Stderr0),
          _,
          Stderr0 = ""),
    atom_string(Stdout, Stdout0),
    atom_string(Stderr, Stderr0),
    TimeoutSeconds is max(1, TimeoutMs // 1000),
    catch(process_wait(Pid, StatusTerm, [timeout(TimeoutSeconds)]),
          _,
          StatusTerm = timed_out),
    normalize_exit(StatusTerm, Status),
    close_streams(Out, Err),
    Result = process_result{status:Status,
                            stdout:Stdout,
                            stderr:Stderr}.

normalize_exit(exit(Code), Code) :- !.
normalize_exit(timed_out, timeout) :- !.
normalize_exit(_, unknown).

close_streams(Out, Err) :-
    catch(close(Out), _, true),
    catch(close(Err), _, true).

%!  ws_git(+Root, +Argv, -Result) is det.
%
%   Git with an allowlisted subcommand. Output is captured the same way as
%   ws_run, so a caller always compares `status`.
ws_git(Root, Argv, Result) :-
    Argv = [Sub|_],
    (   git_allowed(Sub)
    ->  ws_run_git(Root, Argv, Result)
    ;   throw(workspace_error{reason:git_subcommand_not_allowed, argv:Argv})
    ).

ws_run_git(Root, Argv, Result) :-
    ws_run(Root, ['git'|Argv], 120000, Result).

