# Roll Call wiki

Roll Call is a local supervised actor runtime for Lean 4.36.0. The reconnect trace runs both in the model and over TCP. The book also follows a message across an [explicit delivery boundary](../book/delivery.md) and a crash through a [supervision tree](../book/supervision.md). If you're learning Lean, start with the [room tutorial](../book/index.md). To follow a message through the implementation, read the [current architecture](../docs/architecture.md).

| Page | Question it answers |
|---|---|
| [Actor identity and supervision](identity.md) | Which peer owns a reply after a restart? |
| [Effects, replay, and proofs](verification.md) | What can one prove about a pure turn, and what must be tested in a live process? |
| [Runtime choices and Lanes](runtime.md) | Which threads run actors, which OTP features carry over, and how does the service bound outstanding work? |
| [Source register](../raw/README.md) | Where are the original inputs and pinned revisions? |
| [Wiki log](log.md) | What has been ingested or revised? |

The [handoff](../NEXT.md) retains the original acceptance criteria. To maintain these pages, see the [wiki conventions](../AGENTS.md).
