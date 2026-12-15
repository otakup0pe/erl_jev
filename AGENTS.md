# AGENTS.md

## Project

`erl_jev` is the Erlang/OTP client for TypeSafe System One. It owns typed
questions, the HTTP exchange, and advisory evaluation helpers. Callers
retrieve evidence and decide how to act on the result.

## Build and Test

Run these from the repository root.

- `make test` and `make test-locked` run the Docker gate with EUnit,
  Common Test, Dialyzer, coverage, and ExDoc.
- `make docs` generates the API reference under `doc/`.
- `make test-live` uses `TYPESAFE_API_KEY` and makes real requests.
  The locked gate uses loopback HTTP fixtures.

## Code layout

- `src/erl_jev.erl` and `erl_jev_question.erl` define the request API
  and typed question constructors.
- `erl_jev_library.erl`, `erl_jev_gate.erl`, and `erl_jev_replay.erl` provide
  versioned question sets, advisory thresholds, and offline calibration.
- `erl_jev_client.erl` owns admission and caller lifetimes.
  `erl_jev_http.erl` owns request deadlines and retries.
- `test/erl_jev_client_SUITE.erl` exercises the wire contract using
  `test/erl_jev_test_http.erl`.

## Conventions

- Keep OTP 27 compatibility and `warnings_as_errors`. Commit dependency
  changes with `rebar.lock`. Use `_checkouts` for local iteration.
- Use binary keys for JSON fields. Validate service responses at the wire
  boundary and keep credentials and request content out of telemetry.
- Use one deadline across connection, requests, and backoff. Keep Gun's
  automatic retries off so the configured attempt cap applies to each batch.
- Keep ExDoc focused on the five supported modules listed by `docs.config`.
  Place public usage in the README or API reference.
