\# Hermes Mission Control

\## Universal Architecture Specification

**Version:** 0.3 

**Status:** Proposed, pending technical validation 

**Repository:** saulpatinojr/hermes-mission-control 

**Development:** Replit + GitHub 

**Primary platform:** iOS 

**Owner:** Saul Patino

\---

\## 1. Executive Summary

Hermes Mission Control is a universal mobile companion application

designed to provide operational visibility and control over Hermes

AI agent environments.

The application must support multiple deployment models:

1. Official Hermes Desktop
2. Official Hermes Cloud
3. Self-hosted Hermes installations

The application must not depend on a specific operating system,

hosting platform, or network architecture.

The primary objective is to eliminate invisible agent work by

providing a centralized interface for monitoring, reviewing,

and managing requests.

\---

\## 2. Product Objectives

Mission Control must allow users to:

\- Monitor agent activity.

\- View requests across all statuses.

\- Create new requests.

\- Review execution history.

\- Inspect generated outputs.

\- Comment on requests.

\- Reassign work.

\- Block and unblock requests.

\- Approve or reject outputs when supported.

\- Safely cancel active executions when supported.

\- Receive operational notifications.

\- Monitor gateway and environment health.

\- Manage multiple Hermes environments.

\### Non-Goals

The initial release will not:

\- Replace the Hermes orchestration engine.

\- Implement a new agent execution engine.

\- Publish content automatically.

\- Require a centralized cloud backend.

\- Require public exposure of local services.

\- Aggregate data across environments in v1.

\---

\## 3. Architecture Principles

\### 3.1 Deployment Independence

Mission Control must operate independently of where Hermes runs.

\### 3.2 Standardized Integration

All deployment adapters must implement common Mission Control

contracts.

\### 3.3 Capability Awareness

The application must discover supported operations.

Unsupported functionality must be disabled or hidden.

\### 3.4 Security by Default

Authentication, authorization, encryption, and secure credential

storage are mandatory.

\### 3.5 Operational Transparency

The application must distinguish between:

\- Live data

\- Cached data

\- Offline environments

\- Unavailable services

\- Failed operations

\- Unsupported operations

\### 3.6 Human Oversight

Users must retain control over consequential agent operations.

Execution cancellation, task completion, and output approval

must be treated as distinct actions.

\---

\## 4. Universal Architecture

\### 4.1 Logical Components

The architecture consists of five logical layers.

\#### Layer 1: Mobile Application

Responsibilities:

\- Requests interface

\- Kanban board

\- Agent monitoring

\- Request details

\- Output review

\- Environment management

\- Notifications

\- Pixel Office visualization

\#### Layer 2: Connection Management

Responsibilities:

\- Environment profiles

\- Authentication

\- Credential management

\- Connection health

\- Capability discovery

\- Adapter selection

\- Error normalization

This is a logical component and does not necessarily require

a separate backend service.

\#### Layer 3: Deployment Adapters

Initial adapters:

\- HermesDesktopAdapter

\- HermesCloudAdapter

\- HermesSelfHostedAdapter

Each adapter translates standardized Mission Control operations

into supported Hermes operations.

\#### Layer 4: Integration Services

Possible integrations:

\- Hermes Kanban API

\- Hermes gateway

\- Hermes CLI

\- Hermes Cloud API

\- HCW Content Forge API

All interfaces must be verified before implementation.

\#### Layer 5: Hermes Runtime

Responsible for:

\- Agent execution

\- Task orchestration

\- Dispatcher operations

\- Execution state

\- Task persistence

\- Generated outputs

Mission Control must not duplicate runtime responsibilities.

\---

\## 5. Deployment Models

\### 5.1 Official Hermes Desktop

Initial reference environment:

\- Windows

\- Official Hermes desktop application

\- Existing operational Hermes installation

Proposed connection:

iPhone

 -> Secure private connection

 -> Local bridge

 -> Supported Hermes interface

Technical discovery must verify whether the official desktop

application exposes supported integration interfaces.

The bridge must not rely on undocumented internal APIs

without an explicit architectural decision.

\### 5.2 Official Hermes Cloud

Proposed connection:

iPhone

 -> Authenticated HTTPS

 -> Official Hermes Cloud API

Technical discovery must verify:

\- API availability

\- Authentication methods

\- Supported operations

\- Account permissions

\- Rate limits

\- Event subscriptions

\- API versioning

Do not assume that official cloud hosting guarantees public

API availability.

\### 5.3 Self-Hosted Hermes

Potential connection methods:

\- Tailscale

\- Private VPN

\- Authenticated HTTPS

\- Local bridge

The selected connection method depends on the supported

integration interfaces and deployment configuration.

Public inbound ports must not be required by default.

\---

\## 6. Deployment Compatibility Matrix

Legend:

\- Target: Intended support

\- Verify: Technical validation required

\- Optional: Deployment-dependent

\- N/A: Not inherently applicable

| Capability | Desktop | Cloud | Self-Hosted |

|---|---|---|---|

| Product support | Target | Target | Target |

| Official API | Verify | Verify | Verify |

| Local bridge | Proposed | N/A | Optional |

| Direct HTTPS | Verify | Verify | Verify |

| Tailscale | Optional | N/A | Optional |

| Authentication | Verify | Verify | Verify |

| List requests | Verify | Verify | Verify |

| Create requests | Verify | Verify | Verify |

| Agent status | Verify | Verify | Verify |

| Execution history | Verify | Verify | Verify |

| Task reassignment | Verify | Verify | Verify |

| Execution cancellation | Verify | Verify | Verify |

| Generated outputs | Verify | Verify | Verify |

| Real-time events | Verify | Verify | Verify |

| Notifications | Proposed | Proposed | Proposed |

The matrix must be updated after technical discovery.

\---

\## 7. Universal API Contract

The following contracts are proposed Mission Control interfaces,

not verified Hermes API definitions.

\### 7.1 Core Adapter

\```typescript

interface HermesAdapter {

 connect(): Promise<void>;

 disconnect(): Promise<void>;

 getEnvironment(): Promise<HermesEnvironment>;

 getCapabilities(): Promise<HermesCapabilities>;

 getHealth(): Promise<HermesHealth>;

 listRequests(): Promise<HermesRequest[]>;

 getRequest(id: string): Promise<HermesRequest>;

 listAgents(): Promise<HermesAgent[]>;

 listRuns(requestId: string): Promise<HermesRun[]>;

 listOutputs(): Promise<HermesOutput[]>;

}

\```

\### 7.2 Capability Contract

\```typescript

interface HermesCapabilities {

 requests: {

  read: boolean;

  create: boolean;

  comment: boolean;

  reassign: boolean;

  block: boolean;

  complete: boolean;

 };

 agents: {

  list: boolean;

  status: boolean;

  activity: boolean;

 };

 execution: {

  history: boolean;

  cancel: boolean;

  events: boolean;

 };

 outputs: {

  list: boolean;

  preview: boolean;

  approve: boolean;

 };

}

\```

\### 7.3 Execution Control

\```typescript

interface HermesExecutionControl {

 cancelRun(

  runId: string,

  reason?: string

 ): Promise<HermesCommandResult>;

}

\```

Execution cancellation must not be implemented as a simple

task-status update unless the platform explicitly defines

that behavior.

\---

\## 8. Application Screens

\### Requests

\- Request listing

\- Status filtering

\- Agent filtering

\- Search

\- Request creation

\- Request details

\### Board

\- Kanban columns

\- Agent assignments

\- Running tasks grouped by agent

\- Blocked request indicators

\### Request Detail

\- Request description

\- Comments

\- Agent assignment

\- Execution history

\- Attachments

\- Related outputs

\- Supported operational controls

\### Agents

\- Agent identity

\- Role

\- Availability

\- Current assignment

\- Recent activity

\### Outputs

\- Generated drafts

\- Producing agent

\- Related request

\- Draft status

\- Content preview

\### Office

Pixel Office visualization representing agent activity.

This screen is deferred until core functionality is stable.

\---

\## 9. Authentication and Security

\### Requirements

\- Secure credential storage

\- Encrypted communication

\- Least-privilege access

\- Token rotation

\- Credential revocation

\- Command authorization

\- Input validation

\- Audit logging

\- Protection against duplicate commands

Hermes service credentials must remain on the appropriate

trusted host or within the supported authentication system.

The mobile application must not embed privileged shared secrets.

\### Local Connectivity

Tailscale is a supported architectural option.

It must not become a universal requirement.

\### Cloud Connectivity

Prefer supported official authentication mechanisms.

Do not invent authentication endpoints or OAuth capabilities.

\### Development Security

\- Never commit secrets.

\- Never store production credentials in source files.

\- Use environment-specific configuration.

\- Enable secret scanning.

\- Avoid logging sensitive task content.

\---

\## 10. Multiple Environment Support

Mission Control must support saved connection profiles.

\```typescript

interface HermesConnectionProfile {

 id: string;

 displayName: string;

 deploymentType:

  | "desktop"

  | "cloud"

  | "self-hosted";

 endpoint?: string;

 authenticationType:

  | "oauth"

  | "device-token"

  | "api-token";

 enabled: boolean;

}

\```

Authentication types remain subject to verification.

\### Initial Release

One active environment at a time.

\### Future Release

Aggregated monitoring across multiple environments.

\---

\## 11. Operational Health

The application must distinguish:

\- Host offline

\- Bridge unavailable

\- Gateway stopped

\- API unavailable

\- Authentication expired

\- Permission denied

\- Agent idle

\- Agent running

\- Agent blocked

\- Execution failed

\- Request completed

Cached data must include a last-synchronized timestamp.

Failed commands must never appear successful.

\---

\## 12. Notifications

Potential notification events:

\- Request blocked

\- Request completed

\- Approval required

\- Execution failed

\- Environment unavailable

Notification implementation depends on:

\- Deployment capabilities

\- Event availability

\- Mobile platform

\- Background execution limitations

\- Push delivery infrastructure

A secure notification architecture must be selected before

implementation.

\---

\## 13. Proposed Repository Structure

hermes-mission-control/

\- app/

 \- src/

  \- screens/

  \- components/

  \- services/

  \- adapters/

  \- hooks/

  \- state/

 \- tests/

\- bridge/

 \- src/

  \- api/

  \- auth/

  \- connectors/

  \- orchestration/

  \- monitoring/

 \- tests/

\- shared/

 \- contracts/

 \- types/

 \- errors/

\- docs/

 \- hermes-universal-architecture.md

 \- hermes-technical-discovery.md

 \- api-compatibility.md

 \- security-model.md

 \- decisions/

\- .github/

 \- workflows/

\- README.md

The bridge must be independently deployable.

\---

\## 14. Implementation Roadmap

\### Phase -1: Technical Discovery

Validate existing Hermes interfaces and deployment models.

\### Phase 0: Connectivity Proof

Demonstrate secure communication with one supported

Hermes deployment.

\### Phase 1: Read-Only Application

Implement Requests, Board, Agents, and basic Request Detail.

\### Phase 2: Operational Controls

Implement verified write operations.

\### Phase 3: Outputs and Notifications

Integrate supported output sources and notifications.

\### Phase 4: Multiple Environments

Implement environment profiles and switching.

\### Phase 5: Native Evaluation

Evaluate PWA continuation versus Expo/React Native.

\### Phase 6: Pixel Office

Implement visual agent activity representation.

\---

\## 15. Architecture Decision Register

| Decision | Recommendation | Status |

|---|---|---|

| Mobile platform | Evaluate PWA first | Proposed |

| Language | TypeScript | Proposed |

| Repository | GitHub monorepo | Planned |

| Development | Replit | Planned |

| Desktop integration | Supported API or bridge | Unverified |

| Cloud integration | Official API if available | Unverified |

| Self-hosted integration | Private connector | Unverified |

| Networking | Deployment-specific | Proposed |

| Authentication | Adapter-specific | Proposed |

| HCW | Optional extension | Proposed |

| Publishing | Disabled | Required |

\---

\## 16. Implementation Guardrails

AI development agents must:

1. Verify APIs before implementation.
2. Never invent endpoints.
3. Never fabricate successful integration results.
4. Use mock data only when clearly labeled.
5. Implement one approved phase at a time.
6. Document architectural decisions.
7. Validate acceptance criteria.
8. Protect credentials and private data.
9. Report unsupported functionality.
10. Avoid modifying existing Hermes services without approval.

\---

\## 17. Initial Acceptance Criteria

The architecture is ready for implementation when:

\- At least one deployment integration is verified.

\- Authentication requirements are documented.

\- Core data contracts are defined.

\- Connectivity is demonstrated.

\- Unsupported capabilities are identified.

\- Security requirements are reviewed.

\- Phase 0 implementation is approved.

\---

\## 18. Related Documents

\- hermes-technical-discovery.md

\- api-compatibility.md

\- security-model.md

**Document status:** Architecture proposal awaiting technical discovery.