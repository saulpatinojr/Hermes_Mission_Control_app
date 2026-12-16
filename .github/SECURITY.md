# Security policy

## Reporting a vulnerability

Report privately through GitHub: open this repository's **Security** tab and
choose **Report a vulnerability**. Private vulnerability reporting is enabled
here, and a report made that way is visible only to the maintainers.

Do not open a public issue containing exploit details, credentials, tokens, private endpoints, tenant identifiers, personal data, or customer data. Do not test systems or data you do not own or have explicit authorization to assess.

Include the following in a private report when safe:

- affected version, branch, component, or commit;
- concise impact and preconditions;
- reproduction steps or a minimal proof of concept with sensitive values removed;
- sanitized logs, traces, or screenshots; and
- known mitigation, workaround, or disclosure deadline.

## Scope

Report issues affecting:

- application and library source;
- infrastructure, deployment, build, and configuration;
- CI/CD workflows, actions, release automation, and artifact handling;
- authentication, authorization, tenancy, data handling, and integrations;
- logging, telemetry, error handling, and monitoring; and
- examples, tests, fixtures, generated files, and documentation that can expose secrets or sensitive data.

Known limitations already documented in the repository's risk register do not need to be reported again unless the report identifies a missing control, materially broader impact, or bypass.

## Secret exposure

Treat any secret or sensitive value found in a commit, issue, log, artifact, or documentation as disclosed. Notify maintainers privately, preserve only the minimum evidence needed for investigation, and rotate or revoke the value through the incident process.

## Triage and disclosure

Maintainers will acknowledge and triage reports as soon as practical. Timelines depend on severity, affected versions, maintainer availability, and coordination with users or upstream projects. Keep reports private until maintainers confirm that coordinated disclosure is appropriate.

## Supported versions

Hermes Mission Control is pre-1.0 software under active development. Only the
current `main` branch and the live deployment built from it are supported.
Security fixes are applied to `main` and redeployed; there are no maintained
release branches and no backports.

| Version or branch | Supported |
| --- | --- |
| `main` and the builds made from it | Yes |
| Any earlier commit, tag or TestFlight build | No |

## Maintainer contact and response target

The private report described under **Reporting a vulnerability** is the only
contact channel; no email address is published. The repository is maintained
by its owner, [@saulpatinojr](https://github.com/saulpatinojr), alone, so no
response time is promised. Reports are read and triaged as soon as practical.
