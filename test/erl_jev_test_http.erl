-module(erl_jev_test_http).

-export([start/1, stop/0, request_count/1, base_url/0]).
-export([init/2]).

start(Respond) ->
    Counter = atomics:new(1, []),
    Dispatch = cowboy_router:compile([{'_', [{"/[...]", ?MODULE, {Counter, Respond}}]}]),
    Transport = #{socket_opts => [{ip, {127, 0, 0, 1}}, {port, 0}]},
    {ok, _} = cowboy:start_clear(?MODULE, Transport, #{env => #{dispatch => Dispatch}}),
    Counter.

stop() ->
    cowboy:stop_listener(?MODULE).

request_count(Counter) ->
    atomics:get(Counter, 1).

base_url() ->
    "http://127.0.0.1:" ++ integer_to_list(ranch:get_port(?MODULE)).

init(Request0, {Counter, Respond} = State) ->
    {Body, Request} = read_body(Request0, []),
    Attempt = atomics:add_get(Counter, 1, 1),
    Observed = #{
        method => cowboy_req:method(Request),
        path => cowboy_req:path(Request),
        headers => cowboy_req:headers(Request),
        body => Body
    },
    {Status, Headers, Payload} = Respond(Attempt, Observed),
    Response = cowboy_req:reply(Status, Headers, Payload, Request),
    {ok, Response, State}.

read_body(Request0, Acc) ->
    case cowboy_req:read_body(Request0) of
        {more, Chunk, Request} -> read_body(Request, [Chunk | Acc]);
        {ok, Chunk, Request} -> {iolist_to_binary(lists:reverse([Chunk | Acc])), Request}
    end.
