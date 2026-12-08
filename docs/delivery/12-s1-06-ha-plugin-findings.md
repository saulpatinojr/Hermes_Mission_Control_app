# 12 — S1-06 HA Plugin Tools Investigation

**Project Hermes · Sprint 1 · December 8, 2026 · Koda**
**Classification: PARTIAL — root-cause mechanism VERIFIED from logs/config/code;
the one remaining unknown is app-side and is exactly what V-02 settles.**

## Evidence (all read live from the Surface, Dec 8 ~03:15 CT)

1. **The platform adapter works.** `agent.log` shows the Home Assistant adapter
   connecting to Saul's Nabu Casa URL and reconnecting successfully
   (Dec 7 12:13 CT "homeassistant connected"; Dec 8 00:34–00:35 CT reconnects).
   Event ingestion is live (with the noted warning: no `watch_domains` /
   `watch_entities` / `watch_all` filters configured, so state_changed events
   are dropped by design until filters are set).
2. **The tools never register.** Every session load logs, repeatedly:
   `hermes_cli.plugin_capabilities: capability_check plugin=homeassistant
   capability=tools.override decision=deny checked_by=plugin_capability_granted
   evidence=not granted` — latest instances Dec 8 01:52 CT, i.e. current.
3. **The plugin is correctly installed and enabled.** Official plugin v2.0.4
   (NousResearch/hermes-official-plugins, pinned f814c83), `plugins/homeassistant/`
   present with `tools.py`; config.yaml lists `homeassistant` under installed
   plugins, `known_plugin_toolsets` (cli/acp/webhook), and `desktop.enabled`.
   Its `plugin.yaml` declares `provides_tools: ha_list_entities, ha_get_state,
   ha_list_services, ha_call_service` and requires env `HASS_TOKEN`.
4. **No grant exists anywhere in config.** A search of config.yaml for
   capability/grant/permission keys returns nothing — there is no user-facing
   config surface on this build that records a `tools.override` grant.
5. **Registration path.** The plugin's `register(ctx)` calls
   `ctx.register_platform(...)` (works — see #1) and `register_tools(ctx)`,
   which is the call the core subjects to the `tools.override` capability
   check. It also early-returns entirely if the running core still ships HA
   built in; the adapter's live connections show registration is not blocked
   on that branch for the platform half.

## Root cause

The core's plugin-capability gate denies `tools.override` because no grant for
the homeassistant plugin has ever been recorded (`plugin_capability_granted` →
"not granted"), and this build exposes no config key or CLI surface to record
one. The grant prompt, if it exists, is presented by the desktop app when the
plugin's tools are first exercised — consistent with Saul's Dec 7 experience
that several plugin toggles could only be flipped in-app. Until that grant
exists, `ha_*` tools cannot register in any session (CLI, gateway, or app),
while the platform adapter — which needs no such capability — connects fine.

## What only the in-app test can settle (V-02)

Whether the app (a) presents a grant/approve prompt for the homeassistant
plugin's tools, and (b) after approval, surfaces the four `ha_*` tools.

**Saul's exact V-02 test (30 seconds, in the Hermes app):**
1. Open a new chat in the Hermes desktop app.
2. If any prompt asks to allow/grant the Home Assistant plugin's tools, approve it.
3. Ask: "List my Home Assistant lights using your ha_list_entities tool."
4. Report what happens (tool runs / no such tool / a prompt appeared).

If the app shows no prompt and no tool, the residual is a Nous-side capability
gap on this build — the fallback remains the existing custom HA connector
(read+control, verified), so no capability is lost either way.

## Not done, by gate

No config edits, no grant-state surgery, no plugin reinstall were attempted —
changing permission state is outside this run's authorization.
