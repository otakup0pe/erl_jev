-module(erl_jev_response).
-moduledoc false.

-export([evaluation/2, models/1, merge/2, valid_distribution/1]).

-define(PROBABILITY_SUM_TOLERANCE, 1.0e-9).

-type result() :: {ok, map()} | {error, invalid_response}.

-spec evaluation(binary(), erl_jev:questions()) -> result().
evaluation(Body, Questions) ->
    case decode(Body) of
        {ok, #{<<"model">> := Model, <<"answers">> := Answers, <<"usage">> := Usage} = Response}
          when is_binary(Model), is_map(Answers), is_map(Usage),
               map_size(Answers) =:= map_size(Questions) ->
            case erl_jev_request:valid_model(Model) andalso valid_usage(Usage)
                 andalso lists:all(fun({Id, Question}) ->
                     case maps:find(Id, Answers) of
                         {ok, Answer} -> valid_answer(Answer, Question);
                         error -> false
                     end
                 end, maps:to_list(Questions)) of
                true -> {ok, Response};
                false -> {error, invalid_response}
            end;
        _ ->
            {error, invalid_response}
    end.

-spec models(binary()) -> result().
models(Body) ->
    case decode(Body) of
        {ok, #{<<"models">> := Models} = Response} when is_list(Models) ->
            case lists:all(fun valid_model_listing/1, Models) of
                true -> {ok, Response};
                false -> {error, invalid_response}
            end;
        _ ->
            {error, invalid_response}
    end.

-spec merge(none | map(), map()) -> result().
merge(none, Response) ->
    {ok, Response};
merge(#{<<"model">> := Model, <<"answers">> := Left, <<"usage">> := LeftUsage} = Result,
      #{<<"model">> := Model, <<"answers">> := Right, <<"usage">> := RightUsage}) ->
    Usage = maps:from_list([
        {Key, sum_usage(maps:get(Key, LeftUsage, null), maps:get(Key, RightUsage, null))}
     || Key <- [<<"input_tokens">>, <<"output_tokens">>]
    ]),
    {ok, Result#{<<"answers">> := maps:merge(Left, Right), <<"usage">> := Usage}};
merge(#{<<"model">> := Other}, #{<<"model">> := Model}) when Other =/= Model ->
    {error, invalid_response}.

decode(Body) ->
    try {ok, json:decode(Body)}
    catch
        error:unexpected_end -> {error, invalid_response};
        error:{invalid_byte, _Byte} -> {error, invalid_response};
        error:{unexpected_sequence, _Bytes} -> {error, invalid_response}
    end.

valid_model_listing(#{<<"name">> := Name, <<"description">> := Description, <<"release_date">> := Date})
  when is_binary(Name), byte_size(Name) > 0, is_binary(Description), is_binary(Date) ->
    true;
valid_model_listing(_) ->
    false.

valid_usage(Usage) ->
    valid_count(maps:get(<<"input_tokens">>, Usage, null))
        andalso valid_count(maps:get(<<"output_tokens">>, Usage, null)).

valid_count(null) -> true;
valid_count(N) -> is_integer(N) andalso N >= 0.

sum_usage(A, B) when is_integer(A), is_integer(B) -> A + B;
sum_usage(_, _) -> null.

valid_answer(#{<<"type">> := <<"noul">>, <<"noul">> := P},
             #{<<"type">> := <<"noul">>}) ->
    probability(P);
valid_answer(#{<<"type">> := <<"choice">>, <<"choice">> := Pick,
               <<"probabilities">> := Probabilities, <<"confidence">> := Confidence},
             #{<<"type">> := <<"choice">>, <<"criteria">> := Criteria}) ->
    is_map_key(Pick, Criteria) andalso distribution(Probabilities, maps:keys(Criteria))
        andalso probability(Confidence);
valid_answer(#{<<"type">> := <<"score">>, <<"score">> := Score, <<"legend">> := Legend,
               <<"probabilities">> := Probabilities, <<"confidence">> := Confidence},
             #{<<"type">> := <<"score">>, <<"criteria">> := Criteria}) ->
    Max = length(Criteria) - 1,
    Levels = [integer_to_binary(Index) || Index <- lists:seq(0, Max)],
    is_number(Score) andalso Score >= 0 andalso Score =< Max
        andalso is_map(Legend) andalso lists:sort(maps:keys(Legend)) =:= Levels
        andalso distribution(Probabilities, Levels) andalso probability(Confidence);
valid_answer(_, _) ->
    false.

distribution(Probabilities, Keys) when is_map(Probabilities), map_size(Probabilities) =:= length(Keys) ->
    lists:all(fun(Key) -> is_map_key(Key, Probabilities) end, Keys) andalso
        valid_distribution(Probabilities);
distribution(_, _) ->
    false.

-spec valid_distribution(map()) -> boolean().
valid_distribution(Probabilities) ->
    lists:all(
        fun({Id, Value}) ->
            is_binary(Id) andalso byte_size(Id) > 0 andalso probability(Value)
        end,
        maps:to_list(Probabilities)
    ) andalso abs(lists:sum(maps:values(Probabilities)) - 1) =< ?PROBABILITY_SUM_TOLERANCE.

probability(Value) ->
    is_number(Value) andalso Value >= 0 andalso Value =< 1.
