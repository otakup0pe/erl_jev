-module(erl_jev_client).
-moduledoc false.
-behaviour(gen_server).

-export([start_link/0, request/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, format_status/1]).

-define(MAX_TIMEOUT, 4294967295).

-type operation() :: models | {evaluate, erl_jev:state(), erl_jev:questions(), map()}.

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-spec request(operation()) -> erl_jev:result().
request(Operation) ->
    Started = erlang:monotonic_time(millisecond),
    try gen_server:call(?MODULE, {request, Operation, Started}, infinity)
    catch
        exit:{noproc, {gen_server, call, _}} -> {error, not_started};
        exit:{normal, {gen_server, call, _}} -> {error, not_started};
        exit:{shutdown, {gen_server, call, _}} -> {error, not_started}
    end.

init([]) ->
    case configuration() of
        {ok, Config} -> {ok, #{config => Config, pending => #{}}};
        {error, Reason} -> {stop, Reason}
    end.

handle_call({request, _Operation, _Started}, _From, #{config := Config, pending := Pending} = State)
  when map_size(Pending) >= map_get(max_in_flight, Config) ->
    {reply, {error, overloaded}, State};
handle_call({request, Operation, Started}, {Caller, _} = From,
            #{config := Config, pending := Pending} = State) ->
    Client = self(),
    {Pid, Monitor} = spawn_monitor(fun() ->
        ClientMonitor = monitor(process, Client),
        CallerMonitor = monitor(process, Caller),
        Cancellation = {ClientMonitor, CallerMonitor},
        Result = run(Operation, Started, Config, Cancellation),
        Client ! {request_done, self(), Result}
    end),
    {noreply, State#{pending := Pending#{Pid => {Monitor, From}}}}.

handle_cast(_Message, State) ->
    {noreply, State}.

handle_info({request_done, Pid, Result}, #{pending := Pending} = State) ->
    case maps:take(Pid, Pending) of
        {{Monitor, From}, Rest} ->
            true = demonitor(Monitor, [flush]),
            gen_server:reply(From, Result),
            {noreply, State#{pending := Rest}};
        error ->
            {noreply, State}
    end;
handle_info({'DOWN', Monitor, process, Pid, _Reason}, #{pending := Pending} = State) ->
    case maps:take(Pid, Pending) of
        {{Monitor, From}, Rest} ->
            gen_server:reply(From, {error, transport_error}),
            {noreply, State#{pending := Rest}};
        error ->
            {noreply, State}
    end;
handle_info(_Message, State) ->
    {noreply, State}.

format_status(#{state := #{config := Config} = State} = Status) ->
    Status#{state := State#{config := maps:remove(key, Config)}}.

configuration() ->
    Config = maps:from_list(application:get_all_env(erl_jev)),
    #{
        base_url := BaseUrl,
        model := Model,
        call_timeout := Timeout,
        max_in_flight := InFlight,
        max_attempts := Attempts,
        retry_base_ms := RetryBase,
        key_provider := Provider
    } = Config,
    case {
        erl_jev_http:origin(BaseUrl),
        erl_jev_request:valid_model(Model),
        valid_timeout(Timeout),
        is_integer(InFlight) andalso InFlight > 0,
        is_integer(Attempts) andalso Attempts > 0,
        is_integer(RetryBase) andalso RetryBase >= 0
    } of
        {{ok, Origin}, true, true, true, true, true} ->
            Runtime = maps:with([model, call_timeout, max_in_flight, max_attempts, retry_base_ms], Config),
            with_key(Runtime#{origin => Origin}, Provider);
        {_, _, _, _, _, _} ->
            {error, invalid_config}
    end.

with_key(Config, Provider) ->
    case key_value(Provider) of
        {ok, Key} -> {ok, Config#{key => Key}};
        {error, invalid_api_key} = Error -> Error
    end.

key_value(Provider) when is_function(Provider, 0) ->
    normalize_key(Provider());
key_value({Module, Function, Args}) when is_atom(Module), is_atom(Function), is_list(Args) ->
    normalize_key(apply(Module, Function, Args));
key_value(_) ->
    {error, invalid_api_key}.

normalize_key(Key) when is_list(Key) ->
    case unicode:characters_to_binary(Key) of
        Binary when is_binary(Binary) -> normalize_key(Binary);
        {error, _, _} -> {error, invalid_api_key};
        {incomplete, _, _} -> {error, invalid_api_key}
    end;
normalize_key(Key) when is_binary(Key), byte_size(Key) > 0 ->
    case lists:all(fun(C) -> C > 32 andalso C < 127 end, binary_to_list(Key)) of
        true -> {ok, Key};
        false -> {error, invalid_api_key}
    end;
normalize_key(_) ->
    {error, invalid_api_key}.

run(models, Started, #{call_timeout := Timeout} = Config, Cancellation)
  when is_integer(Started), is_integer(Timeout) ->
    with_telemetry(models, fun() ->
        erl_jev_http:models(Config, Started + Timeout, Cancellation)
    end);
run({evaluate, State, Questions, Options}, Started, Config, Cancellation) ->
    case eval_options(Options, Config) of
        {ok, Model, Timeout} ->
            with_telemetry(evaluate, fun() ->
                case erl_jev_request:encode_batches(State, Questions, Model) of
                    {ok, Batches} ->
                        erl_jev_http:evaluate(Batches, Model, Config, Started + Timeout, Cancellation);
                    {error, _} = Error ->
                        Error
                end
            end);
        {error, _} = Error ->
            Error
    end.

eval_options(Options, #{model := DefaultModel, call_timeout := DefaultTimeout}) when is_map(Options) ->
    Model = maps:get(model, Options, DefaultModel),
    Timeout = maps:get(timeout, Options, DefaultTimeout),
    case {map_size(maps:without([model, timeout], Options)), valid_timeout(Timeout)} of
        {0, true} -> {ok, Model, Timeout};
        {_, _} -> {error, invalid_options}
    end;
eval_options(_, _) ->
    {error, invalid_options}.

valid_timeout(Timeout) ->
    is_integer(Timeout) andalso Timeout > 0 andalso Timeout =< ?MAX_TIMEOUT.

with_telemetry(Operation, Run) ->
    Start = erlang:monotonic_time(),
    Metadata = #{operation => Operation},
    telemetry:execute([erl_jev, request, start], #{system_time => erlang:system_time()}, Metadata),
    Result = Run(),
    Measurements = #{duration => erlang:monotonic_time() - Start},
    case Result of
        {ok, _} ->
            telemetry:execute([erl_jev, request, stop], Measurements, Metadata);
        {error, Reason} ->
            telemetry:execute([erl_jev, request, exception], Measurements, Metadata#{reason => Reason})
    end,
    Result.
