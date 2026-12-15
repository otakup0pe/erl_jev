-module(erl_jev_client_SUITE).

-include_lib("eunit/include/eunit.hrl").

-export([suite/0, all/0, init_per_suite/1, end_per_suite/1]).
-export([
    evaluates_mixed_batch/1,
    splits_mixed_batch_and_combines_results/1,
    lists_models/1,
    rejects_invalid_json/1,
    rejects_missing_answer/1,
    rejects_unnormalized_distributions/1,
    rejects_remote_auth_once/1,
    rejects_empty_key_before_network/1,
    retries_rate_limit/1,
    retries_provider_overload/1,
    stops_after_max_attempts/1,
    retry_after_cannot_exceed_call_budget/1,
    skips_send_after_deadline/1,
    rejects_work_at_capacity/1
]).

-define(MODEL, <<"jev-1.13.0">>).
-define(KEY, <<"local-fixture">>).

suite() ->
    [{timetrap, {seconds, 20}}].

all() ->
    [
        evaluates_mixed_batch,
        splits_mixed_batch_and_combines_results,
        lists_models,
        rejects_invalid_json,
        rejects_missing_answer,
        rejects_unnormalized_distributions,
        rejects_remote_auth_once,
        rejects_empty_key_before_network,
        retries_rate_limit,
        retries_provider_overload,
        stops_after_max_attempts,
        retry_after_cannot_exceed_call_budget,
        skips_send_after_deadline,
        rejects_work_at_capacity
    ].

init_per_suite(Config) ->
    {ok, StartedApps} = application:ensure_all_started(cowboy),
    LoadedJev = case application:load(erl_jev) of
        ok -> true;
        {error, {already_loaded, erl_jev}} -> false
    end,
    [{fixture_apps, StartedApps}, {loaded_jev, LoadedJev} | Config].

end_per_suite(Config) ->
    case proplists:get_value(loaded_jev, Config) of
        true -> ok = application:unload(erl_jev);
        false -> ok
    end,
    StartedApps = proplists:get_value(fixture_apps, Config),
    lists:foreach(fun(App) -> ok = application:stop(App) end, lists:reverse(StartedApps)).

evaluates_mixed_batch(_Config) ->
    Owner = self(),
    Payload = mixed_payload(),
    Respond = fun(Attempt, Request) ->
        Owner ! {upstream, Attempt, Request},
        json_reply(200, Payload)
    end,
    with_client(#{}, Respond, fun(Fixture) ->
        State = #{<<"ticket">> => [<<"Cannot sign in">>, <<"Password reset failed">>]},
        {ok, Noul} = erl_jev_question:noul(<<"Is the account locked?">>),
        {ok, Choice} = erl_jev_question:choice(
            <<"Who should handle the ticket?">>, #{<<"support">> => <<"Access issue">>, <<"sales">> => null}
        ),
        Levels = [<<"Small inconvenience">>, <<"User cannot sign in">>],
        {ok, Score} = erl_jev_question:score(<<"What is the impact?">>, Levels),
        Questions = #{<<"locked">> => Noul, <<"team">> => Choice, <<"impact">> => Score},
        ?assertEqual({ok, Payload}, erl_jev:evaluate(State, Questions)),
        Request = observed_request(1),
        ?assertMatch(
            #{
                method := <<"POST">>,
                path := <<"/v1/systemone">>,
                headers := #{
                    <<"authorization">> := <<"Bearer local-fixture">>,
                    <<"content-type">> := <<"application/json", _/binary>>
                }
            },
            Request
        ),
        Wire = json:decode(maps:get(body, Request)),
        ?assertMatch(
            #{
                <<"state">> := State,
                <<"model">> := ?MODEL,
                <<"questions">> := #{
                    <<"locked">> := #{
                        <<"type">> := <<"noul">>,
                        <<"instructions">> := <<"Is the account locked?">>
                    },
                    <<"team">> := #{
                        <<"type">> := <<"choice">>,
                        <<"criteria">> := #{<<"support">> := <<"Access issue">>, <<"sales">> := null}
                    },
                    <<"impact">> := #{<<"type">> := <<"score">>, <<"criteria">> := Levels}
                }
            },
            Wire
        ),
        ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
    end).

splits_mixed_batch_and_combines_results(_Config) ->
    Owner = self(),
    #{<<"answers">> := Answers} = Payload = mixed_payload(),
    Respond = fun(Attempt, #{body := Body}) ->
        #{<<"state">> := State, <<"model">> := Model, <<"questions">> := Questions} = json:decode(Body),
        Ids = maps:keys(Questions),
        Owner ! {upstream, Attempt, #{state => State, model => Model, ids => Ids}},
        json_reply(200, Payload#{
            <<"answers">> := maps:with(Ids, Answers),
            <<"usage">> := #{<<"input_tokens">> => Attempt * 7, <<"output_tokens">> => Attempt * 2}
        })
    end,
    with_client(#{}, Respond, fun(Fixture) ->
        % Each question fits alone, but the three together exceed the batch byte budget.
        Instructions = binary:copy(<<"A. ">>, 8000),
        {ok, Noul} = erl_jev_question:noul(Instructions),
        {ok, Choice} = erl_jev_question:choice(
            Instructions, #{<<"support">> => <<"Access issue">>, <<"sales">> => null}
        ),
        {ok, Score} = erl_jev_question:score(Instructions, [<<"Small inconvenience">>, <<"User cannot sign in">>]),
        Questions = #{<<"locked">> => Noul, <<"team">> => Choice, <<"impact">> => Score},
        State = <<"The customer cannot sign in">>,
        Expected = Payload#{<<"usage">> := #{<<"input_tokens">> => 21, <<"output_tokens">> => 6}},
        ?assertEqual({ok, Expected}, erl_jev:evaluate(State, Questions)),
        ?assertEqual(2, erl_jev_test_http:request_count(Fixture)),
        #{state := State, model := ?MODEL, ids := First} = observed_request(1),
        #{state := State, model := ?MODEL, ids := Second} = observed_request(2),
        ?assertEqual([1, 2], lists:sort([length(First), length(Second)])),
        ?assertEqual(lists:sort(maps:keys(Questions)), lists:sort(First ++ Second))
    end).

lists_models(_Config) ->
    Owner = self(),
    Models = #{<<"models">> => [#{
        <<"name">> => ?MODEL,
        <<"description">> => <<"Fixture model">>,
        <<"release_date">> => <<"2026-09-01">>
    }]},
    Respond = fun(Attempt, Request) ->
        Owner ! {upstream, Attempt, Request},
        json_reply(200, Models)
    end,
    with_client(#{}, Respond, fun(Fixture) ->
        ?assertEqual({ok, Models}, erl_jev:models()),
        ?assertMatch(
            #{
                method := <<"GET">>,
                path := <<"/v1/models">>,
                headers := #{<<"authorization">> := <<"Bearer local-fixture">>},
                body := <<>>
            },
            observed_request(1)
        ),
        ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
    end).

rejects_invalid_json(_Config) ->
    Respond = fun(_, _) -> {200, json_headers(), <<"{">>} end,
    with_client(#{}, Respond, fun(Fixture) ->
        ?assertEqual({error, invalid_response}, evaluate_noul()),
        ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
    end).

rejects_missing_answer(_Config) ->
    Payload = (noul_payload())#{<<"answers">> => #{}},
    Respond = fun(_, _) -> json_reply(200, Payload) end,
    with_client(#{}, Respond, fun(Fixture) ->
        ?assertEqual({error, invalid_response}, evaluate_noul()),
        ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
    end).

rejects_unnormalized_distributions(_Config) ->
    {ok, Choice} = erl_jev_question:choice(
        <<"Select a team.">>, #{<<"support">> => null, <<"sales">> => null}
    ),
    {ok, Score} = erl_jev_question:score(<<"Rate the impact.">>, [<<"Low">>, <<"High">>]),
    Cases = [
        {<<"team">>, Choice, #{<<"support">> => 0.9, <<"sales">> => 0.2}},
        {<<"impact">>, Score, #{<<"0">> => 0.1, <<"1">> => 0.7}}
    ],
    lists:foreach(fun({Id, Question, Probabilities}) ->
        #{<<"answers">> := Answers} = Payload = mixed_payload(),
        Answer = maps:get(Id, Answers),
        Reply = Payload#{<<"answers">> := #{
            Id => Answer#{<<"probabilities">> := Probabilities}
        }},
        Respond = fun(_, _) -> json_reply(200, Reply) end,
        with_client(#{}, Respond, fun(Fixture) ->
            ?assertEqual({error, invalid_response}, erl_jev:evaluate(<<"Report">>, #{Id => Question})),
            ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
        end)
    end, Cases).

rejects_remote_auth_once(_Config) ->
    Respond = fun(_, _) -> json_reply(401, #{<<"error">> => <<"Unauthorized">>}) end,
    with_client(#{}, Respond, fun(Fixture) ->
        ?assertEqual({error, {http_error, 401}}, evaluate_noul()),
        ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
    end).

rejects_empty_key_before_network(_Config) ->
    Respond = fun(_, _) -> json_reply(200, noul_payload()) end,
    with_fixture(#{key_provider => fun() -> <<>> end}, Respond, fun(Fixture) ->
        ?assertMatch(
            {error, {erl_jev, {{shutdown, {failed_to_start_child, erl_jev_client, invalid_api_key}}, _}}},
            application:ensure_all_started(erl_jev)
        ),
        ?assertEqual(0, erl_jev_test_http:request_count(Fixture))
    end).

retries_rate_limit(_Config) ->
    Respond = fun
        (1, _) -> rate_limit(<<"0">>);
        (2, _) -> json_reply(200, noul_payload())
    end,
    with_client(#{}, Respond, fun(Fixture) ->
        ?assertEqual({ok, noul_payload()}, evaluate_noul()),
        ?assertEqual(2, erl_jev_test_http:request_count(Fixture))
    end).

retries_provider_overload(_Config) ->
    Respond = fun
        (1, _) ->
            Headers = (json_headers())#{<<"retry-after">> => <<"0">>},
            {<<"529 Overloaded">>, Headers, json:encode(#{<<"detail">> => <<"Overloaded">>})};
        (2, _) ->
            json_reply(200, noul_payload())
    end,
    with_client(#{}, Respond, fun(Fixture) ->
        ?assertEqual({ok, noul_payload()}, evaluate_noul()),
        ?assertEqual(2, erl_jev_test_http:request_count(Fixture))
    end).

stops_after_max_attempts(_Config) ->
    Respond = fun(_, _) ->
        Headers = (json_headers())#{<<"retry-after">> => <<"0">>},
        {503, Headers, json:encode(#{<<"error">> => <<"Unavailable">>})}
    end,
    with_client(#{max_attempts => 2}, Respond, fun(Fixture) ->
        ?assertEqual({error, {http_error, 503}}, evaluate_noul()),
        ?assertEqual(2, erl_jev_test_http:request_count(Fixture))
    end).

retry_after_cannot_exceed_call_budget(_Config) ->
    Respond = fun(_, _) -> rate_limit(<<"60">>) end,
    with_client(#{}, Respond, fun(Fixture) ->
        ?assertEqual({error, timeout}, evaluate_noul(#{timeout => 5000})),
        ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
    end).

skips_send_after_deadline(_Config) ->
    Respond = fun(_, _) -> json_reply(200, noul_payload()) end,
    with_client(#{}, Respond, fun(_Fixture) ->
        #{host := Host, port := Port} = uri_string:parse(erl_jev_test_http:base_url()),
        {ok, Conn} = gun:open(Host, Port, #{protocols => [http], retry => 0}),
        Monitor = monitor(process, Conn),
        try
            Ready = receive
                {gun_up, Conn, http} = Message -> Message;
                {'DOWN', Monitor, process, Conn, Reason} -> ct:fail({gun_down, Reason})
            end,
            ok = sys:suspend(Conn),
            try
                %% Hold the connection so any late request stays in its mailbox.
                self() ! Ready,
                Deadline = erlang:monotonic_time(millisecond) - 1,
                Request = {<<"POST">>, <<"/v1/systemone">>, [], <<"{}">>},
                Cancellation = {make_ref(), make_ref()},
                ?assertEqual({error, timeout},
                    erl_jev_http:connect(Conn, Monitor, Request, Deadline, Cancellation)),
                {messages, Pending} = process_info(Conn, messages),
                ?assertEqual([], [Cast || {'$gen_cast', _} = Cast <- Pending])
            after
                ok = sys:resume(Conn)
            end
        after
            _ = gun:close(Conn),
            demonitor(Monitor, [flush])
        end
    end).

rejects_work_at_capacity(_Config) ->
    Owner = self(),
    Respond = fun
        (1, _) ->
            Owner ! {held, self()},
            receive release -> json_reply(200, noul_payload()) end;
        (_, _) ->
            json_reply(200, noul_payload())
    end,
    with_client(#{max_in_flight => 1}, Respond, fun(Fixture) ->
        {Client, Monitor} = spawn_monitor(fun() ->
            Owner ! {first_result, self(), evaluate_noul()}
        end),
        Handler = receive
            {held, HandlerPid} -> HandlerPid;
            {'DOWN', Monitor, process, Client, Why} -> ct:fail({caller_exited_early, Why})
        end,
        try
            ?assertEqual({error, overloaded}, evaluate_noul()),
            ?assertEqual(1, erl_jev_test_http:request_count(Fixture))
        after
            Handler ! release
        end,
        receive
            {first_result, Client, Result} -> ?assertEqual({ok, noul_payload()}, Result);
            {'DOWN', Monitor, process, Client, Reason} -> ct:fail({caller_exited, Reason})
        end,
        erlang:demonitor(Monitor, [flush]),
        ?assertEqual({ok, noul_payload()}, evaluate_noul()),
        ?assertEqual(2, erl_jev_test_http:request_count(Fixture))
    end).

with_client(Options, Respond, Check) ->
    with_fixture(Options, Respond, fun(Fixture) ->
        {ok, _} = application:ensure_all_started(erl_jev),
        Check(Fixture)
    end).

with_fixture(Options, Respond, Check) ->
    Fixture = erl_jev_test_http:start(Respond),
    Defaults = #{
        base_url => erl_jev_test_http:base_url(),
        key_provider => fun() -> ?KEY end,
        model => ?MODEL,
        call_timeout => 15000,
        max_in_flight => 8,
        max_attempts => 2,
        retry_base_ms => 0
    },
    Env = maps:to_list(maps:merge(Defaults, Options)),
    Old = [{Key, application:get_env(erl_jev, Key)} || {Key, _} <- Env],
    try
        lists:foreach(fun({Key, Value}) -> ok = application:set_env(erl_jev, Key, Value) end, Env),
        Check(Fixture)
    after
        stop_client(),
        lists:foreach(fun restore_env/1, Old),
        ok = erl_jev_test_http:stop()
    end.

stop_client() ->
    case application:stop(erl_jev) of
        ok -> ok;
        {error, {not_started, erl_jev}} -> ok
    end.

restore_env({Key, undefined}) -> ok = application:unset_env(erl_jev, Key);
restore_env({Key, {ok, Value}}) -> ok = application:set_env(erl_jev, Key, Value).

observed_request(Attempt) ->
    receive {upstream, Attempt, Request} -> Request end.

evaluate_noul() ->
    evaluate_noul(#{}).

evaluate_noul(Options) ->
    {ok, Question} = erl_jev_question:noul(<<"Is the account locked?">>),
    erl_jev:evaluate(<<"Cannot sign in">>, #{<<"locked">> => Question}, Options).

noul_payload() ->
    #{
        <<"model">> => ?MODEL,
        <<"answers">> => #{<<"locked">> => #{<<"type">> => <<"noul">>, <<"noul">> => 0.95}},
        <<"usage">> => #{<<"input_tokens">> => 17, <<"output_tokens">> => null}
    }.

mixed_payload() ->
    #{<<"answers">> := Answers} = Payload = noul_payload(),
    Payload#{<<"answers">> := Answers#{
        <<"team">> => #{
            <<"type">> => <<"choice">>,
            <<"choice">> => <<"support">>,
            <<"probabilities">> => #{<<"support">> => 0.9, <<"sales">> => 0.1},
            <<"confidence">> => 0.9
        },
        <<"impact">> => #{
            <<"type">> => <<"score">>,
            <<"score">> => 0.9,
            <<"legend">> => #{<<"0">> => <<"Small inconvenience">>, <<"1">> => <<"User cannot sign in">>},
            <<"probabilities">> => #{<<"0">> => 0.1, <<"1">> => 0.9},
            <<"confidence">> => 0.9
        }
    }}.

json_headers() ->
    #{<<"content-type">> => <<"application/json">>}.

json_reply(Status, Payload) ->
    {Status, json_headers(), json:encode(Payload)}.

rate_limit(RetryAfter) ->
    {429, (json_headers())#{<<"retry-after">> => RetryAfter}, json:encode(#{<<"error">> => <<"Slow down">>})}.
