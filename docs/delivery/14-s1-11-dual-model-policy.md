# 14 — Dual-Model Reliability Policy for Local Inference (S1-11)

**Project Hermes · Sprint 1 · Backlog S1-11 · Requirements R-21, R-26**
**Date:** December 2026 · **Status:** POLICY WRITTEN — the routing and context budgets below are effective as operating policy for orchestrator-issued work; profile-config enforcement is noted per item (no config changes were made by this document alone).

Hermes runs two locally served models on one host, sharing a single unified-memory pool. This policy exists because the two models have materially different served context budgets, and treating them as interchangeable caused real failures (below).

## 1. Verified served state (read live from both servers' `/v1/models`)

| Server | Model | Served context (`n_ctx`) | Train context | Size on disk | Quant |
|---|---|---|---|---|---|
| Local endpoint A | Qwen4-35B-A3B | **131,072** | 1,048,576 | 36.1 GB | Q4_K_M |
| Local endpoint B | Qwen3-Next-80B-A3B-Instruct | **65,536** | 262,144 | 48.4 GB | Q4_K_M |

Both servers answered healthy at check time. These served values — not the train contexts and not any agent-framework assumption — are the budgets this policy is built on.

## 2. The failure evidence this policy answers

1. **Server failure under co-load:** one model server failed with a GPU memory error during a ~47k-token prompt while both servers were co-resident; it was restarted via its own startup task. Both models share one unified-memory pool; there is no isolation between them.
2. **Context-window exhaustion on the smaller-context model:** Architect Team analysis subtasks running on the 65k-context model failed with context-window exhaustion ("conversation has grown too long" / "request no longer fits") in long, tool-heavy sessions — the framework's session bookkeeping expects more room than the served 65,536 tokens provide. This is the mechanical cause of the stalled RCA subtasks (backlog S1-03).
3. **Co-load restart cost:** with both servers resident, restarting one stretched to ~5 minutes vs ~55 seconds solo.

## 3. Policy

### 3.1 Routing (which work goes to which server)

- **Large-context model (131k served) — default workhorse.** Quick tasks, short-to-medium sessions, content-team drafting, diagnostics, and **any long-running or tool-heavy session** (its context budget is 2× the other model's). When in doubt, route here.
- **Larger model (65k served) — deep single-shot work.** Design, review, and analysis tasks that fit in a bounded prompt: architecture review, code review of a contained diff, one-document analysis. **Not** for open-ended multi-turn agent sessions, decomposition chains, or investigations that accumulate tool output — that is exactly the failure class in §2.2.
- **Fresh-session pattern for long work on either server:** decompose into bounded subtasks with file-based handoffs (write intermediate state to a file, start a fresh session per subtask) instead of one ever-growing conversation. Stalled investigations resume this way.

### 3.2 Context budgets (hard operating limits)

- Treat **80% of served context** as the working ceiling: ~104k tokens on the large-context model, ~52k tokens on the larger model. Sessions approaching the ceiling must checkpoint to a file and restart fresh rather than push to the limit and fail mid-task.
- A single prompt/completion exchange should stay under ~40k tokens on the large-context model (the §2.1 failure occurred at ~47k under co-load) unless the other server is idle.

### 3.3 Staggered starts and co-load discipline

- Start the large-context server first, verify it answers on `/v1/models`, then start the second server. Never cold-start both simultaneously.
- Restart one server at a time; expect ~5-minute restart-to-ready under co-load (vs ~55s solo) and plan verification windows accordingly.
- If a GPU-memory-class error occurs on either server, restart only the affected server via its own startup task and re-verify by on-host HTTP before resuming work.

## 4. Enforcement status

- **Effective now (operating policy):** §3.1–3.3 govern all orchestrator-issued Architect Team and content-team briefs from this date. Briefs must name their target server and session pattern.
- **Not yet enforced in config:** no Hermes profile configs were changed by this deliverable. If Hermes exposes a per-profile context-budget or model-routing setting, wiring these budgets into it is a follow-up change requiring its own verification (and, for any permission-adjacent setting, the project owner's approval). Marked IMPLEMENTED BUT UNVERIFIED for config enforcement.
- **Acceptance remainder:** "a dual-team workload runs without GPU-memory-class errors" — to be evidenced by workload log review across the rest of Sprint 1; restart-to-ready timings under co-load vs solo are recorded in §2.3.

## 5. Verification evidence for this document

- Live `/v1/models` responses from both local servers (served `n_ctx` values quoted in §1).
- Backlog evidence on S1-03 and S1-11 documenting the context-overflow failures.
- Full stack check in the same session: both model endpoints healthy, bridge health ok, dashboard and visual office answering.
