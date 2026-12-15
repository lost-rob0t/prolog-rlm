:- begin_tests(rlm_completion_images).

/* Issue #592: the bounded images option. Image specs ride the planner turn
   as chain-schema image_url content parts; without images the user message
   stays a plain string. */

:- use_module('../prolog/rlm_completion').
:- use_module('support/completion_test_support').

expect_ok(ok(Result), Result) :- !.
expect_ok(Outcome, _) :-
    throw(error(unexpected_completion_outcome(Outcome),
                context(rlm_completion_images, expected_ok))).

expect_error(error(Error), Error) :- !.
expect_error(Outcome, _) :-
    throw(error(unexpected_completion_outcome(Outcome),
                context(rlm_completion_images, expected_error))).

base_caps([rlm, model(openrouter)]).
base_child_caps([rlm, model(openrouter)]).

planner_options(Images, Options) :-
    base_caps(Caps),
    base_child_caps(ChildCaps),
    (   Images == none
    ->  ImageOptions = []
    ;   ImageOptions = [images(Images)]
    ),
    append(ImageOptions,
           [ planner_handler(completion_test_support:capture_planner),
             capabilities(Caps),
             child_capabilities(ChildCaps)
           ],
           Options).

run_turn(Images, Query, Outcome) :-
    planner_options(Images, Options),
    rlm_completion(Query, text("opaque context body"), Options, Outcome).

png_url("data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==").

jpeg_url("data:image/jpeg;base64,/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAQAAAAAAAAAAAAAAAAAAAAX/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AJgA/9k=").

oversize_payload(Payload) :-
    length(Codes, 6000001),
    maplist(=(0'A), Codes),
    string_codes(Payload, Codes).

https_image(Index, image_url(Url)) :-
    format(string(Url), "https://example.invalid/img/~d.png", [Index]).

planner_user_message(Request, User) :-
    last(Request.messages, User),
    User.role == user.

test(images_reach_the_planner_wire,
     [setup(completion_test_support:reset_calls)]) :-
    png_url(DataUrl),
    run_turn([image_url(DataUrl, low)],
             "describe the capture",
             Outcome),
    expect_ok(Outcome, _Result),
    completion_test_support:last_planner_request(Request),
    planner_user_message(Request, User),
    User.content = [TextPart, ImagePart],
    TextPart.type == text,
    string(TextPart.text),
    ImagePart.type == image_url,
    ImagePart.image_url.url == DataUrl,
    ImagePart.image_url.detail == low.

test(images_absent_keeps_plain_string,
     [setup(completion_test_support:reset_calls)]) :-
    run_turn(none, "plain turn", Outcome),
    expect_ok(Outcome, _Result),
    completion_test_support:last_planner_request(Request),
    planner_user_message(Request, User),
    string(User.content),
    once(sub_string(User.content, _, _, _, "plain turn")).

test(default_detail_is_auto,
     [setup(completion_test_support:reset_calls)]) :-
    jpeg_url(DataUrl),
    run_turn([image_url(DataUrl)], "look", Outcome),
    expect_ok(Outcome, _Result),
    completion_test_support:last_planner_request(Request),
    planner_user_message(Request, User),
    [_TextPart, ImagePart] = User.content,
    ImagePart.image_url.detail == auto.

test(rejects_unsupported_data_mime) :-
    run_turn([image_url("data:image/bmp;base64,AAAA")], "look", Outcome),
    expect_error(Outcome, Error),
    Error.kind == invalid_images.

test(rejects_http_scheme) :-
    run_turn([image_url("http://example.invalid/img.png")], "look", Outcome),
    expect_error(Outcome, Error),
    Error.kind == invalid_images.

test(rejects_oversize_payload) :-
    oversize_payload(Payload),
    format(string(Url), "data:image/png;base64,~s", [Payload]),
    run_turn([image_url(Url)], "look", Outcome),
    expect_error(Outcome, Error),
    Error.kind == invalid_images.

test(rejects_more_than_eight_images) :-
    findall(Image, ( between(1, 9, Index),
                     https_image(Index, Image) ),
            Images),
    run_turn(Images, "look", Outcome),
    expect_error(Outcome, Error),
    Error.kind == invalid_images.

test(rejects_non_list_images) :-
    run_turn(image_url("https://example.invalid/img.png"), "look", Outcome),
    expect_error(Outcome, Error),
    Error.kind == invalid_images.

:- end_tests(rlm_completion_images).
