-module(erl_jev_app).
-moduledoc false.
-behaviour(application).

-export([start/2, stop/1]).

start(_Type, _Args) ->
    erl_jev_sup:start_link().

stop(_State) ->
    ok.
