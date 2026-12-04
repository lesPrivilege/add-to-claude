# Hand-off format (format 1)

Outward Markdown contract produced by `src/projection.js` and linked by `native/Prepared.swift`.

## Versioning policy

- Breaking changes to the outward structure (renaming/removing headings, reordering sections) bump the format number here and go in release notes.
- Non-breaking additions (new content checks, file statuses, or internal ChatGPT markup unwrapping that converges to plain Markdown) do not break format 1.
- Text is data: preserve source order on the selected branch; never summarize or reorder.

## Stable outward shape

- Header: `# <escaped title>`, `Source: <url> · <N> turns · verification: verified|partial|unverified`, optional scope line (`Turn N of M` / `Turns A–B of M` / `Selected turns: …` with optional `· <note>`), `<!-- selected branch: <id> -->`, optional `## Content checks`.
- Turns: `## Turn <pos> — User|Assistant`, `<!-- source: <locators> -->`, optional `_Content: <fidelity>_`, original Markdown body, optional `### Visible on ChatGPT · unverified`, `### ChatGPT UI source`, `### References` (cited first by first mention, then other links), `### Files`, optional top-level `## Files` (unassigned) and `## Selected files`.
- File-path hand-off: `handoff-<conv>-<win>-<scope>.add-to-claude.md` (distinct incremental Adds use `-2`, `-3`…; identical bytes reuse). Receivers get one line `@"<path>"` with no newline or shell-active characters. Large files (≥4 turns or ≥120 lines) prepend `<!-- turn-index … -->`.
- Local file links inside the same folder use portable `./<filename>`; others use absolute paths. Double backticks wrap paths containing a backtick.
