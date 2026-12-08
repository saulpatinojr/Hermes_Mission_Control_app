# 06 — Critical Path to Phase 1 Acceptance

**Project Hermes · December 2026**

## The shortest responsible route

```
S1-01 Bridge source sync ──▶ S1-05a Contract tests ──┐
                                                      ├──▶ S2-01 Acceptance pack ──▶ Owner sign-off (D-03) ✔
S1-02 Startup automation (parallel) ─────────────────┤
                                                      │
Owner: in-app Desktop-mode validation ───────────────┴─────────┘
```

**Five steps, one of them the project owner's.** Everything else in Sprint 1 (the duplicate-dispatch safeguard, the smart-home plugin investigation, write-backs, hygiene) ran in parallel and was *not* on the critical path — Phase 1 was not held hostage to work it doesn't depend on. **Status: complete — Phase 1 is accepted (deliverable 10).**

## Step by step

1. **S1-01 — Bridge source sync (Orchestrator).** The acceptance evidence must describe the system as it exists in source control; initially the central component wasn't there. Mechanical, no dependencies. ✅ Done.
2. **S1-05a — Bridge contract tests (Orchestrator, after S1-01).** Converts manual probes into a repeatable gate, so the acceptance pack can cite a green suite instead of one-off checks. ✅ Done.
3. **S1-02 — Service startup automation (Orchestrator, parallel).** Acceptance of a "read-only window into the ecosystem" rings hollow if a restart darkens it. The change is small; its verification (a controlled restart) is scheduled around the project owner, not sprung on them. ⏸ Deferred by the project owner; carried as an acceptance exception.
4. **Project owner — the in-app Desktop-mode validation.** Open Mission Control → Settings → Desktop → enter the bridge endpoint and the bridge token (in its own field — the app rejects tokens embedded in URLs by design) → confirm LIVE with the real board; then remove connectivity and confirm the app degrades honestly (CACHED/OFFLINE, never fake-live). ✅ The LIVE leg is verified; the offline leg remains an open exception (deliverable 10).
5. **S2-01 → sign-off (Orchestrator assembled; project owner accepted).** The pack maps every Phase 1 RTM row to its evidence. Acceptance closed Phase 1 and lifted the Phase 2 gate — Phase 2 scope decisions remain separate, explicit decisions.

## What was deliberately NOT on the path

- **Bridge security hardening implementation** (needs D-02; design proceeded in S1-04). The current token model is private-network-only and was accepted for the Phase 0 proof; hardening is a Sprint 1/2 improvement, not an acceptance prerequisite — but the design must exist before Phase 2 adds write controls.
- **Request Detail / Agents data completeness** (S1-10 design, S2-02 build). The architecture's Phase 1 scope is "Requests, Board, Agents, and *basic* Request Detail" — basic detail exists. The hollow-history gap is real (G-F2) and scheduled, but redefining Phase 1 to require it would move the approved goalposts.
- **The smart-home plugin verdict** — an ecosystem item (R-29), not a Mission Control acceptance criterion.
- **The second environment** — Phase 4 by the approved roadmap.

## After Phase 1

Phase 2 (Operational Controls) begins on the project owner's approval, with the S2-04 design package as its input: the bridge already proves one write (dispatch); retry/approval/cancel each need a verified mechanism first — cancellation (R-14) has none yet and is Phase 2's opening discovery problem, not an assumption to build on.
