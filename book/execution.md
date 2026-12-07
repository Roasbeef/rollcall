# Actors, threads, and OTP

In the file scanner, a worker could be waiting on a file while the collector handled a message. In the pipeline, the two worker actors took turns. Both programs used the word “worker.” To predict which parts of your own program can run at the same time, start with the thread that calls the handler.

Suppose 2,000 peers are connected and only two have messages waiting. What occupies memory? What occupies a thread? In Roll Call, each peer has a *cell* holding its state, mailbox, and pending tickets. One dedicated thread owns the scheduler for the whole runtime. An idle peer needs a cell and no individual thread.

## Follow two ready actors

Suppose actor A has messages A1 and A2. Actor B has B1. Both are ready, with A first. Assume no new arrivals.

| Before the turn | Handler that runs | After the turn |
|---|---|---|
| Ready queue `[A, B]` | A handles A1. It still has work. | `[B, A]` |
| Ready queue `[B, A]` | B handles B1. Its mailbox is now empty. | `[A]` |
| Ready queue `[A]` | A handles A2. | `[]` |

The scheduler rotates ready actors after one message. If handling A1 takes 50 milliseconds, B must wait at least that long from the start of A1. A timer becoming due during A1 also waits for the owner. The operating system can interrupt the owner thread to run other threads. When the owner resumes, it continues A1.

## Where OTP fits

OTP stands for Open Telecom Platform, the libraries and design principles used with Erlang. Erlang/OTP supplies a vocabulary for processes that exchange messages and recover from failures. Roll Call adopts local process IDs, private actor state, mailboxes, and one-shot monitors. A supervised crash retires one actor and starts a fresh incarnation under the same role. A watch on the old incarnation receives its retirement. The fresh actor starts with the initial state and an empty mailbox.

The restart policy is a flag on a cell. The current API has no supervisor trees, restart-intensity limits, process links with exit propagation, selective receive, or cross-node messaging. For request/reply, `Turn.ask` puts the sender's PID in a typed message. The sender finishes its turn and handles the answer as another event.

## What counts as a scheduling quantum?

On the Erlang virtual machine (BEAM), a process consumes a budget measured in *reductions*. That accounting gives the VM opportunities to suspend a process and run another, including during a long computation. Roll Call's scheduler counts **one complete message handler** as its turn. It has no reduction counter, saved mid-handler continuation, or mid-handler preemption.

Return to A1 in the table above. If the operating system pauses the owner halfway through A1, the room's next state has yet to commit. When the owner resumes, A1 finishes before B1 can begin. If A1 instead records its progress and sends itself another message, that send creates a place where the owner can run B1 between the two pieces of work.

Within one runtime the mapping is **many actors to one owner thread**. In an M:N actor scheduler, M actors could run across N scheduler threads. Starting four adapter workers adds four dedicated threads for external jobs. All actor turns still commit on the one owner. Starting a second runtime gives it a separate owner and a separate PID scope.

## Choose where code runs

Keep state transitions on the owner when they are short. To keep a heartbeat responsive during filesystem work, emit a job and return from the handler. A service worker can wait for the file and send the result back. For long pure work, you can also store progress and send the actor a message for the next chunk. Each new turn gives other actors an opportunity to run.

**Try it.** Run `lake exe baseline` on Linux. Compare the heartbeat's p99 time for the heavy and chunked handlers. Then run `lake exe demo worker-pool lean-toolchain README.md`. Identify the function that blocks on the filesystem and the function that updates the collector. [Measure scheduling latency](scheduling.md) · [Worker pool](worker-pool.md)
