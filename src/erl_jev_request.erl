-module(erl_jev_request).

-moduledoc false.

-export([encode_batches/3, valid_model/1, valid_questions/1]).

-define(MAX_QUESTION_BYTES, 32000).
-define(MAX_BATCH_BYTES, 64000).

-type error_reason() :: invalid_state | invalid_questions | invalid_model | request_too_large.

-spec encode_batches(term(), term(), term()) ->
    {ok, [{erl_jev:questions(), iodata()}]} | {error, error_reason()}.
encode_batches(State, Questions, Model) ->
    case validate(State, Questions, Model) of
        ok ->
            %% Every batch repeats the state, so charge its encoded bytes to each batch.
            BaseSize = iolist_size(encode_request(State, #{}, Model)),
            case partition(lists:sort(maps:to_list(Questions)), BaseSize, #{}, BaseSize, []) of
                {ok, Batches} ->
                    {ok, [{Batch, encode_request(State, Batch, Model)} || Batch <- Batches]};
                {error, request_too_large} = Error ->
                    Error
            end;
        {error, _} = Error ->
            Error
    end.

partition([], _Base, Current, _Size, Acc) ->
    {ok, lists:reverse([Current | Acc])};
partition([{Id, Question} | Rest] = Questions, Base, Current, Size, Acc) ->
    Cost = iolist_size(json:encode(#{Id => Question})),
    case {Base + Cost =< ?MAX_QUESTION_BYTES, Size + Cost =< ?MAX_BATCH_BYTES} of
        {false, _} ->
            {error, request_too_large};
        {true, true} ->
            partition(Rest, Base, Current#{Id => Question}, Size + Cost, Acc);
        {true, false} ->
            partition(Questions, Base, #{}, Base, [Current | Acc])
    end.

encode_request(State, Questions, Model) ->
    json:encode(#{<<"state">> => State, <<"questions">> => Questions, <<"model">> => Model}).

validate(State, Questions, Model) ->
    case {valid_state(State), valid_questions(Questions), valid_model(Model)} of
        {false, _, _} -> {error, invalid_state};
        {true, false, _} -> {error, invalid_questions};
        {true, true, false} -> {error, invalid_model};
        {true, true, true} -> ok
    end.

-spec valid_model(term()) -> boolean().
valid_model(Model) when is_binary(Model) ->
    re:run(Model, <<"\\Ajev-[0-9]+\\.[0-9]+\\.[0-9]+\\z">>, [{capture, none}]) =:= match;
valid_model(_) ->
    false.

valid_state(State) when is_binary(State); is_map(State); is_list(State) ->
    json_value(State);
valid_state(_) ->
    false.

valid_questions(Questions) when is_map(Questions), map_size(Questions) > 0 ->
    lists:all(fun valid_question/1, maps:to_list(Questions));
valid_questions(_) ->
    false.

valid_question({Id, Question}) ->
    valid_text(Id) andalso erl_jev_question:validate(Question) =:= ok.

valid_text(Text) when is_binary(Text), byte_size(Text) > 0 ->
    json_value(Text);
valid_text(_) ->
    false.

json_value(Value) when is_binary(Value) ->
    unicode:characters_to_binary(Value, utf8, utf8) =:= Value;
json_value(Value) when is_map(Value) ->
    lists:all(fun json_entry/1, maps:to_list(Value));
json_value(Value) when is_list(Value) ->
    json_array(Value);
json_value(Value) ->
    is_number(Value) orelse is_boolean(Value) orelse Value =:= null.

json_entry({Key, Value}) ->
    is_binary(Key) andalso json_value(Key) andalso json_value(Value).

json_array([]) ->
    true;
json_array([Value | Rest]) ->
    json_value(Value) andalso json_array(Rest);
json_array(_) ->
    false.
