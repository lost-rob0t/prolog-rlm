:- module(rlm_rig_render_text,
          [ rlm_rig_render_text_ready/0,
            rig_strip_html/2,
            rig_visible_text/2
          ]).

/** <module> Bounded visible-text extraction for render observations

Pure HTML-to-text so a verifier can look for a marker without carrying markup
into context. Uses SWI's SGML parser to build a DOM, then walks it dropping
`script`, `style` and comment nodes. `library(sgml)` tolerates the malformed
markup real pages send; if parsing fails the caller gets an explicit error so a
verifier can mark the surface inconclusive instead of guessing.

The output is always a single atom with whitespace collapsed.
*/

:- use_module(library(sgml)).

rlm_rig_render_text_ready.

rig_strip_html(HTML, Text) :-
    source_atom(HTML, Source),
    catch(setup_call_cleanup(
              open_string(Source, In),
              load_html(In, DOM, []),
              close(In)),
          Error,
          throw(rig_render_text_error{reason:invalid_html, detail:Error})),
    dom_text(DOM, Chars),
    collapse_ws(Chars, Text).

rig_visible_text(HTML, Text) :- rig_strip_html(HTML, Text).

source_atom(HTML, Source) :-
    (   is_list(HTML)
    ->  atomic_list_concat(HTML, Atom)
    ;   Atom = HTML
    ),
    (   atom(Atom) -> Source = Atom
    ;   string(Atom) -> atom_string(Source, Atom)
    ;   throw(rig_render_text_error{reason:invalid_html, value:Atom})
    ).

/* DOM walk ------------------------------------------------------------- */

dom_text([], []).
dom_text([Node|Rest], Chars) :-
    node_text(Node, NodeChars),
    dom_text(Rest, RestChars),
    append(NodeChars, RestChars, Chars).

node_text(element(Tag, _, _), Chars) :-
    memberchk(Tag, [script, style, noscript, template]),
    !,
    Chars = [].
node_text(element(_, _, Children), [' '|Chars]) :-
    !,
    dom_text(Children, Chars).
node_text(comment(_), []).
node_text(Atom, Chars) :-
    atom(Atom),
    !,
    atom_chars(Atom, Chars).
node_text(Value, Chars) :-
    string(Value),
    !,
    string_chars(Value, Chars).
node_text(_, []).

/* Whitespace ----------------------------------------------------------- */

collapse_ws(Chars, Text) :-
    split_ws(Chars, Words),
    atomic_list_concat(Words, ' ', Text).

split_ws(Chars, Words) :-
    split_ws(Chars, [], Words, []).

split_ws([], Cur, Words, Tail) :-
    !,
    flush_word(Cur, Words, Tail).
split_ws([C|Rest], Cur, Words, Tail) :-
    is_ws(C),
    !,
    flush_word(Cur, Words, Tail0),
    split_ws(Rest, [], Tail0, Tail).
split_ws([C|Rest], Cur, Words, Tail) :-
    split_ws(Rest, [C|Cur], Words, Tail).

flush_word([], Words, Words) :- !.
flush_word(Cur, [Word|Words], Words) :-
    reverse(Cur, Chars),
    atom_chars(Word, Chars).

is_ws(C) :-
    memberchk(C, [' ', '\t', '\r', '\n', '\u00A0']).
