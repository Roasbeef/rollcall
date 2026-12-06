# Working with the Roll Call wiki

Start implementation work from [NEXT.md](NEXT.md) and the [runtime design](docs/design.md). Use the [wiki index](wiki/index.md) to find rationale and evidence. These instructions apply to wiki maintenance.

## Ingest a source

Record the original file or a revision-pinned link in [raw/](raw/README.md). Preserve original material and add a new record when a source changes. Cite the relevant document, commit, test, or theorem from each affected wiki page. Integrate new evidence into existing pages and link related topics in both directions where that helps navigation. Refresh the index and append a dated entry to the log. If two sources disagree, describe the disagreement and identify which revision each describes.

## Answer a question

Follow the index to the relevant page, then check its sources before answering. Cite the supporting evidence. File a reusable conclusion back into the relevant page when it adds a decision, an explanation, or a finding future contributors are likely to need. Mark proposals, observed behavior, measurements, and proved claims according to the evidence available. Use the implementation handoff for work sequencing.

## Lint the wiki

Walk the index and check relative links, unlisted or unreachable pages, and claims that have lost their citations. Check whether recent implementation changes supersede a design claim. For a claimed proof, link the theorem and its assumptions. For a performance claim, link the benchmark and configuration. Record meaningful repairs or unresolved conflicts in [the log](wiki/log.md).

Use ordinary Markdown links so pages work in a clone and on GitHub. Keep the log chronological and append entries under headings of the form `## [YYYY-MM-DD] ingest | Topic` (or `query` or `lint`).
