# Documentation

The living documents describe Add to Claude as it is at `main`. The archive keeps what they replaced.

## Living

- [../README.md](../README.md): what the app does, privacy, installing the beta, building and testing (English and Chinese).
- [../CONTRIBUTING.md](../CONTRIBUTING.md) and [../SECURITY.md](../SECURITY.md): the rules a change must keep, the checks to run, and how to report a vulnerability. The project is under the [MIT License](../LICENSE).
- [architecture.md](architecture.md): how the panel, the page scripts, the compiler and the native app fit together, and what is stored where.
- [architecture-review.md](architecture-review.md) records the decisions and outstanding evidence from the performance and code-size review.
- [product-contract.md](product-contract.md): the owner's design decisions, the required behaviour (R1–R8) and where each stands.
- [shapes.md](shapes.md): every ChatGPT data shape the code reads, the test that pins it, and how a change shows up.
- [support-matrix.md](support-matrix.md): evidence for the current release, split into owner-verified, synthetic and not run.
- [release-checklist.md](release-checklist.md): the gates for the next release and how to cut a candidate and publish.
- [roadmap.md](roadmap.md): maturity and maintenance work, the next forms and the shape that keeps sources and destinations independent.
- [handoff-format.md](handoff-format.md): the hand-off text as an outward contract (format 1), and the rules for changing it.
- [threat-model.md](threat-model.md): what is trusted, each boundary's checks, and the accepted risks.
- [decisions/](decisions/): [incremental hand-off](decisions/incremental-handoff.md), [reading and projection](decisions/reading-and-projection.md) (cards as plain text, passive reading, citation marks, terminals) and the shelved [DeepSeek Harness plugin](decisions/deepseek-harness-plugin.md).
- [release/](release/): the published release notes for [0.6.0](release/0.6.0.md), [0.6.1](release/0.6.1.md), [0.7.0](release/0.7.0.md), [0.8.0](release/0.8.0.md), [0.8.1](release/0.8.1.md) and [0.9.0](release/0.9.0.md).
- [design/icons/](design/icons/README.md): the shipped menu-bar glyph and app icon, and the icon grammar.

## Archive

[archive/](archive/) holds superseded material, unchanged apart from a note at the top of each file, fixed relative links, and one section moved into `research.md`.

- [release-0.6.0/](archive/release-0.6.0/0.6.0-rc.3.md): evidence for 0.6.0-rc.1 to rc.7 and the owner's run sheet.
- [workorders/](archive/workorders/): WO-01 (incremental hand-off), WO-02 (icons) and the design reference registry, all delivered in 0.6.0.
- [design-icons/](archive/design-icons/README.md): the first icon round (D1–D3), R2, the reference sources and the reference board.
- [release-readiness-2026-10-16.md](archive/release-readiness-2026-10-16.md): the readiness review written before 0.6.0-rc.1.
- [mac-acceptance.md](archive/mac-acceptance.md): the Mac acceptance log from 2026-10-14 and 2026-10-16, before 0.6.0.
- [research.md](archive/research.md): the integration research of 2026-10-12 and 2026-10-13, and the reference evidence first recorded in the product contract.
