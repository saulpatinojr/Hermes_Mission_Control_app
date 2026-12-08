# 12 — Smart-Home Plugin Tools Investigation (S1-06)

**Project Hermes · Sprint 1 · December 2026**
**Classification: PARTIAL — root-cause mechanism VERIFIED from logs/config/code;
the one remaining unknown is app-side and is exactly what validation V-02 settles.**

Context: the project rule is one sanctioned integration path per external domain. For the smart-home domain, the sanctioned path is the platform's official Hermes plugin; an interim custom REST-based skill is the working fallback. This investigation asked why the official plugin's tools do not appear even though the plugin connects.

## Evidence (all read live from the agent host, December 2026)

1. **The platform adapter works.** The agent log shows the smart-home adapter
   connecting to the platform's cloud endpoint and reconnecting successfully.
   Event ingestion is live (with the noted warning: no domain/entity watch
   filters configured, so state-change events are dropped by design until
   filters are set).
2. **The tools never register.** Every session load logs, repeatedly:
   `hermes_cli.plugin_capabilities: capability_check plugin=<smart-home>
   capability=tools.override decision=deny checked_by=plugin_capability_granted
   evidence=not granted` — including in current sessions.
3. **The plugin is correctly installed and enabled.** Official plugin v2.0.4
   (from the vendor's official plugins repository, pinned commit), present with
   its tools module; the Hermes config lists the plugin under installed
   plugins, known plugin toolsets, and desktop-enabled plugins. Its manifest
   declares four provided tools (list entities, get state, list services,
   call service) and requires a token environment variable, which is set.
4. **No grant exists anywhere in config.** A search of the config for
   capability/grant/permission keys returns nothing — there is no user-facing
   config surface on this build that records a `tools.override` grant.
5. **Registration path.** The plugin's `register(ctx)` calls
   `ctx.register_platform(...)` (works — see #1) and a tools-registration
   call, which is the one the core subjects to the `tools.override` capability
   check. It also early-returns entirely if the running core still ships the
   integration built in; the adapter's live connections show registration is
   not blocked on that branch for the platform half.

## Root cause

The core's plugin-capability gate denies `tools.override` because no grant for
the plugin has ever been recorded (`plugin_capability_granted` → "not
granted"), and this build exposes no config key or CLI surface to record one.
The grant prompt, if it exists, is presented by the desktop app when the
plugin's tools are first exercised — consistent with the general pattern on
this build that several plugin toggles can only be flipped in-app. Until that
grant exists, the plugin's tools cannot register in any session (CLI, gateway,
or app), while the platform adapter — which needs no such capability —
connects fine.

## What only the in-app test can settle (V-02)

Whether the app (a) presents a grant/approve prompt for the plugin's tools,
and (b) after approval, surfaces the four tools.

**The exact V-02 test (30 seconds, in the Hermes desktop app):**
1. Open a new chat in the Hermes desktop app.
2. If any prompt asks to allow/grant the smart-home plugin's tools, approve it.
3. Ask: "List my smart-home lights using your list-entities tool."
4. Report what happens (tool runs / no such tool / a prompt appeared).

If the app shows no prompt and no tool, the residual is a vendor-side
capability gap on this build — the fallback remains the existing custom
connector (read+control, verified), so no capability is lost either way.

## Not done, by gate

No config edits, no grant-state surgery, no plugin reinstall were attempted —
changing permission state is outside this investigation's authorization.
