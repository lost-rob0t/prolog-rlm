:- module(rlm_output,
          [ collapse_carriage_returns/2,
            collapse_value_carriage_returns/2,
            truncate_middle/3,
            truncate_middle/4,
            shape_command_output/3
          ]).

/** <module> Token-saving shaping for shell and tool output

Pure text shaping for command and tool observations that are rendered into
model context:

- progress-bar frames written with carriage returns are collapsed to the
  terminal-visible final frame on each line;
- long output can be truncated to a middle-cut head/tail shape on line
  boundaries, keeping the first third and final two thirds plus an explicit
  omission marker (matching the Oppi harness finding).

Shaping is provider-visible projection: it never grants capability, changes
authority, or rewrites the durable tool result.  External process/shell tool
packs call this module when returning command output; the native tool message
boundary also collapses carriage returns before serializing result data.
*/

collapse_carriage_returns(Text0, Text) :-
    require_text(Text0, Input),
    split_string(Input, "\n", "", Lines),
    collapses_lines(Lines, Collapsed),
    atomics_to_string(Collapsed, "\n", Text).

collapse_value_carriage_returns(Value0, Value) :-
    (   string(Value0)
    ->  collapse_carriage_returns(Value0, Value)
    ;   is_list(Value0)
    ->  maplist(collapse_value_carriage_returns, Value0, Value)
    ;   is_dict(Value0)
    ->  dict_pairs(Value0, Tag, Pairs0),
        maplist(collapse_value_pair, Pairs0, Pairs),
        dict_pairs(Value, Tag, Pairs)
    ;   Value = Value0
    ).

collapse_value_pair(Key-Value0, Key-Value) :-
    collapse_value_carriage_returns(Value0, Value).

collapses_lines([], []).
collapses_lines([Last], [Collapsed]) :- !, collapse_line(Last, Collapsed).
collapses_lines([Line|Rest], [Collapsed|RestCollapsed]) :-
    strip_crlf_marker(Line, Stripped),
    collapse_line(Stripped, Collapsed),
    collapses_lines(Rest, RestCollapsed).

% A CR immediately before LF is a Windows line ending, not a progress frame.
strip_crlf_marker(Line, Stripped) :-
    string_length(Line, Length),
    Length > 0,
    End is Length - 1,
    sub_string(Line, End, 1, 0, "\r"),
    !,
    sub_string(Line, 0, End, 1, Stripped).
strip_crlf_marker(Line, Line).

collapse_line(Line, Collapsed) :-
    (   sub_string(Line, _, _, _, "\r")
    ->  split_string(Line, "\r", "", Frames),
        reverse(Frames, Reversed),
        first_nonempty_frame(Reversed, Collapsed)
    ;   Collapsed = Line
    ).

first_nonempty_frame([], "").
first_nonempty_frame([Frame|_], Frame) :-
    Frame \== "",
    !.
first_nonempty_frame([_|Frames], Result) :-
    first_nonempty_frame(Frames, Result).

truncate_middle(Text0, MaxChars, Shaped) :-
    truncate_middle(Text0, MaxChars, [], Shaped).

truncate_middle(Text0, MaxChars, Options, Shaped) :-
    require_text(Text0, Text),
    require_positive_integer(MaxChars, max_chars),
    validate_truncate_options(Options, FullPath),
    string_length(Text, TotalChars),
    count_lines(Text, TotalLines),
    (   TotalChars =< MaxChars
    ->  Shaped = output_truncation{
                      text:Text,
                      truncated:false,
                      total_chars:TotalChars,
                      total_lines:TotalLines,
                      omitted_chars:0,
                      first_omitted_line:0,
                      last_omitted_line:0,
                      full_output_path:FullPath
                  }
    ;   truncate_middle_(Text, MaxChars, TotalChars, TotalLines, FullPath,
                        Shaped)
    ),
    !.

truncate_middle_(Text, MaxChars, TotalChars, TotalLines, FullPath, Shaped) :-
    HeadBudget is MaxChars // 3,
    TailBudget is MaxChars - HeadBudget,
    head_cut(Text, HeadBudget, HeadEnd),
    tail_cut(Text, TotalChars, TailBudget, TailStart),
    sub_string(Text, 0, HeadEnd, _, Head),
    TailLength is TotalChars - TailStart,
    sub_string(Text, TailStart, TailLength, 0, Tail),
    count_lines(Head, HeadLines),
    (   Head == ""
    ->  HeadFlag = 1
    ;   (   ends_with_newline(Head)
        ->  HeadFlag = 1
        ;   HeadFlag = 0
        )
    ),
    FirstOmitted is HeadLines + HeadFlag,
    count_lines(Tail, TailLines),
    tail_adjust(Text, Tail, TailStart, Adjust),
    LastOmittedRaw is TotalLines - TailLines + Adjust,
    LastOmitted is max(FirstOmitted, LastOmittedRaw),
    OmittedChars is TailStart - HeadEnd,
    marker_text(Head,
                TotalLines,
                FirstOmitted,
                LastOmitted,
                OmittedChars,
                FullPath,
                Marker),
    atomics_to_string([Head, Marker, Tail], Result),
    Shaped = output_truncation{
                  text:Result,
                  truncated:true,
                  total_chars:TotalChars,
                  total_lines:TotalLines,
                  omitted_chars:OmittedChars,
                  first_omitted_line:FirstOmitted,
                  last_omitted_line:LastOmitted,
                  full_output_path:FullPath
              }.

head_cut(Text, HeadBudget, HeadEnd) :-
    last_newline_upto(Text, HeadBudget, Position),
    (   Position >= 0,
        Position * 2 >= HeadBudget
    ->  HeadEnd is Position + 1
    ;   HeadEnd = HeadBudget
    ).

last_newline_upto(_, Start, -1) :-
    Start < 0,
    !.
last_newline_upto(Text, Start, Position) :-
    sub_string(Text, Start, 1, 0, "\n"),
    !,
    Position = Start.
last_newline_upto(Text, Start, Position) :-
    Next is Start - 1,
    last_newline_upto(Text, Next, Position).

tail_cut(Text, TotalChars, TailBudget, TailStart) :-
    Start0 is TotalChars - TailBudget,
    first_newline_from(Text, Start0, TotalChars, Position),
    (   Position < 0
    ->  TailStart = Start0
    ;   Offset is Position - Start0,
        (   Offset * 2 > TailBudget
        ->  TailStart = Start0
        ;   TailStart is Position + 1
        )
    ).

first_newline_from(_, Start, TotalChars, -1) :-
    Start >= TotalChars,
    !.
first_newline_from(Text, Start, _, Position) :-
    sub_string(Text, Start, 1, 0, "\n"),
    !,
    Position = Start.
first_newline_from(Text, Start, TotalChars, Position) :-
    Next is Start + 1,
    first_newline_from(Text, Next, TotalChars, Position).

tail_adjust(_, Tail, _, 0) :-
    starts_with_newline(Tail),
    !.
tail_adjust(Text, _, TailStart, 0) :-
    TailStart > 0,
    Before is TailStart - 1,
    sub_string(Text, Before, 1, 0, "\n"),
    !.
tail_adjust(_, _, _, 1).

marker_text(Head, TotalLines, FirstOmitted, LastOmitted, OmittedChars,
            FullPath, Marker) :-
    (   ends_with_newline(Head)
    ->  Leading = ""
    ;   Leading = "\n"
    ),
    where_text(TotalLines, FullPath, Where),
    LastDisplayed is max(FirstOmitted, LastOmitted),
    format(string(Body),
           "[... ~d chars omitted (lines ~d-~d of ~d).~s ...]~n",
           [OmittedChars,
            FirstOmitted,
            LastDisplayed,
            TotalLines,
            Where]),
    string_concat(Leading, Body, Marker).

where_text(_, none, "").
where_text(TotalLines, Path, Where) :-
    Path \== none,
    format(string(Where),
           " Full output (~d lines): ~s. Search it with grep -n PATTERN ~s, or print a range with sed -n 'START,ENDp' ~s.",
           [TotalLines, Path, Path, Path]).

ends_with_newline(Text) :-
    string_length(Text, Length),
    Length > 0,
    sub_string(Text, _, 1, 0, "\n").

starts_with_newline(Text) :-
    string_length(Text, Length),
    Length > 0,
    sub_string(Text, 0, 1, _, "\n").

count_lines("", 0) :- !.
count_lines(Text, Count) :-
    split_string(Text, "\n", "", Lines),
    length(Lines, SplitCount),
    (   ends_with_newline(Text)
    ->  Count is SplitCount - 1
    ;   Count = SplitCount
    ).

shape_command_output(Text0, Options, Shaped) :-
    require_text(Text0, Text),
    validate_shape_options(Options, MaxChars, Collapse, FullPath),
    string_length(Text, OriginalChars),
    (   Collapse == true
    ->  collapse_carriage_returns(Text, Normalized),
        (   Normalized == Text
        ->  Changed = false
        ;   Changed = true
        )
    ;   Normalized = Text,
        Changed = false
    ),
    truncate_options(FullPath, TruncateOptions),
    truncate_middle(Normalized, MaxChars, TruncateOptions, Truncation),
    Shaped = command_output{
                  text:Truncation.text,
                  truncated:Truncation.truncated,
                  collapsed:Changed,
                  original_chars:OriginalChars,
                  total_chars:Truncation.total_chars,
                  total_lines:Truncation.total_lines,
                  omitted_chars:Truncation.omitted_chars,
                  first_omitted_line:Truncation.first_omitted_line,
                  last_omitted_line:Truncation.last_omitted_line,
                  full_output_path:Truncation.full_output_path
              },
    !.

validate_truncate_options(Options, FullPath) :-
    require_options_list(Options),
    validate_truncate_option_list(Options),
    option_value(full_output_path, Options, none, Path0),
    normalize_full_path(Path0, FullPath),
    !.

validate_truncate_option_list([]).
validate_truncate_option_list([Option|Options]) :-
    allowed_truncate_option(Option),
    !,
    validate_truncate_option_list(Options).
validate_truncate_option_list([Option|_]) :-
    throw(output_fault(invalid_option(Option))).

allowed_truncate_option(full_output_path(_)).

validate_shape_options(Options, MaxChars, Collapse, FullPath) :-
    require_options_list(Options),
    validate_shape_option_list(Options),
    option_value(max_chars, Options, 12000, MaxChars),
    require_positive_integer(MaxChars, max_chars),
    option_value(collapse_carriage_returns, Options, true, Collapse0),
    normalize_boolean(Collapse0, collapse_carriage_returns, Collapse),
    option_value(full_output_path, Options, none, Path0),
    normalize_full_path(Path0, FullPath),
    !.

validate_shape_option_list([]).
validate_shape_option_list([Option|Options]) :-
    allowed_shape_option(Option),
    !,
    validate_shape_option_list(Options).
validate_shape_option_list([Option|_]) :-
    throw(output_fault(invalid_option(Option))).

allowed_shape_option(max_chars(_)).
allowed_shape_option(collapse_carriage_returns(_)).
allowed_shape_option(full_output_path(_)).

require_options_list(Value) :-
    is_list(Value),
    !.
require_options_list(Value) :-
    throw(output_fault(invalid_options(Value))).

option_value(Name, Options, Default, Value) :-
    findall(Arg,
            ( member(Option, Options),
              nonvar(Option),
              compound(Option),
              Option =.. [Name, Arg]
            ),
            Args),
    (   Args = [First|_]
    ->  Value = First
    ;   Value = Default
    ).

truncate_options(none, []).
truncate_options(Path, [full_output_path(Path)]).

normalize_full_path(none, none) :- !.
normalize_full_path(Path0, Path) :-
    require_text(Path0, Path).

normalize_boolean(true, _, true) :- !.
normalize_boolean(false, _, false) :- !.
normalize_boolean(Value, Field, _) :-
    throw(output_fault(invalid_boolean(Field, Value))).

require_text(Value, Text) :-
    string(Value),
    !,
    Text = Value.
require_text(Value, Text) :-
    atom(Value),
    !,
    atom_string(Value, Text).
require_text(Value, _) :-
    throw(output_fault(expected_text(Value))).

require_positive_integer(Value, _) :-
    integer(Value),
    Value > 0,
    !.
require_positive_integer(Value, Field) :-
    throw(output_fault(invalid_integer(Field, Value))).
