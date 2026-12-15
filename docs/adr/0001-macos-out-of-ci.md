# macOS is out of CI for now

The `selftest` job no longer runs on `macos-latest`. The selftest takes about 2.5 minutes there, but the macOS runner queue held each job for 5 to 75 minutes, so every push waited on it. Ubuntu runs the selftest and shellcheck alone.

## Consequences

- macOS stays a supported platform, marked "not checked by CI" in the READMEs. The macOS code paths in the scripts (`gtimeout`/`shasum` fallbacks, the `uname` checks) and the `brew install` step in `ci.yml` stay as they are.
- BSD userland and bash differences now reach macOS users unchecked. The macOS job is what caught the `sed -i` that BSD sed rejects (`63dfa55`).

## When it comes back

On the first macOS bug a user reports: put `macos-latest` back in the `selftest` matrix in `.github/workflows/ci.yml`.
