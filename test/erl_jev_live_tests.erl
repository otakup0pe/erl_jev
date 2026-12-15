-module(erl_jev_live_tests).

-include_lib("eunit/include/eunit.hrl").

evaluate_live_test_() ->
    case os:getenv("ERL_JEV_LIVE") of
        "1" -> {timeout, 60, fun evaluate_live/0};
        _ -> []
    end.

evaluate_live() ->
    case os:getenv("TYPESAFE_API_KEY") of
        false -> error(missing_typesafe_api_key);
        "" -> error(missing_typesafe_api_key);
        _ -> ok
    end,
    {ok, Started} = application:ensure_all_started(erl_jev),
    try
        {ok, Noul} = erl_jev_question:noul(<<"Does this report an access problem?">>),
        {ok, Choice} = erl_jev_question:choice(
            <<"Which team should handle the ticket?">>, #{
                <<"support">> => <<"Technical support">>, <<"sales">> => <<"Sales inquiry">>
            }
        ),
        {ok, Score} = erl_jev_question:score(
            <<"How severely is access impaired?">>, [<<"Account works">>, <<"Cannot sign in">>]
        ),
        {ok, Response} = erl_jev:evaluate(
            <<"The customer cannot sign in after a password reset.">>,
            #{<<"access_problem">> => Noul, <<"team">> => Choice, <<"impact">> => Score}
        ),
        ?assertMatch(
            #{
                <<"model">> := Model,
                <<"answers">> := #{
                    <<"access_problem">> := #{<<"type">> := <<"noul">>, <<"noul">> := Probability},
                    <<"team">> := #{<<"type">> := <<"choice">>, <<"choice">> := Team},
                    <<"impact">> := #{<<"type">> := <<"score">>, <<"score">> := Impact}
                }
            } when is_binary(Model) andalso is_number(Probability) andalso is_binary(Team) andalso is_number(Impact),
            Response
        )
    after
        case lists:member(erl_jev, Started) of
            true -> ok = application:stop(erl_jev);
            false -> ok
        end
    end.
