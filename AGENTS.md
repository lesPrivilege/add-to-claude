# add-to-claude

Independent project. Never modify or push `/workspace/Praxis`.

Mechanical security, dependency, metadata, icon, and doc-link invariants are checked by `npm run lint` and `npm test`. Keep these irreducible boundaries:

- Keep the app small, passive, and local. Never send, execute, press Return, scrape history, add telemetry, or keep a persistent conversation archive. No compatibility layers when shapes change.
- Preserve source order, locators, original Markdown where available, and explicit verification state. Clipboard copied does not mean pasted.
- Never alter managed browser policy to pass a test. Before a release, run `npm run check`, require independent review of security, functionality, and rendered UX, and record checks run, checks not run, and real-machine evidence separately in `docs/support-matrix.md` and `docs/release-checklist.md`.
