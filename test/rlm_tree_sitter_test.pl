:- begin_tests(rlm_tree_sitter).

:- use_module(library(utf8)).
:- use_module('../prolog/rlm_tree_sitter').

:- dynamic tree_sitter_test_directory/1.
:- prolog_load_context(directory, TestDirectory),
   assertz(tree_sitter_test_directory(TestDirectory)).

fixture_path(Language, Path) :-
    tree_sitter_test_directory(TestDirectory),
    current_prolog_flag(shared_object_extension, Extension),
    atomic_list_concat([Language, Extension], '.', FileName),
    directory_file_path(TestDirectory, 'fixtures/tree-sitter', FixtureDirectory),
    directory_file_path(FixtureDirectory, FileName, Path).

fixture_language(c, tree_sitter_c).
fixture_language(lua, tree_sitter_lua).
fixture_language(query, tree_sitter_query).

load_fixture(Language, Handle) :-
    fixture_language(Language, Symbol),
    fixture_path(Language, Path),
    ts_language_load(Path, Symbol, Handle).

with_parser(Language, Goal) :-
    setup_call_cleanup(
        ( load_fixture(Language, LanguageHandle),
          ts_parser_create(Parser),
          ts_parser_set_language(Parser, LanguageHandle, ok(configured))
        ),
        call(Goal, Parser, LanguageHandle),
        ( ts_parser_close(Parser, _),
          ts_language_close(LanguageHandle, _)
        )
    ).

parse_source(Parser, Source, Tree, Root) :-
    ts_parse_string(Parser, Source, Tree),
    ts_tree_root(Tree, Root).

test(runtime_abi_is_ordered) :-
    ts_runtime_abi(Minimum, Maximum),
    assertion(integer(Minimum)),
    assertion(integer(Maximum)),
    assertion(Minimum =< Maximum).

test(loads_three_grammars_through_one_generic_api) :-
    forall(member(Language, [c,lua,query]),
           setup_call_cleanup(
               load_fixture(Language, Handle),
               ( ts_language_abi(Handle, Abi),
                 ts_language_compatible(Handle,
                                        ok(compatible(Abi, Minimum, Maximum))),
                 assertion(Abi >= Minimum),
                 assertion(Abi =< Maximum)
               ),
               ts_language_close(Handle, _)
           )).

test(missing_library_is_structured,
     [throws(error(tree_sitter_error(load_library, _), rlm_tree_sitter))]) :-
    ts_language_load('/definitely/not/a/tree-sitter-grammar.so',
                     tree_sitter_missing,
                     _).

test(missing_symbol_is_structured,
     [throws(error(tree_sitter_error(load_symbol, _), rlm_tree_sitter))]) :-
    fixture_path(c, Path),
    ts_language_load(Path, tree_sitter_definitely_missing, _).

test(incompatible_grammar_abi_is_rejected_before_parse,
     [throws(error(tree_sitter_error(incompatible_language_abi, _),
                   rlm_tree_sitter))]) :-
    fixture_path('c-incompatible', Path),
    ts_language_load(Path, tree_sitter_c, _).

test(parser_without_language_is_structured,
     [throws(error(tree_sitter_error(parser_without_language, _),
                   rlm_tree_sitter))]) :-
    setup_call_cleanup(ts_parser_create(Parser),
                       ts_parse_string(Parser, "int x;", _),
                       ts_parser_close(Parser, _)).

test(c_parse_traverse_fields_and_ranges) :-
    with_parser(c, c_parse_traverse_fields_and_ranges_).

c_parse_traverse_fields_and_ranges_(Parser, _) :-
    Source = "int add(int a, int b) { return a + b; }",
    setup_call_cleanup(
        parse_source(Parser, Source, Tree, Root),
        ( ts_node_type(Root, translation_unit),
          ts_node_named(Root),
          \+ ts_node_has_error(Root),
          ts_node_start_byte(Root, 0),
          ts_node_end_byte(Root, EndByte),
          assertion(EndByte > 0),
          ts_node_start_point(Root, point(0, 0)),
          ts_node_named_child(Root, 0, Function),
          ts_node_type(Function, function_definition),
          ts_node_field(Function, declarator, Declarator),
          ts_node_type(Declarator, function_declarator),
          ts_node_child_count(Function, ChildCount),
          assertion(ChildCount > 0)
        ),
        ts_tree_close(Tree, _)
    ).

test(lua_parse_via_same_api) :-
    with_parser(lua, lua_parse_via_same_api_).

lua_parse_via_same_api_(Parser, _) :-
    setup_call_cleanup(
        parse_source(Parser, "local answer = 42", Tree, Root),
        ( ts_node_type(Root, Type),
          assertion(atom(Type)),
          \+ ts_node_has_error(Root),
          ts_node_child_count(Root, Count),
          assertion(Count > 0)
        ),
        ts_tree_close(Tree, _)
    ).

test(query_parse_via_same_api) :-
    with_parser(query, query_parse_via_same_api_).

query_parse_via_same_api_(Parser, _) :-
    setup_call_cleanup(
        parse_source(Parser, "(identifier) @name", Tree, Root),
        ( ts_node_type(Root, Type),
          assertion(atom(Type)),
          \+ ts_node_has_error(Root),
          ts_node_child_count(Root, Count),
          assertion(Count > 0)
        ),
        ts_tree_close(Tree, _)
    ).

test(malformed_source_returns_error_bearing_tree) :-
    with_parser(c, malformed_source_returns_error_bearing_tree_).

malformed_source_returns_error_bearing_tree_(Parser, _) :-
    setup_call_cleanup(
        parse_source(Parser, "int main(", Tree, Root),
        ts_node_has_error(Root),
        ts_tree_close(Tree, _)
    ).

test(utf8_ranges_are_byte_offsets) :-
    with_parser(c, utf8_ranges_are_byte_offsets_).

utf8_ranges_are_byte_offsets_(Parser, _) :-
    setup_call_cleanup(
        parse_source(Parser, "/* π */ int x;", Tree, Root),
        ts_node_end_byte(Root, 15),
        ts_tree_close(Tree, _)
    ).

test(child_index_is_validated,
     [throws(error(domain_error(tree_sitter_child_index, 999999), _))]) :-
    with_parser(c, child_index_is_validated_).

child_index_is_validated_(Parser, _) :-
    setup_call_cleanup(
        parse_source(Parser, "int x;", Tree, Root),
        ts_node_child(Root, 999999, _),
        ts_tree_close(Tree, _)
    ).

test(tree_close_invalidates_retained_nodes) :-
    with_parser(c, tree_close_invalidates_retained_nodes_).

tree_close_invalidates_retained_nodes_(Parser, _) :-
    ts_parse_string(Parser, "int x;", Tree),
    ts_tree_root(Tree, Root),
    ts_tree_close(Tree, ok(closed)),
    ts_tree_close(Tree, ok(already_closed)),
    catch(ts_node_type(Root, _), Error, true),
    assertion(Error = error(tree_sitter_error(closed_tree, _), rlm_tree_sitter)).

test(language_may_close_after_parser_retains_it) :-
    load_fixture(c, Language),
    setup_call_cleanup(
        ( ts_parser_create(Parser),
          ts_parser_set_language(Parser, Language, ok(configured)),
          ts_language_close(Language, ok(closed))
        ),
        setup_call_cleanup(
            parse_source(Parser, "int retained = 1;", Tree, Root),
            ts_node_type(Root, translation_unit),
            ts_tree_close(Tree, _)
        ),
        ts_parser_close(Parser, _)
    ).

test(node_keeps_unreferenced_tree_alive) :-
    with_parser(c, node_keeps_unreferenced_tree_alive_).

node_keeps_unreferenced_tree_alive_(Parser, _) :-
    root_without_tree_handle(Parser, Root),
    garbage_collect,
    garbage_collect_atoms,
    ts_node_type(Root, translation_unit).

root_without_tree_handle(Parser, Root) :-
    ts_parse_string(Parser, "int kept = 1;", Tree),
    ts_tree_root(Tree, Root).

test(tree_is_thread_affine) :-
    with_parser(c, tree_is_thread_affine_).

tree_is_thread_affine_(Parser, _) :-
    setup_call_cleanup(
        ( ts_parse_string(Parser, "int x;", Tree),
          message_queue_create(Queue)
        ),
        ( thread_create(thread_tree_result(Tree, Queue), Thread, []),
          thread_get_message(Queue, Result),
          thread_join(Thread, true),
          assertion(Result = error(tree_sitter_error(wrong_thread, _),
                                   rlm_tree_sitter))
        ),
        ( message_queue_destroy(Queue),
          ts_tree_close(Tree, _)
        )
    ).

thread_tree_result(Tree, Queue) :-
    catch(( ts_tree_root(Tree, _),
            Result = unexpected_success
          ),
          Error,
          Result = Error),
    thread_send_message(Queue, Result).

test(parser_and_language_close_are_idempotent) :-
    load_fixture(c, Language),
    ts_parser_create(Parser),
    ts_parser_set_language(Parser, Language, ok(configured)),
    ts_parser_close(Parser, ok(closed)),
    ts_parser_close(Parser, ok(already_closed)),
    ts_language_close(Language, ok(closed)),
    ts_language_close(Language, ok(already_closed)).

test(parser_is_thread_affine) :-
    setup_call_cleanup(
        ( load_fixture(c, Language),
          ts_parser_create(Parser),
          ts_parser_set_language(Parser, Language, ok(configured)),
          message_queue_create(Queue)
        ),
        ( thread_create(thread_parse_result(Parser, Queue), Thread, []),
          thread_get_message(Queue, Result),
          thread_join(Thread, true),
          assertion(Result = error(tree_sitter_error(wrong_thread, _),
                                   rlm_tree_sitter))
        ),
        ( message_queue_destroy(Queue),
          ts_parser_close(Parser, _),
          ts_language_close(Language, _)
        )
    ).

thread_parse_result(Parser, Queue) :-
    catch(( ts_parse_string(Parser, "int x;", Tree),
            ts_tree_close(Tree, _),
            Result = unexpected_success
          ),
          Error,
          Result = Error),
    thread_send_message(Queue, Result).

/* Incremental edit/reparse helpers ------------------------------------ */

source_metric(Source, CharacterIndex, Byte, Point) :-
    string_codes(Source, Codes),
    prefix_codes(CharacterIndex, Codes, Prefix),
    phrase(utf8_codes(Prefix), Bytes),
    length(Bytes, Byte),
    bytes_point(Bytes, 0, 0, Row, Column),
    Point = point(Row, Column).

prefix_codes(0, _, []) :- !.
prefix_codes(Index, [Code|Codes], [Code|Prefix]) :-
    Index > 0,
    Next is Index - 1,
    prefix_codes(Next, Codes, Prefix).

bytes_point([], Row, Column, Row, Column) :- !.
bytes_point([10|Bytes], Row, _, EndRow, EndColumn) :-
    !,
    Row1 is Row + 1,
    bytes_point(Bytes, Row1, 0, EndRow, EndColumn).
bytes_point([_|Bytes], Row, Column, EndRow, EndColumn) :-
    Column1 is Column + 1,
    bytes_point(Bytes, Row, Column1, EndRow, EndColumn).

utf8_byte_length(Text, Length) :-
    string_codes(Text, Codes),
    phrase(utf8_codes(Codes), Bytes),
    length(Bytes, Length).

make_edit(OldSource,
          StartCharacter,
          OldEndCharacter,
          Replacement,
          NewSource,
          Edit) :-
    assertion(StartCharacter =< OldEndCharacter),
    sub_string(OldSource, 0, StartCharacter, _, Prefix),
    string_concat(Prefix, Replacement, PrefixReplacement),
    sub_string(OldSource, OldEndCharacter, _, 0, Suffix),
    string_concat(PrefixReplacement, Suffix, NewSource),
    source_metric(OldSource, StartCharacter, StartByte, StartPoint),
    source_metric(OldSource, OldEndCharacter, OldEndByte, OldEndPoint),
    utf8_byte_length(Replacement, ReplacementBytes),
    NewEndByte is StartByte + ReplacementBytes,
    string_length(Replacement, ReplacementCharacters),
    NewEndCharacter is StartCharacter + ReplacementCharacters,
    source_metric(NewSource,
                  NewEndCharacter,
                  NewEndByteCheck,
                  NewEndPoint),
    assertion(NewEndByteCheck =:= NewEndByte),
    Edit = input_edit{start_byte:StartByte,
                      old_end_byte:OldEndByte,
                      new_end_byte:NewEndByte,
                      start_point:StartPoint,
                      old_end_point:OldEndPoint,
                      new_end_point:NewEndPoint}.

with_edited_tree(Language, OldSource, Start, OldEnd, Replacement, NewSource,
                 OldTree, NewTree, Edit) :-
    with_parser(Language, edited_tree_(OldSource,
                                       Start,
                                       OldEnd,
                                       Replacement,
                                       NewSource,
                                       OldTree,
                                       NewTree,
                                       Edit)).

edited_tree_(OldSource,
             Start,
             OldEnd,
             Replacement,
             NewSource,
             Parser,
             OldTree,
             NewTree,
             Edit) :-
    ts_parse_string(Parser, OldSource, OldTree),
    make_edit(OldSource, Start, OldEnd, Replacement, NewSource, Edit),
    ts_tree_edit(OldTree, Edit, ok(edited)),
    ts_reparse(Parser, OldTree, NewSource, NewTree).

assert_valid_changed_ranges(Ranges) :-
    is_list(Ranges),
    forall(member(Range, Ranges),
           (   dict_keys(Range, Keys),
               sort(Keys,
                    [end_byte, end_point, start_byte, start_point]),
               integer(Range.start_byte),
               integer(Range.end_byte),
               Range.start_byte =< Range.end_byte,
               Range.start_point = point(_, _),
               Range.end_point = point(_, _)
           )).

test(incremental_single_byte_insertion_reuses_old_tree) :-
    with_parser(c, incremental_single_byte_insertion).

incremental_single_byte_insertion(Parser, _) :-
    OldSource = "int a;",
    NewSource = "int a;\n",
    setup_call_cleanup(
        ( ts_parse_string(Parser, OldSource, OldTree),
          ts_tree_edit(OldTree,
                       input_edit{start_byte:6,
                                  old_end_byte:6,
                                  new_end_byte:7,
                                  start_point:point(0, 6),
                                  old_end_point:point(0, 6),
                                  new_end_point:point(1, 0)},
                       ok(edited)),
          ts_reparse(Parser, OldTree, NewSource, NewTree)
        ),
        ( ts_tree_root(OldTree, OldRoot),
          ts_tree_root(NewTree, NewRoot),
          ts_node_type(NewRoot, translation_unit),
          \+ ts_node_has_error(NewRoot),
          \+ ts_node_has_error(OldRoot),
          ts_node_end_byte(NewRoot, 7),
          ts_node_named_child_count(NewRoot, 1),
          ts_tree_changed_ranges(OldTree, NewTree, Ranges),
          assert_valid_changed_ranges(Ranges),
          assertion(Ranges \== []),
          forall(member(Range, Ranges),
                 assertion(Range.end_byte =< 7))
        ),
        ( ts_tree_close(NewTree, _),
          ts_tree_close(OldTree, _)
        )
    ).

test(incremental_deletion_and_replacement_reparse) :-
    setup_call_cleanup(
        load_fixture(c, Language),
        setup_call_cleanup(
            ( ts_parser_create(Parser),
              ts_parser_set_language(Parser, Language, ok(configured))
            ),
            ( deletion_case(Parser),
              replacement_case(Parser)
            ),
            ts_parser_close(Parser, _)
        ),
        ts_language_close(Language, _)
    ).

deletion_case(Parser) :-
    OldSource = "int alpha;\nint beta;",
    setup_call_cleanup(
        edited_tree_(OldSource, 10, 20, "", "int alpha;", Parser,
                     OldTree, NewTree, _),
        ( ts_tree_root(NewTree, NewRoot),
          ts_node_type(NewRoot, translation_unit),
          \+ ts_node_has_error(NewRoot),
          ts_node_end_byte(NewRoot, 10),
          ts_node_named_child_count(NewRoot, 1),
          ts_tree_changed_ranges(OldTree, NewTree, Ranges),
          assert_valid_changed_ranges(Ranges)
        ),
        ( ts_tree_close(NewTree, _),
          ts_tree_close(OldTree, _)
        )
    ).

replacement_case(Parser) :-
    NewSource = "int answer;",
    setup_call_cleanup(
        edited_tree_( "int alpha;", 4, 9, "answer", NewSource,
                     Parser, OldTree, NewTree, _),
        ( ts_tree_root(NewTree, NewRoot),
          \+ ts_node_has_error(NewRoot),
          ts_node_end_byte(NewRoot, 11),
          ts_tree_changed_ranges(OldTree, NewTree, Ranges),
          assert_valid_changed_ranges(Ranges)
        ),
        ( ts_tree_close(NewTree, _),
          ts_tree_close(OldTree, _)
        )
    ).

test(incremental_unicode_edit_uses_utf8_bytes_and_points) :-
    with_parser(c, incremental_unicode_edit_uses_utf8_bytes_and_points_).

incremental_unicode_edit_uses_utf8_bytes_and_points_(Parser, _) :-
    OldSource = "/* π */ int alpha;",
    NewSource = "/* π */ int βeta;",
    string_length(OldSource, OldLength),
    string_length(NewSource, NewLength),
    OldEndCharacter is 12 + 5,
    setup_call_cleanup(
        edited_tree_(OldSource,
                     12,
                     OldEndCharacter,
                     "βeta",
                     NewSource,
                     Parser,
                     OldTree,
                     NewTree,
                     Edit),
        ( Edit.start_byte =:= 13,
          Edit.new_end_byte =:= 18,
          Edit.start_point = point(0, 13),
          Edit.new_end_point = point(0, 18),
          ts_tree_root(NewTree, NewRoot),
          \+ ts_node_has_error(NewRoot),
          utf8_byte_length(NewSource, ExpectedEnd),
          ts_node_end_byte(NewRoot, ExpectedEnd),
          ts_tree_changed_ranges(OldTree, NewTree, Ranges),
          assert_valid_changed_ranges(Ranges)
        ),
        ( ts_tree_close(NewTree, _),
          ts_tree_close(OldTree, _)
        )
    ),
    assertion(NewLength > 0),
    assertion(OldLength > 0).

test(incremental_edit_adjacent_to_syntax_error_recovers) :-
    with_parser(c, incremental_edit_adjacent_to_syntax_error_recovers_).

incremental_edit_adjacent_to_syntax_error_recovers_(Parser, _) :-
    OldSource = "int f() { return 1;",
    NewSource = "int f() { return 1; }",
    string_length(OldSource, OldEndCharacter),
    setup_call_cleanup(
        ( ts_parse_string(Parser, OldSource, OldTree),
          ts_tree_root(OldTree, OldRoot),
          ts_node_has_error(OldRoot),
          make_edit(OldSource,
                    OldEndCharacter,
                    OldEndCharacter,
                    " }",
                    NewSource,
                    Edit),
          ts_tree_edit(OldTree, Edit, ok(edited)),
          ts_reparse(Parser, OldTree, NewSource, NewTree)
        ),
        ( ts_tree_root(NewTree, NewRoot),
          \+ ts_node_has_error(NewRoot),
          ts_node_type(NewRoot, translation_unit),
          ts_tree_changed_ranges(OldTree, NewTree, Ranges),
          assert_valid_changed_ranges(Ranges),
          assertion(Ranges \== [])
        ),
        ( ts_tree_close(NewTree, _),
          ts_tree_close(OldTree, _)
        )
    ).

test(scope_changing_edit_updates_function_structure) :-
    with_parser(c, scope_changing_edit_updates_function_structure_).

scope_changing_edit_updates_function_structure_(Parser, _) :-
    OldSource = "int f() { return 1; }\nint g() { return 2; }",
    NewSource = "int f() { int x = 2; return 1; }\nint g() { return 2; }",
    setup_call_cleanup(
        edited_tree_(OldSource,
                     10,
                     10,
                     "int x = 2; ",
                     NewSource,
                     Parser,
                     OldTree,
                     NewTree,
                     _),
        ( ts_tree_root(NewTree, NewRoot),
          ts_tree_root(OldTree, EditedOldRoot),
          \+ ts_node_has_error(NewRoot),
          ts_node_named_child_count(NewRoot, 2),
          ts_node_named_child(NewRoot, 0, Function),
          ts_node_type(Function, function_definition),
          ts_node_field(Function, body, NewBody),
          ts_node_named_child_count(NewBody, NewBodyChildren),
          ts_node_named_child_count(EditedOldRoot, 2),
          ts_node_named_child(EditedOldRoot, 0, OldFunction),
          ts_node_field(OldFunction, body, OldBody),
          ts_node_named_child_count(OldBody, OldBodyChildren),
          assertion(NewBodyChildren > OldBodyChildren),
          ts_tree_changed_ranges(OldTree, NewTree, Ranges),
          assert_valid_changed_ranges(Ranges),
          assertion(Ranges \== [])
        ),
        ( ts_tree_close(NewTree, _),
          ts_tree_close(OldTree, _)
        )
    ).

test(old_tree_close_after_reparse_keeps_new_tree_usable) :-
    with_parser(c, old_tree_close_after_reparse_keeps_new_tree_usable_).

old_tree_close_after_reparse_keeps_new_tree_usable_(Parser, _) :-
    setup_call_cleanup(
        ( ts_parse_string(Parser, "int a;", OldTree),
          ts_tree_edit(OldTree,
                       input_edit{start_byte:6,
                                  old_end_byte:6,
                                  new_end_byte:12,
                                  start_point:point(0, 6),
                                  old_end_point:point(0, 6),
                                  new_end_point:point(0, 12)},
                       ok(edited)),
          ts_reparse(Parser, OldTree, "int a; int b;", NewTree)
        ),
        ( ts_tree_close(OldTree, ok(closed)),
          ts_tree_root(NewTree, Root),
          ts_node_type(Root, translation_unit),
          ts_node_named_child_count(Root, 2)
        ),
        ts_tree_close(NewTree, _)
    ).

test(incremental_edit_rejects_unknown_or_missing_keys,
     [throws(error(domain_error(tree_sitter_input_edit_keys, _), _))]) :-
    with_parser(c, incremental_edit_rejects_unknown_or_missing_keys_).

incremental_edit_rejects_unknown_or_missing_keys_(Parser, _) :-
    setup_call_cleanup(
        ts_parse_string(Parser, "int x;", Tree),
        ts_tree_edit(Tree,
                     input_edit{start_byte:0,
                                old_end_byte:0,
                                new_end_byte:0,
                                start_point:point(0, 0),
                                old_end_point:point(0, 0),
                                new_end_point:point(0, 0),
                                extra:ignored},
                     _),
        ts_tree_close(Tree, _)
    ).

test(parse_string_rejects_nonvariable_tree_target_and_keeps_parser_usable) :-
    with_parser(c, parse_string_rejects_nonvariable_tree_target_).

parse_string_rejects_nonvariable_tree_target_(Parser, _) :-
    setup_call_cleanup(
        ts_parse_string(Parser, "int keep;", KeepTree),
        ( forall(between(1, 100, _),
                 ( \+ ts_parse_string(Parser, "int y;", bad_target),
                   \+ ts_parse_string(Parser, "int y;", KeepTree),
                   \+ ts_parse_string(Parser, "int y;", 42)
                 )),
          garbage_collect,
          garbage_collect_atoms,
          ts_tree_root(KeepTree, KeepRoot),
          ts_node_type(KeepRoot, translation_unit),
          ts_node_named_child_count(KeepRoot, 1),
          ts_parse_string(Parser, "int answer = 42;", Tree),
          ts_tree_root(Tree, Root),
          ts_node_type(Root, translation_unit),
          \+ ts_node_has_error(Root),
          ts_node_named_child_count(Root, 1)
        ),
        ( ( var(Tree)
          ->  true
          ;   ts_tree_close(Tree, _)
          ),
          ts_tree_close(KeepTree, _)
        )
    ).

test(reparse_rejects_nonvariable_tree_target_and_keeps_old_tree_usable) :-
    with_parser(c, reparse_rejects_nonvariable_tree_target_).

reparse_rejects_nonvariable_tree_target_(Parser, _) :-
    OldSource = "int x;",
    NewSource = "int x; int z;",
    setup_call_cleanup(
        ts_parse_string(Parser, OldSource, OldTree),
        ( forall(between(1, 100, _),
                 ( \+ ts_reparse(Parser, OldTree, "int y;", bad_target),
                   \+ ts_reparse(Parser, OldTree, "int y;", OldTree),
                   \+ ts_reparse(Parser, OldTree, "int y;", 42)
                 )),
          garbage_collect,
          garbage_collect_atoms,
          ts_tree_root(OldTree, OldRoot),
          ts_node_type(OldRoot, translation_unit),
          ts_node_named_child_count(OldRoot, 1),
          make_edit(OldSource, 6, 6, " int z;", NewSource, Edit),
          ts_tree_edit(OldTree, Edit, ok(edited)),
          ts_reparse(Parser, OldTree, NewSource, NewTree),
          ts_tree_root(NewTree, NewRoot),
          ts_node_type(NewRoot, translation_unit),
          ts_node_named_child_count(NewRoot, 2)
        ),
        ( ( var(NewTree)
          ->  true
          ;   ts_tree_close(NewTree, _)
          ),
          ts_tree_close(OldTree, _)
        )
    ).

test(reparse_rejects_old_tree_from_different_grammar,
     [throws(error(tree_sitter_error(language_mismatch, _),
                   rlm_tree_sitter))]) :-
    setup_call_cleanup(
        load_fixture(c, CLanguage),
        setup_call_cleanup(
            load_fixture(lua, LuaLanguage),
            setup_call_cleanup(
                ( ts_parser_create(CParser),
                  ts_parser_set_language(CParser, CLanguage, ok(configured)),
                  ts_parse_string(CParser, "int x;", OldTree),
                  ts_parser_create(LuaParser),
                  ts_parser_set_language(LuaParser, LuaLanguage, ok(configured))
                ),
                ts_reparse(LuaParser, OldTree, "int y;", _),
                ( ts_parser_close(LuaParser, _),
                  ts_tree_close(OldTree, _),
                  ts_parser_close(CParser, _)
                )
            ),
            ts_language_close(LuaLanguage, _)
        ),
        ts_language_close(CLanguage, _)
    ).

:- end_tests(rlm_tree_sitter).
