-module(erl_jev_gate).

-moduledoc """
Apply an advisory threshold to a System One answer. Callers own any action
taken after a decision.
""".

-export([decide/2, classify/2]).
-export_type([pick/0]).

-doc "A Noul boolean, Choice option ID, or fractional Score level.".
-type pick() :: boolean() | binary() | number().

-type distribution() :: #{binary() => number()}.
-type error_reason() :: invalid_answer | invalid_threshold.
-type abstention_reason() :: ambiguous | below_threshold.
-type evidence() :: #{
    pick := pick(),
    distribution := distribution(),
    probability := number() | null,
    strength := number(),
    tied := boolean()
}.

-doc """
Return a pick when the answer clears a threshold from 0 to 1. The threshold
applies to the winning Noul probability, the margin between the highest two
Choice probabilities, or the Score confidence. A tied Noul or Choice always
abstains. Valid abstentions include the answer's probability distribution.
Malformed answers return `{abstain, invalid_answer}`.
""".
-spec decide(map(), number()) -> {ok, pick()} | {abstain, distribution() | error_reason()}.
decide(Answer, Threshold) ->
    case classify(Answer, Threshold) of
        {accepted, #{pick := Pick}} -> {ok, Pick};
        {abstained, Reason, #{distribution := Distribution}} -> abstain(Reason, Distribution);
        {error, Reason} -> abstain(Reason, Reason)
    end.

-doc false.
-spec classify(term(), term()) ->
    {accepted, evidence()} | {abstained, abstention_reason(), evidence()} | {error, error_reason()}.
classify(Answer, Threshold) when is_number(Threshold), Threshold >= 0, Threshold =< 1 ->
    case assess(Answer) of
        {ok, #{tied := true} = Evidence} -> {abstained, ambiguous, Evidence};
        {ok, #{strength := Strength} = Evidence} when Strength >= Threshold -> {accepted, Evidence};
        {ok, Evidence} -> {abstained, below_threshold, Evidence};
        {error, invalid_answer} = Error -> Error
    end;
classify(_, _) ->
    {error, invalid_threshold}.

assess(#{<<"type">> := <<"noul">>, <<"noul">> := Yes}) when is_number(Yes), Yes >= 0, Yes =< 1 ->
    No = 1 - Yes,
    Distribution = #{<<"true">> => Yes, <<"false">> => No},
    Probability = max(Yes, No),
    evidence(Yes >= No, Distribution, Probability, Probability, Yes == No);
assess(#{<<"type">> := <<"choice">>, <<"choice">> := Pick,
         <<"probabilities">> := Probabilities, <<"confidence">> := Confidence})
  when is_binary(Pick), is_map(Probabilities), is_number(Confidence), Confidence >= 0, Confidence =< 1 ->
    assess_choice(Pick, Probabilities);
assess(#{<<"type">> := <<"score">>, <<"score">> := Score, <<"confidence">> := Confidence,
         <<"legend">> := Legend, <<"probabilities">> := Probabilities})
  when is_number(Score), Score >= 0, is_number(Confidence), Confidence >= 0, Confidence =< 1,
       is_map(Legend), is_map(Probabilities) ->
    assess_score(Score, Confidence, Legend, Probabilities);
assess(_) ->
    {error, invalid_answer}.

assess_choice(Pick, Probabilities) ->
    case erl_jev_response:valid_distribution(Probabilities) andalso maps:find(Pick, Probabilities) of
        {ok, Probability} ->
            Others = maps:values(maps:remove(Pick, Probabilities)),
            RunnerUp = lists:max([0 | Others]),
            Margin = Probability - RunnerUp,
            case Margin >= 0 of
                true -> evidence(Pick, Probabilities, Probability, Margin, Margin == 0);
                false -> {error, invalid_answer}
            end;
        false -> {error, invalid_answer};
        error -> {error, invalid_answer}
    end.

assess_score(Score, Confidence, Legend, Probabilities) ->
    LevelCount = map_size(Legend),
    case LevelCount >= 2 andalso LevelCount =< 10 andalso Score =< LevelCount - 1 of
        true ->
            ExpectedKeys = [integer_to_binary(Level) || Level <- lists:seq(0, LevelCount - 1)],
            case lists:sort(maps:keys(Legend)) =:= ExpectedKeys andalso
                 lists:sort(maps:keys(Probabilities)) =:= ExpectedKeys andalso
                 erl_jev_response:valid_distribution(Probabilities) of
                true -> evidence(Score, Probabilities, null, Confidence, false);
                false -> {error, invalid_answer}
            end;
        false ->
            {error, invalid_answer}
    end.

evidence(Pick, Distribution, Probability, Strength, Tied) ->
    {ok, #{
        pick => Pick,
        distribution => Distribution,
        probability => Probability,
        strength => Strength,
        tied => Tied
    }}.

abstain(Reason, Detail) ->
    case lists:keymember(telemetry, 1, application:which_applications()) of
        true -> telemetry:execute([erl_jev, gate, abstain], #{count => 1}, #{reason => Reason});
        false -> ok
    end,
    {abstain, Detail}.
