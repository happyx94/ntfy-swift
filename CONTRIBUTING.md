# Contributing

Bug reports and PRs are welcome. Small PRs on one topic are easiest to review.

- Bugs: use the bug report form. It asks for the versions we need and a small example.
- New API or a behavior change: open an issue first so we can agree on the shape.
- Add a test for what you change, and a line under `Unreleased` in `CHANGELOG.md`.

## Running the checks

Swift 6.0 is the oldest supported version. These are the checks CI runs:

```sh
swift build -c release -Xswiftc -warnings-as-errors
swift test
```

Some tests talk to a real ntfy server. The `linux` job in `.github/workflows/ci.yml` shows how CI starts one.

## Security

Please report security problems privately, as described in [SECURITY.md](SECURITY.md).
