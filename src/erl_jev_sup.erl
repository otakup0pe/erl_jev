-module(erl_jev_sup).
-moduledoc false.
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    Child = #{id => erl_jev_client, start => {erl_jev_client, start_link, []}},
    {ok, {#{strategy => one_for_one}, [Child]}}.
