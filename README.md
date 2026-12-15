# erl_jev

[![CI](https://github.com/otakup0pe/erl_jev/actions/workflows/test.yml/badge.svg)](https://github.com/otakup0pe/erl_jev/actions/workflows/test.yml)
[![Maintenance](https://img.shields.io/maintenance/yes/2026.svg)](https://github.com/otakup0pe/erl_jev)
[![Release](https://img.shields.io/github/v/release/otakup0pe/erl_jev)](https://github.com/otakup0pe/erl_jev/releases)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

Erlang/OTP client for [TypeSafe System One](https://github.com/typesafe-docs/typesafeai/blob/main/docs/09-api-reference.md)
with typed Noul (yes/no), Choice, and Score questions.

## Requirements

- Erlang/OTP 27 or newer
- Rebar3

## Quick Start

Add a published Git tag from [releases](https://github.com/otakup0pe/erl_jev/releases)
to `deps` in `rebar.config` and add `erl_jev` to your application's
`applications` list. To try it from a checkout, set `TYPESAFE_API_KEY`
in your environment and run `rebar3 shell`.

```erlang
{ok, _} = application:ensure_all_started(erl_jev).
{ok, Question} = erl_jev_question:noul(<<"Does the report support the claim about this build?">>).
State = #{<<"claim">> => <<"Build 42 deployed successfully">>,
          <<"report">> => <<"Deployment report for build 42 records status completed.">>}.
{ok, #{<<"answers">> := Answers}} = erl_jev:evaluate(State, #{<<"supported">> => Question}).
maps:get(<<"supported">>, Answers).
```

System One receives the state and questions and bills evaluations. Send
evidence you can share. The [API reference](https://otakup0pe.github.io/erl_jev/)
covers typed questions, versioned question sets, advisory thresholds, and
replay against labelled examples.

Use the same call from an OTP worker, service handler, or batch job. An agent
can also call it through a [Klotho](https://github.com/otakup0pe/klotho) tool
handler in [Moirai](https://github.com/otakup0pe/moirai). Your application
supplies the evidence and decides how to act on the result.

## Configuration

Override defaults under `erl_jev` in `sys.config` or configure the application
before starting it.

| Setting | Default | Purpose |
| --- | --- | --- |
| `key_provider` | `{os, getenv, ["TYPESAFE_API_KEY"]}` | Zero-arity function or MFA that supplies the key at startup. |
| `model` | `<<"jev-1.13.0">>` | Concrete Jev model version. Reuse the version used to calibrate your thresholds. |
| `call_timeout` | `10000` | Millisecond budget shared by batches and retries. |

For runtime credentials, point `key_provider` at a function supplied by your
application. In this example, `my_secrets:typesafe_key/0` fetches the key from
your secret store and returns it as a binary.

```erlang
ok = application:load(erl_jev).
ok = application:set_env(erl_jev, key_provider, {my_secrets, typesafe_key, []}).
{ok, _} = application:ensure_all_started(erl_jev).
```

The client calls the provider when it starts and holds the returned key in
memory. Restart the client to fetch a rotated key.

See [`erl_jev.app.src`](src/erl_jev.app.src) for the full list.

## Testing

Run `make test` or `make test-locked` for the checkout-free Docker gate.
It runs EUnit, Common Test with loopback HTTP fixtures, Dialyzer, coverage,
and ExDoc. Use `make docs` to preview the reference at `doc/index.html`.
`make test-live` makes real requests and requires `TYPESAFE_API_KEY`.

## Note on AI Usage

This project has been developed with AI assistance. AI-assisted contributions
are welcome. Have a human review AI-generated work before submitting an issue
or pull request. Disclose the AI use in the issue or pull request, including
AI-assisted reviews. Contributors must be able to explain and defend the work
they submit.

## Feedback

Questions, bugs, and feature requests are welcome in
[GitHub issues](https://github.com/otakup0pe/erl_jev/issues).

## License

Apache-2.0. See [LICENSE](LICENSE).
