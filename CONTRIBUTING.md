# Contributing

Keep changes small and focused. No compatibility layers when a data shape changes.

Run `npm run check` (`lint`, `test`, `test:browser`, `test:native`) and `npm run format:check`. Report checks run, checks not run (such as Accessibility without terminal permission), and real-machine observations separately.

- Compiler output changes: regenerate `tests/fixtures/bridge-messages.json` with `node scripts/make-bridge-fixture.js` and review the diff.
- ChatGPT data-shape changes: add a synthetic fixture and describe the real case in words without pasting real data.
- Security issues: report privately per [SECURITY.md](SECURITY.md).

Contributions are licensed under [MIT](LICENSE).
