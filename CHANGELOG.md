# Changelog

## [Unreleased]

### Added

- An OTP client for TypeSafe System One with typed Noul, Choice, and Score questions.
- Versioned question sets, confidence gates, and replay reports for calibration.
- A credential-free test gate and an opt-in live smoke test.

### Fixed

- Retry TypeSafe's `529 Overloaded` responses within the configured attempt limit and deadline.
- Reject unnormalized Choice and Score probabilities in responses and advisory decisions.
- Check the request deadline again when the HTTP connection becomes ready.
