-module(erl_jev_http).
-moduledoc false.

-export([origin/1, evaluate/5, models/3]).

-ifdef(TEST).
-export([connect/5]).
-endif.

-type cancellation() :: {reference(), reference()}.
-define(MAX_RESPONSE_BYTES, 2000000).

-type origin() :: #{host := binary(), port := inet:port_number(), transport := tcp | tls}.
-type options() :: #{origin := origin(), key := binary(),
                     max_attempts := pos_integer(), retry_base_ms := non_neg_integer(),
                     atom() => term()}.

-spec origin(term()) -> {ok, origin()} | {error, invalid_config}.
origin(Url) when is_list(Url); is_binary(Url) ->
    make_origin(uri_string:parse(Url));
origin(_) ->
    {error, invalid_config}.

make_origin(#{scheme := Scheme, host := Host} = Parts) ->
    BinaryScheme = iolist_to_binary(Scheme),
    BinaryHost = iolist_to_binary(Host),
    Path = iolist_to_binary(maps:get(path, Parts, <<>>)),
    case {
        transport(BinaryScheme, BinaryHost),
        Path =:= <<>> orelse Path =:= <<"/">>,
        maps:with([query, fragment, userinfo], Parts)
    } of
        {{ok, Transport, DefaultPort}, true, Extras} when map_size(Extras) =:= 0 ->
            case maps:get(port, Parts, DefaultPort) of
                Port when is_integer(Port), Port > 0, Port =< 65535 ->
                    {ok, #{host => BinaryHost, port => Port, transport => Transport}};
                _ ->
                    {error, invalid_config}
            end;
        {_, _, _} ->
            {error, invalid_config}
    end;
make_origin(_) ->
    {error, invalid_config}.

transport(<<"https">>, Host) when byte_size(Host) > 0 -> {ok, tls, 443};
transport(<<"http">>, <<"127.0.0.1">>) -> {ok, tcp, 80};
transport(<<"http">>, <<"::1">>) -> {ok, tcp, 80};
transport(_, _) -> error.

-spec evaluate([{erl_jev:questions(), iodata()}], binary(), options(), integer(), cancellation()) ->
    erl_jev:result().
evaluate(Batches, Model, Config, Deadline, Cancellation) ->
    evaluate_batches(Batches, Model, Config, Deadline, Cancellation, none).

evaluate_batches([], _Model, _Config, _Deadline, _Cancellation, Response) ->
    {ok, Response};
evaluate_batches([{Questions, Body} | Rest], Model, Config, Deadline, Cancellation, Previous) ->
    Request = make_request(<<"POST">>, <<"/v1/systemone">>, Body, Config),
    case request(Request, Config, Deadline, Cancellation) of
        {ok, Received} ->
            case erl_jev_response:evaluation(Received, Questions) of
                {ok, Response} ->
                    record_model(Model, Response),
                    case erl_jev_response:merge(Previous, Response) of
                        {ok, Combined} ->
                            evaluate_batches(Rest, Model, Config, Deadline, Cancellation, Combined);
                        {error, _} = Error ->
                            Error
                    end;
                {error, _} = Error ->
                    Error
            end;
        {error, _} = Error ->
            Error
    end.

record_model(Model, #{<<"model">> := Model}) ->
    ok;
record_model(Model, #{<<"model">> := Actual}) ->
    Metadata = #{requested_model => Model, response_model => Actual},
    telemetry:execute([erl_jev, model, drift], #{count => 1}, Metadata),
    logger:warning(Metadata#{event => erl_jev_model_drift}).

-spec models(options(), integer(), cancellation()) -> erl_jev:result().
models(Config, Deadline, Cancellation) ->
    Request = make_request(<<"GET">>, <<"/v1/models">>, <<>>, Config),
    case request(Request, Config, Deadline, Cancellation) of
        {ok, Received} -> erl_jev_response:models(Received);
        {error, _} = Error -> Error
    end.

make_request(Method, Path, Body, #{key := Key}) ->
    Headers = [
        {<<"authorization">>, <<"Bearer ", Key/binary>>},
        {<<"accept">>, <<"application/json">>}
    ],
    RequestHeaders = case Method of
        <<"POST">> -> [{<<"content-type">>, <<"application/json">>} | Headers];
        <<"GET">> -> Headers
    end,
    {Method, Path, RequestHeaders, Body}.

request(Request, #{origin := Origin, max_attempts := Attempts, retry_base_ms := Delay},
        Deadline, Cancellation) ->
    attempt(Request, Origin, Attempts, Delay, Deadline, Cancellation).

attempt(Request, Origin, Attempts, Delay, Deadline, Cancellation) ->
    case wait(0, Deadline, Cancellation) of
        ok ->
            Reply = one_attempt(Request, Origin, Deadline, Cancellation),
            retry_or_return(Reply, Request, Origin, Attempts, Delay, Deadline, Cancellation);
        {error, _} = Error ->
            Error
    end.

one_attempt(Request, #{host := Host, port := Port, transport := Transport}, Deadline, Cancellation) ->
    Timeout = max(1, remaining(Deadline)),
    Options = #{
        transport => Transport,
        protocols => [http],
        %% Disable Gun retries so this client owns the attempt cap and deadline.
        retry => 0,
        connect_timeout => Timeout,
        tls_handshake_timeout => Timeout
    },
    case gun:open(binary_to_list(Host), Port, connection_options(Transport, Options)) of
        {ok, Conn} ->
            Monitor = monitor(process, Conn),
            try
                connect(Conn, Monitor, Request, Deadline, Cancellation)
            after
                _ = gun:close(Conn),
                demonitor(Monitor, [flush])
            end;
        {error, _Reason} ->
            {error, transport_error}
    end.

connection_options(tls, Options) ->
    Options#{tls_opts => httpc:ssl_verify_host_options(true)};
connection_options(tcp, Options) ->
    Options.

connect(Conn, Monitor, {Method, Path, Headers, Body}, Deadline, {Client, Caller} = Cancellation) ->
    receive
        {gun_up, Conn, http} ->
            %% The connection-ready message can already be queued when the deadline expires.
            case wait(0, Deadline, Cancellation) of
                ok ->
                    Stream = gun:request(Conn, Method, Path, Headers, Body),
                    receive_response(Conn, Monitor, Stream, Deadline, Cancellation);
                {error, _} = Error ->
                    Error
            end;
        {'DOWN', Monitor, process, Conn, _Reason} ->
            {error, transport_error};
        {'DOWN', Ref, process, _Pid, _Reason} when Ref =:= Client; Ref =:= Caller ->
            {error, not_started}
    after max(0, remaining(Deadline)) ->
        {error, timeout}
    end.

receive_response(Conn, Monitor, Stream, Deadline, {Client, Caller} = Cancellation) ->
    receive
        {gun_response, Conn, Stream, nofin, 200, Headers} ->
            read_body(Conn, Monitor, Stream, Deadline, Cancellation, Headers, 0, []);
        {gun_response, Conn, Stream, fin, 200, Headers} ->
            {response, 200, Headers, <<>>};
        {gun_response, Conn, Stream, _Fin, Code, Headers} ->
            {response, Code, Headers, <<>>};
        {gun_error, Conn, Stream, _Reason} ->
            {error, transport_error};
        {'DOWN', Monitor, process, Conn, _Reason} ->
            {error, transport_error};
        {'DOWN', Ref, process, _Pid, _Reason} when Ref =:= Client; Ref =:= Caller ->
            {error, not_started}
    after max(0, remaining(Deadline)) ->
        {error, timeout}
    end.

read_body(Conn, Monitor, Stream, Deadline, {Client, Caller} = Cancellation, Headers, Size, Acc) ->
    receive
        {gun_data, Conn, Stream, Fin, Data} ->
            NextSize = Size + byte_size(Data),
            case {NextSize =< ?MAX_RESPONSE_BYTES, Fin} of
                {false, _} ->
                    {error, invalid_response};
                {true, fin} ->
                    {response, 200, Headers, iolist_to_binary(lists:reverse([Data | Acc]))};
                {true, nofin} ->
                    read_body(Conn, Monitor, Stream, Deadline, Cancellation, Headers, NextSize, [Data | Acc])
            end;
        {gun_trailers, Conn, Stream, _Trailers} ->
            {response, 200, Headers, iolist_to_binary(lists:reverse(Acc))};
        {gun_error, Conn, Stream, _Reason} ->
            {error, transport_error};
        {'DOWN', Monitor, process, Conn, _Reason} ->
            {error, transport_error};
        {'DOWN', Ref, process, _Pid, _Reason} when Ref =:= Client; Ref =:= Caller ->
            {error, not_started}
    after max(0, remaining(Deadline)) ->
        {error, timeout}
    end.

retry_or_return({response, 200, _Headers, Body}, _Request, _Origin, _Attempts, _Delay,
                Deadline, _Cancellation) ->
    case remaining(Deadline) > 0 of
        true -> {ok, Body};
        false -> {error, timeout}
    end;
retry_or_return({response, Status, Headers, _Body}, Request, Origin, Attempts, Delay, Deadline, Cancellation)
  when Attempts > 1,
       (Status =:= 429 orelse Status =:= 502 orelse Status =:= 503 orelse Status =:= 504 orelse Status =:= 529) ->
    case wait(retry_after(Headers, Delay), Deadline, Cancellation) of
        ok -> attempt(Request, Origin, Attempts - 1, min(60000, Delay * 2), Deadline, Cancellation);
        {error, _} = Error -> Error
    end;
retry_or_return({response, Status, _Headers, _Body}, _Request, _Origin, _Attempts,
                _Delay, _Deadline, _Cancellation) ->
    {error, {http_error, Status}};
retry_or_return({error, _} = Error, _Request, _Origin, _Attempts, _Delay, _Deadline, _Cancellation) ->
    Error.

retry_after(Headers, Default) ->
    case lists:keyfind(<<"retry-after">>, 1, Headers) of
        {<<"retry-after">>, Value} -> parse_retry_after(string:trim(binary_to_list(Value)), Default);
        false -> Default
    end.

parse_retry_after(Value, Default) ->
    case string:to_integer(Value) of
        {Seconds, []} when Seconds >= 0 -> Seconds * 1000;
        _ -> retry_date(Value, Default)
    end.

retry_date([_, _, _, _ | _] = Value, Default) ->
    case httpd_util:convert_request_date(Value) of
        bad_date -> Default;
        {Date, _Time} = DateTime ->
            case calendar:valid_date(Date) of
                true ->
                    Future = calendar:datetime_to_gregorian_seconds(DateTime),
                    Now = calendar:datetime_to_gregorian_seconds(calendar:universal_time()),
                    max(0, (Future - Now) * 1000);
                false ->
                    Default
            end
    end;
retry_date(_, Default) ->
    Default.

wait(Delay, Deadline, {ClientMonitor, CallerMonitor}) ->
    case Delay < remaining(Deadline) of
        false ->
            {error, timeout};
        true ->
            receive
                {'DOWN', Monitor, process, _Pid, _Reason}
                  when Monitor =:= ClientMonitor; Monitor =:= CallerMonitor ->
                    {error, not_started}
            after Delay ->
                ok
            end
    end.

remaining(Deadline) ->
    Deadline - erlang:monotonic_time(millisecond).
