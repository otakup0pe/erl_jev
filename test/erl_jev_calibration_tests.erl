-module(erl_jev_calibration_tests).

-include_lib("eunit/include/eunit.hrl").

choice_uses_probability_margin_test() ->
    Probabilities = #{<<"a">> => 0.75, <<"b">> => 0.25},
    Answer = choice(<<"a">>, Probabilities),
    ?assertEqual({ok, <<"a">>}, erl_jev_gate:decide(Answer, 0.5)),
    ?assertEqual({abstain, Probabilities}, erl_jev_gate:decide(Answer, 0.51)),
    ?assertEqual(
        {abstain, invalid_answer},
        erl_jev_gate:decide(choice(<<"b">>, Probabilities), 0)
    ).

choice_rejects_unnormalized_probabilities_test() ->
    ?assertEqual({abstain, invalid_answer},
        erl_jev_gate:decide(choice(<<"a">>, #{<<"a">> => 0.9, <<"b">> => 0.2}), 0.5)).

choice_allows_floating_point_rounding_test() ->
    ?assertEqual({ok, <<"a">>},
        erl_jev_gate:decide(choice(<<"a">>, #{<<"a">> => 0.7000000001, <<"b">> => 0.3}), 0.3)).

score_rejects_unnormalized_probabilities_test() ->
    Answer = (score())#{<<"probabilities">> := #{<<"0">> => 0.1, <<"1">> => 0.7}},
    ?assertEqual({abstain, invalid_answer}, erl_jev_gate:decide(Answer, 0.5)).

noul_decision_and_tie_test() ->
    ?assertEqual({ok, false}, erl_jev_gate:decide(noul(0.125), 0.875)),
    ?assertEqual({ok, true}, erl_jev_gate:decide(noul(0.875), 0.875)),
    ?assertEqual(
        {abstain, #{<<"true">> => 0.5, <<"false">> => 0.5}},
        erl_jev_gate:decide(noul(0.5), 0)
    ).

choice_tie_test() ->
    Probabilities = #{<<"a">> => 0.5, <<"b">> => 0.5},
    ?assertEqual(
        {abstain, Probabilities}, erl_jev_gate:decide(choice(<<"b">>, Probabilities), 0)
    ).

score_keeps_fractional_level_test() ->
    Answer = score(),
    #{<<"probabilities">> := Probabilities} = Answer,
    ?assertEqual({ok, 0.75}, erl_jev_gate:decide(Answer, 0.625)),
    ?assertEqual({abstain, Probabilities}, erl_jev_gate:decide(Answer, 0.75)),
    ?assertEqual(
        {abstain, invalid_answer}, erl_jev_gate:decide(Answer#{<<"score">> => 2}, 0)
    ).

invalid_gate_input_test() ->
    ?assertEqual({abstain, invalid_threshold}, erl_jev_gate:decide(noul(1), 1.01)),
    ?assertEqual({abstain, invalid_answer}, erl_jev_gate:decide(noul(-1), 0)),
    ?assertEqual(
        {abstain, invalid_answer},
        erl_jev_gate:decide(choice(<<"a">>, #{<<"a">> => 1, <<"b">> => -1}), 0)
    ).

library_version_lookup_test() ->
    {ok, FirstQuestion} = erl_jev_question:noul(<<"Is the account suspended?">>),
    {ok, SecondQuestion} = erl_jev_question:noul(<<"Is the account suspended for billing?">>),
    First = question_set(1, FirstQuestion),
    Second = (question_set(2, SecondQuestion))#{threshold => 0.875},
    {ok, Library} = erl_jev_library:new([First, Second]),
    ?assertEqual({ok, First}, erl_jev_library:lookup(Library, <<"account">>, 1)),
    ?assertEqual({ok, Second}, erl_jev_library:lookup(Library, <<"account">>, 2)),
    ?assertEqual({error, not_found}, erl_jev_library:lookup(Library, <<"account">>, 3)),
    ?assertEqual({error, duplicate_version}, erl_jev_library:new([First, First])),
    ?assertEqual({error, invalid_definition}, erl_jev_library:new([First#{model => <<"jev-latest">>}])).

replay_reports_coverage_and_reliability_test() ->
    Rows = [
        #{answer => noul(0.875), truth => true},
        #{answer => choice(<<"a">>, #{<<"a">> => 0.75, <<"b">> => 0.25}), truth => <<"b">>},
        #{answer => noul(0.5), truth => true},
        #{answer => score(), truth => 1},
        #{answer => noul(0.875), truth => <<"invalid boolean label">>}
    ],
    {ok, Report} = erl_jev_replay:report(Rows, 0.5),
    ?assertMatch(
        #{
            total := 5, accepted := 3, abstained := 1, invalid := 1, coverage := 0.75,
            accuracy := 0.5, score_mean_absolute_error := 0.25,
            reliability := [
                #{lower := 0.7, count := 1, accuracy := +0.0, mean_confidence := 0.75},
                #{lower := 0.8, count := 1, accuracy := 1.0, mean_confidence := 0.875}
            ]
        },
        Report
    ).

replay_without_accepted_rows_test() ->
    ?assertMatch(
        {ok, #{accuracy := null, coverage := null, score_mean_absolute_error := null}},
        erl_jev_replay:report([], 0.5)
    ),
    ?assertEqual({error, invalid_threshold}, erl_jev_replay:report([], -1)),
    ?assertEqual({error, invalid_rows}, erl_jev_replay:report([invalid | invalid_tail], 0.5)).

choice(Pick, Probabilities) ->
    #{
        <<"type">> => <<"choice">>, <<"choice">> => Pick,
        <<"probabilities">> => Probabilities, <<"confidence">> => 0.5
    }.

noul(Probability) ->
    #{<<"type">> => <<"noul">>, <<"noul">> => Probability}.

score() ->
    #{
        <<"type">> => <<"score">>, <<"score">> => 0.75, <<"confidence">> => 0.625,
        <<"probabilities">> => #{<<"0">> => 0.25, <<"1">> => 0.75},
        <<"legend">> => #{<<"0">> => <<"Low">>, <<"1">> => <<"High">>}
    }.

question_set(Version, Question) ->
    #{
        name => <<"account">>, version => Version, model => <<"jev-1.13.0">>,
        questions => #{<<"suspended">> => Question}, threshold => 0.75
    }.
