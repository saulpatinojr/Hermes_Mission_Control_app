# 22 — Agent Map Reconciliation

**Project Hermes · December 30, 2026**

This document scopes the agent map / navigation pass — the second of the
three passes the project owner ordered on December 28, 2026 (bug fix first,
then agent map, then usefulness). The bug fix (PR #91, live updates on a
quiet board) merged to main as `d7318c6` on December 30, 2026. This pass is
next.

## What the agent map is today

- The native app's shell (`ios/MissionControl/Views/RootView.swift`) has
  five destinations: Work board, Office, Documents, Updates, Settings — a
  tab bar on compact widths, a sidebar on regular widths. There is no
  separate Agents destination; agents live in the Office.
- The **Office** (Living Office, Phase 6) is the agent map: it groups the
  agent roster into team desk areas, shows task states and a short pulse
  from the loaded board, and opens an agent detail sheet
  (`LivingOfficeAgentDetailSheet.swift`). Bridge agents the roster does not
  know are kept in a separate group. Demo agents are labelled as sample
  data.
- The roster itself is hardcoded in
  `ios/MissionControl/Models/AgentRoster.swift` (`AgentRoster.profiles`,
  17 profiles: callsign, team, source role, pixel look). At runtime the
  profiles are merged with live bridge data (`/api/agents` plus the P-07
  activity states — working / blocked / idle, recent task, idle-since)
  into roster cards. Bridge assignee names are resolved to profiles by
  canonicalisation and alias tables (`legacyAliases`, `sourceAliases`).
- Agent pictures live in `ios/MissionControl/AgentPictures/` as
  `agent-<callsign>.png` (17 pictures plus a fallback) and are also used
  by the notification service extension.
- The web app has its own Agents screen in Desktop mode, backed by
  `/api/agents` (backlog S2-02); it does not use the native roster.

## The problem: the map shows a fleet that no longer exists

The in-app roster predates the fleet rename of December 26, 2026, in which
the Hermes profiles were renamed and the teams were settled. The live
fleet is 13 **Avengers** (the architecture seats) and 4 **X-Men** (the
HCW content seats), with an 18th profile (Captain Marvel, knowledge
architect) in adoption. The app still carries the pre-rename map:

- Its 13 "X-Men" profiles hold the architecture roles under retired
  callsigns, and its 4 "Avengers" profiles hold the HCW roles under
  callsigns that now belong to other seats.
- Team labels are therefore swapped relative to the live fleet.
- 10 of the 17 live agents have no roster profile and no picture at all.
- 7 live agents share a callsign with an app profile that holds a
  *different* role, so live bridge activity for those agents lands on the
  wrong card, with the wrong team and the wrong picture.
- 10 app profiles (and their pictures) belong to callsigns no live agent
  uses.

### Architecture seats (live team: Avengers)

| Seat (role) | App profile today | Live agent |
|---|---|---|
| Orchestrator | xavier ("X-Men") | cap |
| Azure architect | storm | thor |
| AWS architect | colossus | doctorstrange |
| GCP architect | sage | vision |
| GCP designer | dazzler | wanda |
| Terraform engineer | magneto | panther |
| Docker engineer | nightcrawler | antman |
| GitHub engineer | rogue | spidey ⚠ |
| Python engineer | forge | ironman |
| TypeScript engineer | beast ⚠ | hulk |
| PR reviewer | cyclops ⚠ | hawkeye |
| FinOps practitioner | bishop | fury ⚠ |
| Security engineer | psylocke | widow |

### HCW seats (live team: X-Men)

| Seat (role) | App profile today | Live agent |
|---|---|---|
| Strategist | cap ⚠ ("Avengers") | xavier ⚠ |
| Writer | loki | beast ⚠ |
| Editor | fury ⚠ | cyclops ⚠ |
| Social | spidey ⚠ | dazzler ⚠ |

⚠ marks a callsign collision: the same callsign exists on both sides of
the table with different roles (cap, spidey, fury, xavier, beast, cyclops,
dazzler). These are the dangerous rows — a callsign-only match binds live
activity to the wrong seat silently.

## What the pass changes

1. **Roster reconciliation.** Rewrite `AgentRoster.profiles` to the live
   fleet: 13 Avengers and 4 X-Men with their current callsigns, teams,
   and source roles; Captain Marvel added when her profile goes live.
   No bridge or wire-format change is needed — the bridge already reports
   the live agents; only the app's map of them is stale.
2. **Alias safety.** Extend `legacyAliases` so historical runs and events
   recorded under retired callsigns (storm, colossus, sage, magneto,
   nightcrawler, rogue, forge, bishop, psylocke, loki) still resolve to
   the seat that did the work. The seven collision callsigns must be
   resolved deliberately — matched to the live profile, with the retired
   meaning reachable only through history — and covered by tests so a
   collision cannot silently rebind.
3. **Pictures.** Author pixel looks and `agent-<callsign>.png` files for
   the ten live agents that have none (thor, doctorstrange, vision,
   wanda, panther, antman, ironman, hulk, hawkeye, widow), plus Captain
   Marvel on adoption. Decide the disposition of the ten retired-callsign
   pictures (keep for alias history or remove) as part of the same
   change; the fallback picture stays either way.
4. **Navigation.** No shell change is assumed. The Office remains the
   map, and the pass verifies that the desk grouping, the agent detail
   sheet, and the notification tap-through all resolve the reconciled
   roster. Whether a dedicated Agents destination is also warranted
   (the web app has one; the native app folds agents into the Office) is
   a decision point inside the pass, not a presumption — the reconciled
   roster lands first either way.
5. **Verification.** Roster and merge tests updated alongside the change
   (the existing `AgentRoster` test coverage is the base), full iOS CI
   green on the landing head, and the on-device check rides the next
   TestFlight build (`ios-v0.1.0-3`).

## First deliverable and sequence

This inventory is the first deliverable. The next step is a single code
change — roster profiles, alias table, and pictures, with tests — opened
as its own pull request. Nothing in this pass touches the bridge, the
event spine, or the board.
