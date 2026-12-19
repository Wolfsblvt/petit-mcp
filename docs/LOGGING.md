# Logging and operational evidence

## Meaning

The hosted community resource server needs operational evidence to diagnose interrupted access, database failures and sensitive workspace operations. This document describes the community origin's structured application events and the remaining operating requirements before public admission. The private collector and native journal have their own local diagnostic surfaces.

## Event families

The community origin emits JSON lines to stderr through `petit_mcp.community.events`.

| Event | Evidence |
| --- | --- |
| `http.authorization` | HTTP 401 or 403 returned by the origin |
| `workspace.authorization` | Tool access denied for missing read or write grants |
| `oauth.signing_keys` | Signing key service unavailable during token verification |
| `database.prepared` | Successful startup database preparation |
| `database.operation` | PostgreSQL operation failed, with exception class |
| `workspace.export` | Authenticated workspace export completed |
| `workspace.clear` | Clear completed, was denied for a workspace mismatch, or was rejected because the reviewed data changed |
| `http.capacity`, `http.service` | HTTP 429 or 503 responses, if the origin returns them |

The last two families observe response status. Capacity enforcement and availability depend on the deployed service and ingress. The identity provider owns sign-in, challenge and credential lifecycle events. A workspace clear removes the reviewed player data and is distinct from account deletion.

## Identifiers and content

Events carry UTC timestamps, severity, service, event name and outcome. HTTP requests receive an origin-generated correlation ID, independent of client-supplied headers. Where an operation has verified a player workspace, the event uses its existing issuer-and-subject SHA-256 identifier. It is pseudonymous personal data and requires protected access. Unauthenticated requests have no workspace identity. Raw network addresses and user agents belong to the trusted ingress boundary. The loopback origin disables proxy headers and URL access logs.

Structured events omit raw subjects, email addresses, bearer tokens, cookies, credentials, URLs, headers, request bodies, player notes, images, visit codes, reviewed revisions and exception messages. The event stream is operational evidence. Framework and ingress diagnostics are separate streams whose fields, traceback behavior and access controls still require qualification before public use.

## Storage and public admission

The source emits each selected event without sampling. It does not transmit telemetry to an external vendor. The current source does not configure retained storage, rotation, compression, archive export, alerts or user-visible security activity. The intended retention is 90 days for operational and diagnostic events and 12 months for security events, subject to the actual deployment and public disclosure. No elevated payload capture is enabled.

Before public admission, Wolf Ops must establish protected operator access, deployment-version correlation, retention and deletion behavior, ingress network evidence, recovery and export readback, and actionable alerting for sustained authentication and database failures. Account lifecycle, curated security history and identity-provider event coverage remain part of the public service work. Application events are not a durable account audit ledger. The public privacy notice must describe the actual collection, purposes, recipients, retention and account-deletion consequences before accepting public player data.
