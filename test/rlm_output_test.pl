:- begin_tests(rlm_output).

:- use_module('../prolog/rlm_output').

test(collapses_carriage_return_progress_frames_per_line) :-
    Input = "downloading 10%\rdownloading 50%\rdownloading 100%\ndone\n",
    collapse_carriage_returns(Input, Output),
    assertion(Output == "downloading 100%\ndone\n").

test(keeps_last_nonempty_carriage_return_frame) :-
    collapse_carriage_returns("working...\r\rcleared\r   \r", Output),
    assertion(Output == "   ").

test(collapses_only_trailing_nonempty_frame_after_empty_reset) :-
    collapse_carriage_returns("working...\r\r", Output),
    assertion(Output == "working...").

test(treats_crlf_as_line_ending_not_progress_bar) :-
    collapse_carriage_returns("a\r\nb\r\n", Output),
    assertion(Output == "a\nb\n").

test(treats_only_inner_carriage_returns_as_progress_frames) :-
    collapse_carriage_returns("start\rfinish\r\ndone\r", Output),
    assertion(Output == "finish\ndone").

test(leaves_text_without_carriage_returns_unchanged) :-
    collapse_carriage_returns("alpha\nbeta", Output),
    assertion(Output == "alpha\nbeta").

test(collapse_value_handles_nested_json_data) :-
    Input = json{output:"old frame\rfinal frame",
                 nested:[json{line:"a\rb"}],
                 count:2},
    collapse_value_carriage_returns(Input, Output),
    assertion(Output.output == "final frame"),
    assertion(Output.nested == [json{line:"b"}]),
    assertion(Output.count == 2),
    assertion(Input.output == "old frame\rfinal frame").

test(truncates_middle_on_line_boundaries_with_marker) :-
    lines(20, Lines),
    atomics_to_string(Lines, "\n", Text),
    truncate_middle(Text, 120, Shaped),
    assertion(Shaped.truncated == true),
    assertion(Shaped.omitted_chars > 0),
    assertion(Shaped.total_lines == 20),
    assertion(Shaped.first_omitted_line =< Shaped.last_omitted_line),
    assertion(sub_string(Shaped.text, _, _, _, "chars omitted (lines ")),
    assertion(sub_string(Shaped.text, _, _, _, "line-1")),
    assertion(sub_string(Shaped.text, _, _, _, "line-20")),
    \+ sub_string(Shaped.text, _, _, _, "line-10").

test(short_output_is_not_truncated) :-
    truncate_middle("short\n", 120, Shaped),
    assertion(Shaped.text == "short\n"),
    assertion(Shaped.truncated == false),
    assertion(Shaped.omitted_chars == 0),
    assertion(Shaped.total_lines == 1).

test(truncation_marker_includes_full_output_path_hints) :-
    lines(20, Lines),
    atomics_to_string(Lines, "\n", Text),
    truncate_middle(Text,
                    120,
                    [full_output_path("/tmp/full.log")],
                    Shaped),
    assertion(Shaped.full_output_path == "/tmp/full.log"),
    assertion(sub_string(Shaped.text,
                         _,
                         _,
                         _,
                         "Full output (20 lines): /tmp/full.log.")),
    assertion(sub_string(Shaped.text,
                         _,
                         _,
                         _,
                         "Search it with grep -n PATTERN /tmp/full.log")),
    assertion(sub_string(Shaped.text,
                         _,
                         _,
                         _,
                         "sed -n 'START,ENDp' /tmp/full.log")).

test(shape_command_output_collapses_progress_before_truncating) :-
    numlist(1, 20, Numbers),
    findall(Line,
            ( member(N, Numbers),
              format(string(Line), "step ~w: old-frame\rstep ~w: final-frame~n", [N, N])
            ),
            Lines),
    atomics_to_string(Lines, Text),
    string_length(Text, OriginalChars),
    shape_command_output(Text, [max_chars(200)], Shaped),
    assertion(Shaped.collapsed == true),
    assertion(Shaped.original_chars == OriginalChars),
    assertion(Shaped.truncated == true),
    assertion(sub_string(Shaped.text, _, _, _, "final-frame")),
    \+ sub_string(Shaped.text, _, _, _, "old-frame").

test(shape_command_output_default_budget_is_12000_chars) :-
    length(Codes, 14000),
    maplist(=(0'x), Codes),
    string_codes(Text, Codes),
    shape_command_output(Text, [], Shaped),
    assertion(Shaped.truncated == true),
    assertion(Shaped.omitted_chars > 0).

test(shape_command_output_can_disable_collapse) :-
    shape_command_output("old\rnew",
                         [max_chars(120), collapse_carriage_returns(false)],
                         Shaped),
    assertion(Shaped.collapsed == false),
    assertion(Shaped.text == "old\rnew").

test(invalid_max_chars_is_rejected) :-
    catch(truncate_middle("text", 0, _), Error, true),
    assertion(Error == output_fault(invalid_integer(max_chars, 0))).

test(unknown_shape_option_is_rejected) :-
    catch(shape_command_output("text", [unknown_option(x)], _), Error, true),
    assertion(Error == output_fault(invalid_option(unknown_option(x)))).

lines(Count, Lines) :-
    numlist(1, Count, Numbers),
    findall(Line,
            ( member(N, Numbers),
              format(string(Line), "line-~w", [N])
            ),
            Lines).
