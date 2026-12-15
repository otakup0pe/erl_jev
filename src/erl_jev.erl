-module(erl_jev).

-moduledoc """
Evaluate caller-supplied evidence with TypeSafe System One.

Start the OTP application before evaluating questions. The caller retrieves
evidence and decides whether to act on the advisory result.
""".

-export([evaluate/2, evaluate/3, models/0]).
-export_type([state/0, questions/0, result/0, error_reason/0]).

-doc "A UTF-8 string, JSON object with binary keys, or JSON array.".
-type state() :: binary() | map() | list().
-doc "A nonempty map from question IDs to typed questions.".
-type questions() :: #{binary() => erl_jev_question:question()}.
-type error_reason() ::
    invalid_state | invalid_questions | invalid_model | invalid_options |
    request_too_large | not_started | overloaded | timeout | invalid_response |
    transport_error | {http_error, 100..599}.
-type result() :: {ok, map()} | {error, error_reason()}.

-doc "Evaluate typed questions using the configured model and timeout.".
-spec evaluate(state(), questions()) -> result().
evaluate(State, Questions) ->
    evaluate(State, Questions, #{}).

-doc """
Evaluate typed questions with optional `model` and `timeout` overrides.

The model must be a concrete version such as `jev-1.13.0`. Batches and
retries share the millisecond timeout. A successful response contains the
answering `<<"model">>`, the `<<"answers">>` keyed by question ID, and
`<<"usage">>`. An HTTP failure returns `{error, {http_error, Status}}`.
""".
-spec evaluate(state(), questions(), #{model => binary(), timeout => pos_integer()}) -> result().
evaluate(State, Questions, Options) ->
    erl_jev_client:request({evaluate, State, Questions, Options}).

-doc "List the model aliases available to the configured API key.".
-spec models() -> result().
models() ->
    erl_jev_client:request(models).
