# Roll Call wiki

Roll Call is a proposed OTP-style actor runtime for Lean 4. Its first milestone is a supervised reconnect race with an executable model and a checked isolation theorem. At initialization, both are design targets.

| Page | Question it answers |
|---|---|
| [Actor identity and supervision](identity.md) | Which peer owns a reply after a restart? |
| [Effects, replay, and proofs](verification.md) | What can one prove about a pure turn, and what must be tested in a live process? |
| [Runtime choices and Lanes](runtime.md) | Why build a separate runtime, and what would justify deeper scheduler work? |
| [Source register](../raw/README.md) | Where are the original inputs and pinned revisions? |
| [Wiki log](log.md) | What has been ingested or revised? |

For implementation, follow the [handoff](../NEXT.md). To maintain these pages, see the [wiki conventions](../AGENTS.md).
