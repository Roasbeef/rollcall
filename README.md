# Roll Call

Roll Call is a proposed OTP-style actor runtime for Lean 4. A protocol author writes a pure transition function. The same function handles messages from live peers, runs under a deterministic simulator, and appears in Lean theorems.

The first example is a reconnect race. A peer starts validation, dies, and restarts under its old name. When validation finally completes, its reply still belongs to the dead peer. The replacement must keep its state, mailbox, and pending effects.

This repository starts with the design. The next milestone is an executable reference semantics and a proof of stale-reply isolation.

- [Runtime design](docs/design.md) covers identity, effects, scheduling, and the proof boundary.
- [Implementation handoff](NEXT.md) gives the build order, acceptance trace, and live test.
- [Project wiki](wiki/index.md) collects design rationale, evidence, and open questions for future sessions.
