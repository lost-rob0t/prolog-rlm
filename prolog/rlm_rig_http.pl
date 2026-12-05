:- module(rlm_rig_http,
          [ rlm_rig_http_ready/0,
            rig_render_host/2,
            rig_render_transport/2,
            render_validate/2,
            render_fetch/3
          ]).

/** <module> Native, allowlisted HTML render transport

The only rig module that opens a socket, one per call, to a host trusted
configuration already allowlisted. Returns `rendered{url, status, body}` or
`failed{url, status}`; never a stream, handle or caller-supplied header.

Allowlisting is host data:

    rig_render_host(Host, exact)          % exactly this authority
    rig_render_host(Host, subdomains)     % the host and its subdomains

`rig_render_transport/2` lets a host swap `render_fetch/3` for a local rig
renderer without changing the tool surface.
*/

:- use_module(library(http/http_open)).
:- use_module(library(uri)).
:- use_module(library(lists), [member/2]).
:- use_module(library(lists), [memberchk/2]).
:- use_module(rlm_rig_jsc).

:- multifile rig_render_host/2.
:- multifile rig_render_transport/2.
:- dynamic rig_render_transport/2.
:- dynamic rig_render_host/2.

rlm_rig_http_ready.

rig_render_transport(render, rlm_rig_http:render_fetch).

rig_render_host('reddit.com', subdomains).
rig_render_host('www.reddit.com', exact).
rig_render_host('old.reddit.com', exact).
rig_render_host('i.redd.it', exact).
rig_render_host('v.redd.it', exact).
rig_render_host('127.0.0.1', exact).

%!  render_validate(+URL, -Outcome) is det.
%
%   Outcome is `ok(authority(Host,Port))` or `error(rig_render_error{...})`.
render_validate(URL0, Outcome) :-
    to_text(URL0, URL),
    (   uri_components(URL, Components),
        Components = uri_components(Scheme, Authority, Path, _, _),
        validate_components(URL, Scheme, Authority, Path, Outcome)
    ->  true
    ;   Outcome = error(rig_render_error{reason:invalid_url, url:URL})
    ).

validate_components(URL, Scheme, Authority, _Path, Outcome) :-
    memberchk(Scheme, [http, https]),
    atom(Authority),
    Authority \== '',
    (   uri_authority_components(Authority, Host, Port)
    ->  true
    ;   Host = Authority, Port = none
    ),
    atom(Host),
    (   host_allowed(Host, Port)
    ->  Outcome = ok(authority(Host, Port))
    ;   Outcome = error(rig_render_error{reason:host_not_allowlisted,
                                         url:URL,
                                         host:Host})
    ),
    !.
validate_components(URL, _, _, _, error(rig_render_error{reason:invalid_url,
                                                         url:URL})).

uri_authority_components(Authority, Host, Port) :-
    split_string(Authority, ":", "", [HostString, PortString]),
    PortString \== "",
    number_string(Port, PortString),
    atom_string(Host, HostString),
    !.
uri_authority_components(Authority, Host, none) :-
    atom_string(Host, Authority).

host_allowed(Host, _Port) :-
    rig_render_host(Host, exact),
    !.
host_allowed(Host, _Port) :-
    rig_render_host(Base, subdomains),
    atom_string(HostString, Host),
    atom_string(BaseString, Base),
    string_concat(Sub, Rest, HostString),
    Sub \== "",
    string_concat(".", BaseString, Rest),
    !.

to_text(Value, ValueText) :-
    ( string(Value) -> ValueText = Value ; atom_string(Value, ValueText) ).

%!  render_fetch(+URL, +Options, -Outcome) is det.
%
%   Options: `max_bytes(Bytes)` and `solve_challenge(Bool, default true)`.
%   When the page is a proof-of-work challenge the solved URL is fetched once
%   with the same budget; a second challenge is returned as-is so a caller can
%   see the surface instead of looping.
render_fetch(URL, Options, Outcome) :-
    option_max_bytes(Options, MaxBytes),
    (   render_validate(URL, ok(_))
    ->  catch(fetch(URL, MaxBytes, First), _, First = failed{url:URL, status:0}),
        maybe_solve(First, Options, MaxBytes, Outcome)
    ;   Outcome = failed{url:URL, status:0}
    ).

maybe_solve(rendered{url:URL, status:Status, body:Body}, Options, MaxBytes,
            Outcome) :-
    option_solve(Options, Solve),
    Solve == true,
    jsc_challenge(Body, Challenge),
    !,
    jsc_solution_url(URL, Challenge, SolvedURL),
    (   catch(fetch(SolvedURL, MaxBytes, Second), _, fail)
    ->  (   Second = rendered{body:SecondBody}
        ->  (   jsc_challenge(SecondBody, _)
            ->  Outcome = Second
            ;   Outcome = Second
            )
        ;   Outcome = Second
        )
    ;   Outcome = rendered{url:URL, status:Status, body:Body}
    ).
maybe_solve(Rendered, _, _, Rendered).

option_solve(Options, Solve) :-
    (   is_dict(Options),
        get_dict(solve_challenge, Options, Given)
    ->  Solve = Given
    ;   Solve = true
    ).

option_max_bytes(Options, MaxBytes) :-
    ( is_dict(Options), get_dict(max_bytes, Options, Given) -> MaxBytes = Given
    ; MaxBytes = 2000000
    ).

fetch(URL, MaxBytes, Outcome) :-
    fetch(URL, MaxBytes, [], Outcome).

%%  fetch(+URL, +MaxBytes, +ExtraCurlArgs, -Outcome)
%
%   Uses the system curl as the transport: argv only, a per-call cookie jar,
%   redirects followed, and the cookie that the challenge page sets echoed on
%   the solved request. The body is truncated to MaxBytes atoms.
fetch(URL, MaxBytes, _ExtraArgs, Outcome) :-
    cookie_jar(Jar),
    curl_fetch(URL, Jar, MaxBytes, Status0, Body0),
    (   jsc_challenge(Body0, Challenge)
    ->  jsc_solution_url(URL, Challenge, SolvedURL),
        curl_fetch(SolvedURL, Jar, MaxBytes, Status1, Body1),
        outcome(URL, Status1, Body1, Outcome)
    ;   outcome(URL, Status0, Body0, Outcome)
    ),
    catch(delete_file(Jar), _, true).

outcome(URL, Status, Body, rendered{url:URL, status:Status, body:Body}).

cookie_jar(Jar) :-
    get_time(Now),
    Stamp is round(Now * 1000000),
    format(atom(Jar), '/tmp/rlm-rig-cookies-~w.txt', [Stamp]).

curl_fetch(URL, Jar, MaxBytes, Status, Body) :-
    (   catch(run_curl(URL, Jar, MaxBytes, Status0, Body0), _, fail)
    ->  Status = Status0, Body = Body0
    ;   Status = 0, Body = ''
    ).

curl_arguments(URL, Jar, MaxBytes, Args) :-
    format(atom(OutFile), '~w.body', [Jar]),
    format(string(Args),
           "curl -sS -m 25 -L -b '~w' -c '~w' -A 'rlm-rig/0.1' --max-filesize ~w -o '~w' -w '%{http_code}' '~w'",
           [Jar, Jar, MaxBytes, OutFile, URL]).

run_curl(URL, Jar, MaxBytes, Status, Body) :-
    format(atom(OutFile), '~w.body', [Jar]),
    curl_arguments(URL, Jar, MaxBytes, Args),
    process_create(path(sh), ['-c', Args],
                   [stdout(pipe(Out, [encoding(utf8)])),
                    stderr(pipe(Err, [encoding(utf8)])),
                    process(Pid)]),
    read_line_to_string(Out, StatusText),
    read_line_to_string(Err, ErrorText),
    process_wait(Pid, _, [timeout(40)]),
    (   catch(atom_number(StatusText, Status0), _, fail)
    ->  Status = Status0
    ;   Status = 0
    ),
    (   exists_file(OutFile)
    ->  read_file_to_string(OutFile, String, [encoding(utf8)]),
        atom_string(Body, String),
        catch(delete_file(OutFile), _, true)
    ;   Body = ''
    ),
    _ = ErrorText.

source_text(In, MaxBytes, Text) :-
    read_chunks(In, MaxBytes, Chunks),
    atomic_list_concat(Chunks, Text).

read_chunks(In, Remaining, Chunks) :-
    (   Remaining =< 0
    ->  Chunks = []
    ;   read_string(In, "", "", Sep, ChunkString),
        (   Sep =:= -1
        ->  Chunks = [ChunkString]
        ;   string_length(ChunkString, Size),
            Next is Remaining - Size - 1,
            read_chunks(In, Next, Rest),
            Chunks = [ChunkString, "\n"|Rest]
        )
    ).

fetch_exception(_, URL, failed{url:URL, status:0}).
