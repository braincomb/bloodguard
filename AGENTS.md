This is a Blood package (`package.blood` + `.blood` files).
Run `blood guide` for syntax/laws, `blood guide std` for typed stdlib signatures, and `blood guide list` for all topics.
Run `blood check` and `blood test` after edits (both auto-sync disk).

Environment: native builds and `blood test` need Clang —
`export PATH="$HOME/.blood/bin:$PATH"` and `export BLOOD_CC="$HOME/.local/llvm18/usr/bin/clang-18"`.
Without `BLOOD_CC`, `blood test` refuses every test with "could not start clang".

`blood test` includes end-to-end integration tests that exec `./main` —
run `blood build` first so they exercise the current binary.

Behavioral oracle (local, git-ignored): `reference/` holds a copy of the original
SSHGuard 2.4.3 C sources and shell backends; `reference/tests.txt` is the
219-case parser corpus (the corpus test skips when it is absent).
Log messages, protocol lines, and timing semantics must match the original.

## Commit messages

Use Conventional Commits: `<type>[(<scope>)]: <description>` — for example
`feat: reload whitelist on SIGHUP`, `fix(fw): batch nft element additions`,
`docs: document SIGHUP reload semantics`. Allowed types: feat, fix, docs,
refactor, perf, test, build, ci, chore. The description is lowercase,
imperative, and has no trailing period; put rationale and details in the
body and issue references in footers (`Refs: <url>`).
