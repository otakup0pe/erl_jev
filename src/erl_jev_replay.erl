-module(erl_jev_replay).

-moduledoc """
Calibrate an advisory threshold against previously labelled System One
answers without making service calls.
""".

-export([report/2]).
-export_type([row/0, report/0]).

-doc "A recorded answer and its independently assigned ground truth.".
-type row() :: #{answer := map(), truth := erl_jev_gate:pick()}.
-type rate() :: float() | null.
-type bin() :: #{lower := float(), upper := float(), count := pos_integer(),
                 accuracy := float(), mean_confidence := float()}.

-doc "Coverage, accepted accuracy, Score error, and categorical reliability.".
-type report() :: #{
    total := non_neg_integer(),
    accepted := non_neg_integer(),
    abstained := non_neg_integer(),
    invalid := non_neg_integer(),
    coverage := rate(),
    accuracy := rate(),
    score_mean_absolute_error := rate(),
    reliability := [bin()]
}.

-record(counts, {
    accepted = 0,
    abstained = 0,
    invalid = 0,
    categorical = 0,
    correct = 0,
    scored = 0,
    score_error = 0.0,
    bins = #{}
}).

-doc """
Apply a threshold to replay rows. Report acceptance coverage over valid rows,
accuracy over accepted Noul and Choice decisions, and mean absolute error
over accepted Scores. Score labels use the same units as the response rubric.

Reliability bins compare model probability with observed accuracy for all
valid categorical predictions, including those below the threshold. Ties have
no prediction and do not enter the bins. A rate with no samples is `null`.
""".
-spec report([row()], number()) -> {ok, report()} | {error, invalid_threshold | invalid_rows}.
report(Rows, Threshold) when is_number(Threshold), Threshold >= 0, Threshold =< 1 ->
    collect(Rows, Threshold, #counts{});
report(_, _) ->
    {error, invalid_threshold}.

collect([], _Threshold, Counts) ->
    {ok, summarize(Counts)};
collect([Row | Rest], Threshold, Counts) ->
    collect(Rest, Threshold, count_row(Row, Threshold, Counts));
collect(_, _Threshold, _Counts) ->
    {error, invalid_rows}.

count_row(#{answer := Answer, truth := Truth}, Threshold, Counts) ->
    case erl_jev_gate:classify(Answer, Threshold) of
        {accepted, Evidence} -> tally(accepted, Evidence, Truth, Counts);
        {abstained, _, Evidence} -> tally(abstained, Evidence, Truth, Counts);
        {error, invalid_answer} -> invalid(Counts)
    end;
count_row(_, _Threshold, Counts) ->
    invalid(Counts).

tally(Status, Evidence, Truth, Counts) ->
    case compatible_label(Evidence, Truth) of
        true -> count_prediction(Status, Evidence, Truth, Counts);
        false -> invalid(Counts)
    end.

compatible_label(#{pick := Pick}, Truth) when is_boolean(Pick) ->
    is_boolean(Truth);
compatible_label(#{pick := Pick, distribution := Distribution}, Truth) when is_binary(Pick) ->
    is_binary(Truth) andalso is_map_key(Truth, Distribution);
compatible_label(#{pick := Pick, distribution := Distribution}, Truth) when is_number(Pick) ->
    is_number(Truth) andalso Truth >= 0 andalso Truth =< map_size(Distribution) - 1.

count_prediction(abstained, Evidence, Truth, #counts{abstained = Count} = Counts) ->
    calibrate(Evidence, Truth, Counts#counts{abstained = Count + 1});
count_prediction(accepted, #{pick := Pick}, Truth,
                 #counts{accepted = Count, scored = Scored, score_error = Error} = Counts)
  when is_number(Pick) ->
    Counts#counts{accepted = Count + 1, scored = Scored + 1, score_error = Error + abs(Pick - Truth)};
count_prediction(accepted, #{pick := Pick} = Evidence, Truth,
                 #counts{accepted = Count, categorical = Categorical, correct = Correct} = Counts) ->
    calibrate(Evidence, Truth, Counts#counts{
        accepted = Count + 1,
        categorical = Categorical + 1,
        correct = Correct + correct(Pick, Truth)
    }).

invalid(#counts{invalid = Count} = Counts) ->
    Counts#counts{invalid = Count + 1}.

calibrate(#{tied := true}, _Truth, Counts) ->
    Counts;
calibrate(#{probability := null}, _Truth, Counts) ->
    Counts;
calibrate(#{pick := Pick, probability := Probability}, Truth, #counts{bins = Bins} = Counts) ->
    Index = min(9, trunc(Probability * 10)),
    {Count, Correct, Sum} = maps:get(Index, Bins, {0, 0, 0.0}),
    Bin = {Count + 1, Correct + correct(Pick, Truth), Sum + Probability},
    Counts#counts{bins = Bins#{Index => Bin}}.

correct(Pick, Pick) -> 1;
correct(_, _) -> 0.

summarize(#counts{accepted = Accepted, abstained = Abstained, invalid = Invalid,
                  categorical = Categorical, correct = Correct, scored = Scored,
                  score_error = ScoreError, bins = Bins}) ->
    #{
        total => Accepted + Abstained + Invalid,
        accepted => Accepted,
        abstained => Abstained,
        invalid => Invalid,
        coverage => ratio(Accepted, Accepted + Abstained),
        accuracy => ratio(Correct, Categorical),
        score_mean_absolute_error => ratio(ScoreError, Scored),
        reliability => [summarize_bin(Index, Bin) || {Index, Bin} <- lists:sort(maps:to_list(Bins))]
    }.

summarize_bin(Index, {Count, Correct, Sum}) ->
    #{
        lower => Index / 10,
        upper => (Index + 1) / 10,
        count => Count,
        accuracy => Correct / Count,
        mean_confidence => Sum / Count
    }.

ratio(_, 0) -> null;
ratio(Numerator, Denominator) -> Numerator / Denominator.
