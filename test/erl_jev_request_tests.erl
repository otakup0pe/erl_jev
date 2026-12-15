-module(erl_jev_request_tests).

-include_lib("eunit/include/eunit.hrl").

mixed_batch_test() ->
    State = #{<<"ticket">> => [<<"Cannot sign in">>, <<"Password reset failed">>]},
    {ok, Urgent} = erl_jev_question:noul(<<"Is this urgent?">>),
    {ok, Team} = erl_jev_question:choice(
        <<"Who should handle this?">>, #{<<"support">> => <<"Access failure">>, <<"sales">> => null}
    ),
    {ok, Impact} = erl_jev_question:score(
        <<"What is the impact?">>, [<<"Minor inconvenience">>, <<"User is locked out">>]
    ),
    Questions = #{<<"urgent">> => Urgent, <<"team">> => Team, <<"impact">> => Impact},
    {ok, [{Questions, Body}]} = erl_jev_request:encode_batches(State, Questions, <<"jev-1.13.0">>),
    Decoded = json:decode(iolist_to_binary(Body)),
    ?assertMatch(
        #{
            <<"state">> := State,
            <<"model">> := <<"jev-1.13.0">>,
            <<"questions">> := #{
                <<"urgent">> := #{<<"type">> := <<"noul">>, <<"instructions">> := <<"Is this urgent?">>},
                <<"team">> := #{
                    <<"type">> := <<"choice">>,
                    <<"criteria">> := #{<<"support">> := <<"Access failure">>, <<"sales">> := null}
                },
                <<"impact">> := #{
                    <<"type">> := <<"score">>,
                    <<"criteria">> := [<<"Minor inconvenience">>, <<"User is locked out">>]
                }
            }
        },
        Decoded
    ).

choice_option_limit_test() ->
    Options = maps:from_list([{integer_to_binary(N), null} || N <- lists:seq(1, 255)]),
    ?assertMatch({ok, _}, erl_jev_question:choice(<<"Pick one">>, Options)),
    ?assertEqual(
        {error, invalid_criteria},
        erl_jev_question:choice(<<"Pick one">>, Options#{<<"extra">> => null})
    ).

score_level_limits_test() ->
    Levels = [integer_to_binary(N) || N <- lists:seq(1, 10)],
    ?assertMatch({ok, _}, erl_jev_question:score(<<"Assign a level">>, Levels)),
    ?assertEqual({error, invalid_criteria}, erl_jev_question:score(<<"Assign a level">>, [<<"One">>])),
    ?assertEqual(
        {error, invalid_criteria},
        erl_jev_question:score(<<"Assign a level">>, Levels ++ [<<"Extra">>])
    ).

invalid_text_test() ->
    ?assertEqual({error, invalid_instructions}, erl_jev_question:noul(<<255>>)),
    ?assertEqual({error, invalid_instructions}, erl_jev_question:noul(<<>>)).

invalid_batch_test() ->
    {ok, Question} = erl_jev_question:noul(<<"Is this urgent?">>),
    Questions = #{<<"urgent">> => Question},
    Model = <<"jev-1.13.0">>,
    ?assertEqual({error, invalid_state}, erl_jev_request:encode_batches(#{<<"ticket">> => self()}, Questions, Model)),
    ?assertEqual({error, invalid_questions}, erl_jev_request:encode_batches(<<"Ticket">>, #{}, Model)),
    ?assertEqual({error, invalid_questions}, erl_jev_request:encode_batches(<<"Ticket">>, #{<<>> => Question}, Model)),
    ?assertEqual(
        {error, invalid_questions},
        erl_jev_request:encode_batches(<<"Ticket">>, #{<<"urgent">> => #{<<"type">> => <<"noul">>}}, Model)
    ),
    ?assertEqual({error, invalid_model}, erl_jev_request:encode_batches(<<"Ticket">>, Questions, <<>>)).

batching_retains_state_and_question_ids_test() ->
    State = #{<<"ticket">> => <<"Cannot sign in">>},
    Model = <<"jev-1.13.0">>,
    {ok, Question} = erl_jev_question:noul(binary:copy(<<"x">>, 22000)),
    Questions = #{<<"a">> => Question, <<"b">> => Question, <<"c">> => Question},
    {ok, Batches} = erl_jev_request:encode_batches(State, Questions, Model),
    ?assertEqual(2, length(Batches)),
    ?assertEqual(Questions, maps:merge(element(1, hd(Batches)), element(1, lists:last(Batches)))),
    lists:foreach(fun({Batch, Body}) ->
        ?assert(iolist_size(Body) =< 64000),
        ?assertEqual(
            #{<<"state">> => State, <<"model">> => Model, <<"questions">> => Batch},
            json:decode(iolist_to_binary(Body))
        )
    end, Batches).

oversized_question_is_rejected_test() ->
    {ok, Question} = erl_jev_question:noul(binary:copy(<<"x">>, 32000)),
    ?assertEqual(
        {error, request_too_large},
        erl_jev_request:encode_batches(<<"Ticket">>, #{<<"a">> => Question}, <<"jev-1.13.0">>)
    ).

model_alias_is_rejected_test() ->
    {ok, Question} = erl_jev_question:noul(<<"Is this urgent?">>),
    ?assertEqual(
        {error, invalid_model},
        erl_jev_request:encode_batches(<<"Ticket">>, #{<<"a">> => Question}, <<"jev-latest">>)
    ).
