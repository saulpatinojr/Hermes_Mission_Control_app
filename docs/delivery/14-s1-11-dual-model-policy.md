# 14 — S1-11: Dual-Model Reliability Policy for the Surface

**Project Hermes · Sprint 1 · Backlog S1-11 (issue #26) · Requirements R-21, R-26**
**Date:** December 8, 2026 · **Owner:** Koda · **Status:** POLICY WRITTEN — routing + context budgets below are effective as operating policy for Koda-issued work; profile-config enforcement is noted per item (no config changes were made by this document alone).

## 1. Verified served state (fresh, Dec 8, 2026 ~04:10 CT, on-machine `/v1/models`)

| Server | Model | Served context (`n_ctx`) | Train context | Size on disk | Quant |
|---|---|---|---|---|---|
| :8080 | `qwen4-35b-a3b` (Qwen4-35B-A3B) | **131,072** | 1,048,576 | 36.1 GB | Q4_K_M |
| :8081 | `qwen3-next-80b` (Qwen3-Next-80B-A3B-Instruct) | **65,536** | 262,144 | 48.4 GB | Q4_K_M |

Both servers answered 200 at check time. These served values — not the train contexts and not any Hermes-side assumption — are the budgets this policy is built on.

## 2. The failure evidence this policy answers

1. **Dec 8, :8080 crash:** CUDA illegal memory access during a ~47k-token prompt; server restarted via `KodaLlamaServer`. (Known incident, PLAN.md.)
2. **Dec 8, RCA worker failures (S1-03):** Architect Team subtasks on the 80B failed with "This conversation has grown too long for qwen3-next-80b to read" (`t_0fc465be`, gave up after 2 failures) and "The request no longer fits the model's context window" (`t_e65402d3`, recovered once). Both cards are BLOCKED at policy-writing time; the RCA writeup card remains todo. The 80B's served context is 65,536 tokens — long multi-step sessions with tool output exhaust it well before Hermes' session bookkeeping expects.
3. **Co-load restart cost:** with both servers resident, an 80B-adjacent 35B restart stretched to ~5 minutes vs ~55 seconds solo (gap G-O3). Both models share one unified-memory pool (RTX Spark N1X); there is no isolation between them.
4. **AC-power precedent:** full GPU offload hangs on battery; production inference requires AC power (established Dec 6).

## 3. Policy

### 3.1 Routing (which work goes to which server)

- **:8080 / 35B (131k served context) — default workhorse.** Quick tasks, short-to-medium sessions, content-team drafting, IT-support diagnostics, and **any long-running or tool-heavy session** (its context budget is 2× the 80B's). When in doubt, route here.
- **:8081 / 80B (65k served context) — deep single-shot work.** Design, review, and analysis tasks that fit in a bounded prompt: architecture review, code review of a contained diff, one-document analysis. **Not** for open-ended multi-turn agent sessions, kanban decomposition chains, or RCA-style investigations that accumulate tool output — that is exactly the failure class in §2.2.
- **Fresh-session pattern for long work on either server:** decompose into bounded subtasks with file-based handoffs (write intermediate state to a file, start a fresh session per subtask) instead of one ever-growing conversation. The S1-03 RCA is to be re-issued this way when it resumes.

### 3.2 Context budgets (hard operating limits)

- Treat **80% of served context** as the working ceiling: ~104k tokens on :8080, ~52k tokens on :8081. Sessions approaching the ceiling must checkpoint to a file and restart fresh rather than push to the limit and fail mid-task.
- A single prompt/completion exchange should stay under ~40k tokens on :8080 (the Dec 8 crash occurred at ~47k under co-load) unless the other server is idle.

### 3.3 Staggered starts and co-load discipline

- Start :8080 first, verify 200 on `/v1/models`, then start :8081. Never cold-start both simultaneously.
- Restart one server at a time; expect ~5-minute restart-to-ready under co-load (vs ~55s solo) and plan verification windows accordingly.
- If a CUDA-class error occurs on either server, restart only the affected server via its own scheduled task (`KodaLlamaServer` / `KodaLlama80B`) and re-verify by on-machine HTTP before resuming work.

### 3.4 Power

- Production inference on AC power only. If the Surface is on battery, defer heavy runs; the battery full-offload hang is a known failure, not a defect to debug again.

## 4. Enforcement status

- **Effective now (operating policy):** §3.1–3.4 govern all Koda-issued Architect Team and content-team briefs from this date. Briefs must name their target server and session pattern.
- **Not yet enforced in config:** no Hermes profile configs were changed by this deliverable. If Hermes exposes a per-profile context-budget or model-routing setting, wiring these budgets into it is a follow-up change requiring its own verification (and, for any permission-adjacent setting, Saul's approval). Marked IMPLEMENTED BUT UNVERIFIED for config enforcement.
- **Acceptance remainder (issue #26):** "a dual-team workload runs without CUDA-class errors" — to be evidenced by workload log review across the rest of Sprint 1; restart-to-ready timings under co-load vs solo are recorded in §2.3 from the Dec 8 incident.

## 5. Verification evidence for this document

- Live `/v1/models` from both servers, Dec 8, 2026 ~04:10 CT (served `n_ctx` values quoted in §1).
- Issue #26 comment (Dec 8, 2026 08:19 UTC) and issue #15 evidence comments documenting the context-overflow failures.
- Full stack check same run: :8080 200, :8081 200, bridge `/api/health` ok (done 14 / todo 2 / blocked 2), dashboard 200, Pixel Office 200.
