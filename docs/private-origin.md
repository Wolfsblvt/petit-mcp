# Private ChatGPT connection

## Meaning

The private HTTP origin is a single-player MCP server for an operator who controls both the host and a Cloudflare Access application. This is a development deployment contract. The community service will need its own account linking, user isolation and support.

## Start the origin

Install from source with `uv sync --locked`. Configure the following values outside the repository.

| Setting | Meaning |
| --- | --- |
| `PETIT_ACCESS_TEAM` | Cloudflare Access team slug |
| `PETIT_ACCESS_AUDIENCE` | Audience of this origin's Access application |
| `PETIT_ACCESS_EMAIL` | Exact verified email of the one admitted player |
| `PETIT_PUBLIC_URL` | Public HTTPS URL ending in `/mcp` |
| `PETIT_STATE_DIR` | Private directory for the admitted player's journal and observations |
| `PETIT_PORT` | Optional loopback listener port, default 8186 |

Run `uv run --locked petit-private-http`. The process binds IPv4 loopback. Publish it through an Access-protected tunnel with Managed OAuth enabled for the selected client. The edge owns OAuth discovery, client registration, consent and the signed assertion. The origin verifies the signature against the configured team's keys, issuer, audience, expiration and player email on each request. Preserve the advertised resource URL and configure the permitted ChatGPT callback for the application. [Cloudflare Managed OAuth](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/managed-oauth/) · [OpenAI authentication](https://developers.openai.com/apps-sdk/build/auth)

## Verify from the player's client

An anonymous request should receive an OAuth challenge at the public edge. Register the URL as a custom MCP server where your ChatGPT workspace supports it. After consent, ask for a saved planet snapshot and one of your observed crop bids. A personal answer through that connection establishes the client path. Mobile support and in-chat writes need a separate check on the actual device and account. [Connect and test a custom MCP server](https://developers.openai.com/apps-sdk/deploy/connect-chatgpt)

## State and recovery

The single-player journal contains personal observations and player goals. The shop and board files contain the last observations, which can include a published visit code. Keep them private and back up the journal through SQLite's backup API or with all writers stopped. Use a separate data directory for each installation. The dedicated browser profile lives with the player or collector and holds that device's upstream sign-in. A database restore alone cannot restore the first-party sign-in. Reconnect in the official page when the session expires.
