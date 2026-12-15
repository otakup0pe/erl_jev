-module(erl_jev_library).

-moduledoc """
Index the question sets that an application supplies. Each version carries
the model and advisory threshold used to evaluate its questions.
""".

-export([new/1, lookup/3]).
-export_type([library/0, definition/0]).

-doc "One version of a named question set.".
-type definition() :: #{
    name := binary(),
    version := pos_integer(),
    model := binary(),
    questions := #{binary() => erl_jev_question:question()},
    threshold := number()
}.

-doc "Question sets indexed by name and version.".
-opaque library() :: #{{binary(), pos_integer()} => definition()}.

-doc """
Build a library from definitions. Each name and version pair must be unique,
the model must be a concrete version such as `jev-1.13.0`, and the threshold
must be from 0 to 1.
""".
-spec new([definition()]) -> {ok, library()} | {error, invalid_definition | duplicate_version}.
new(Definitions) ->
    build(Definitions, #{}).

-doc "Look up an exact version by name. Returns `{error, not_found}` when the pair is absent.".
-spec lookup(library(), binary(), pos_integer()) -> {ok, definition()} | {error, not_found}.
lookup(Library, Name, Version) ->
    case maps:find({Name, Version}, Library) of
        {ok, Definition} -> {ok, Definition};
        error -> {error, not_found}
    end.

build([], Library) ->
    {ok, Library};
build([#{name := Name, version := Version, model := Model, questions := Questions,
         threshold := Threshold} = Definition | Rest], Library)
  when is_integer(Version), Version > 0, is_binary(Model), is_map(Questions), map_size(Questions) > 0,
       is_number(Threshold), Threshold >= 0, Threshold =< 1 ->
    case valid_text(Name) andalso erl_jev_request:valid_model(Model)
         andalso erl_jev_request:valid_questions(Questions) of
        true -> insert({Name, Version}, Definition, Rest, Library);
        false -> {error, invalid_definition}
    end;
build(_, _) ->
    {error, invalid_definition}.

insert(Key, Definition, Rest, Library) ->
    case is_map_key(Key, Library) of
        true -> {error, duplicate_version};
        false -> build(Rest, Library#{Key => Definition})
    end.

valid_text(Text) when is_binary(Text), byte_size(Text) > 0 ->
    unicode:characters_to_binary(Text, utf8, utf8) =:= Text;
valid_text(_) ->
    false.
