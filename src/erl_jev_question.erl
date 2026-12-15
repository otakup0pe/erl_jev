-module(erl_jev_question).

-moduledoc """
Construct typed questions for a TypeSafe System One evaluation.
""".

-export([noul/1, choice/2, score/2, validate/1]).
-export_type([question/0]).

-doc "A question to pass in a batch, constructed by this module.".
-opaque question() :: #{binary() => binary() | [criterion()] | #{binary() => criterion()}}.

-type criterion() :: binary() | null.
-type validation_error() :: invalid_instructions | invalid_criteria | invalid_question.
-type result() :: {ok, question()} | {error, validation_error()}.

-doc "Ask whether a statement holds for the supplied state. The answer is a probability from 0 to 1.".
-spec noul(binary()) -> result().
noul(Instructions) ->
    new(#{<<"type">> => <<"noul">>, <<"instructions">> => Instructions}).

-doc "Ask the model to choose from one to 255 binary option IDs. An option description can be `null`.".
-spec choice(binary(), #{binary() => criterion()}) -> result().
choice(Instructions, Options) ->
    new(#{
        <<"type">> => <<"choice">>,
        <<"instructions">> => Instructions,
        <<"criteria">> => Options
    }).

-doc "Ask the model to score the state against two to ten levels, ordered from lowest to highest.".
-spec score(binary(), [criterion()]) -> result().
score(Instructions, Levels) ->
    new(#{
        <<"type">> => <<"score">>,
        <<"instructions">> => Instructions,
        <<"criteria">> => Levels
    }).

new(Question) ->
    case validate(Question) of
        ok -> {ok, Question};
        {error, _} = Error -> Error
    end.

-doc false.
-spec validate(term()) -> ok | {error, validation_error()}.
validate(#{<<"type">> := Type, <<"instructions">> := Instructions} = Question) ->
    case valid_text(Instructions) of
        true -> validate_criteria(Type, Question);
        false -> {error, invalid_instructions}
    end;
validate(_) ->
    {error, invalid_question}.

validate_criteria(<<"noul">>, Question) when map_size(Question) =:= 2 ->
    ok;
validate_criteria(<<"choice">>, #{<<"criteria">> := Options} = Question)
  when map_size(Question) =:= 3, is_map(Options),
       map_size(Options) >= 1, map_size(Options) =< 255 ->
    criteria_result(lists:all(fun valid_option/1, maps:to_list(Options)));
validate_criteria(<<"score">>, #{<<"criteria">> := Levels} = Question)
  when map_size(Question) =:= 3, is_list(Levels), length(Levels) >= 2, length(Levels) =< 10 ->
    criteria_result(lists:all(fun valid_criterion/1, Levels));
validate_criteria(_, _) ->
    {error, invalid_criteria}.

criteria_result(true) -> ok;
criteria_result(false) -> {error, invalid_criteria}.

valid_option({Id, Description}) ->
    valid_text(Id) andalso valid_criterion(Description).

valid_criterion(null) -> true;
valid_criterion(Description) -> valid_text(Description).

valid_text(Text) when is_binary(Text), byte_size(Text) > 0 ->
    unicode:characters_to_binary(Text, utf8, utf8) =:= Text;
valid_text(_) ->
    false.
