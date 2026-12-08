# 06 — Critical Path to Phase 1 Acceptance

**Project Hermes · Sprint 0 · Directive §18-F · December 8, 2026**

## The shortest responsible route

```
S1-01 Bridge source sync ──▶ S1-05a Contract tests ──┐
                                                      ├──▶ S2-01 Acceptance pack ──▶ Saul sign-off (D-03)
S1-02 Reboot-proofing (parallel) ────────────────────┤         ▲
                                                      │         │
Saul: in-app Desktop-mode test (~2 min) ──────────────┴─────────┘
```

**Five steps, one of them Saul's.** Everything else in Sprint 1 (the duplicate-dispatch safeguard, HA investigation, write-backs, hygiene) runs in parallel and is *not* on the critical path — Phase 1 must not be held hostage to work it doesn't depend on.

## Step by step

1. **S1-01 — Bridge source sync (Koda).** The acceptance evidence must describe the system as it exists in source control; today the central component isn't there. Mechanical, no dependencies, starts immediately.
2. **S1-05a — Bridge contract tests (Koda, after S1-01).** Converts the Sprint 0 manual probes into a repeatable gate, so the acceptance pack can cite a green suite instead of one-off checks.
3. **S1-02 — Reboot-proofing (Koda, parallel).** Acceptance of a "read-only window into my ecosystem" rings hollow if a reboot darkens it. Trigger changes are small; the verification (a controlled reboot) is scheduled around Saul, not sprung on him.
4. **Saul — the in-app Desktop-mode test (~2 minutes).** Open Mission Control → Settings → Desktop → bridge URL `https://ltsurulta.taila0f99b.ts.net` + the bridge token → confirm LIVE with the real board; toggle Tailscale off and confirm the app degrades honestly (CACHED/OFFLINE, never fake-live). This is the only step with 0% advancement without Saul (decision D-03), and per his instruction the rest of the path proceeds regardless, with R-04/R-05/R-09 held at IMPLEMENTED BUT UNVERIFIED until he runs it.
5. **S2-01 → sign-off (Koda assembles; Saul accepts).** The pack maps every Phase 1 RTM row to its evidence. Saul's acceptance closes Phase 1 and opens the Phase 2 gate — which remains a separate, explicit decision.

## What is deliberately NOT on the path

- **Bridge security hardening implementation** (needs D-02; design proceeds in S1-04). The current token model is tailnet-only and was accepted for the Phase 0 proof; hardening is a Sprint 1/2 improvement, not an acceptance prerequisite — but the design must exist before Phase 2 adds write controls.
- **Request Detail / Agents data completeness** (S1-10 design, S2-02 build). The architecture's Phase 1 scope is "Requests, Board, Agents, and *basic* Request Detail" — basic detail exists. The hollow-history gap is real (G-F2) and scheduled, but redefining Phase 1 to require it would move the goalposts Saul approved.
- **The HA plugin verdict** — an ecosystem item (R-29), not a Mission Control acceptance criterion.
- **The desktop environment** — Phase 4 by the roadmap Saul approved.

## After Phase 1

Phase 2 (Operational Controls) begins only on Saul's approval, with the S2-04 design package as its input: the bridge already proves one write (dispatch); retry/approval/cancel each need a verified mechanism first — cancellation (R-14) has none yet and is Phase 2's opening discovery problem, not an assumption to build on.
