# Community planning origin

## Meaning

This development server lets two authenticated players maintain separate plans and Planet Card readings in one PostgreSQL database. Each player can save a goal, ask what fits a play session, look up a recipe and check the public monthly reward calendar. Public registration, direct game-account linking, and hosted background refresh are under development. The public project currently offers source code.

## Plan from a shared planet

The authenticated `share_planet_observation` tool accepts one dated observation from a player's local collector. It selects the role, reported source, profile and aggregate Omnidex fields. The service records its provenance as a player-shared reading. Replaying a reading is safe. A later submission can add a missing section at the same timestamp, while conflicting values are reported to the caller.

Ask for `list_planets` to see which readings you have shared. `get_saved_planet` takes the UID and server from that list. When one planet matches, `what_should_i_do_next` uses its most nearly complete Omnidex category alongside the goals that fit your session. `remove_shared_planet` deletes that planet's readings in your workspace. Collection counts do not identify individual discoveries.

## Run a development installation

On Linux, install the source checkout with `uv sync --locked --extra community`. Supply a dedicated PostgreSQL database and a role with permission to create the application's table. Use your secret manager for the database connection string. The service uses the Python MCP SDK's OAuth resource-server support and an independently operated authorization server.

| Environment setting | Expected value |
| --- | --- |
| `PETIT_DATABASE_URL` | Connection string for the community database |
| `PETIT_PUBLIC_URL` | HTTPS resource identifier ending in `/mcp` |
| `PETIT_OAUTH_ISSUER` | Exact issuer of the OAuth user access tokens |
| `PETIT_OAUTH_JWKS` | Fixed HTTPS signing-key endpoint for that issuer |
| `PETIT_PORT` | Optional loopback port, default 8187 |

Start with `uv run --locked --extra community petit-community-http`. It creates its goals table and listens on IPv4 loopback. The resource publishes discovery at `/.well-known/oauth-protected-resource/mcp`. The authorization server supplies client registration, consent, refresh and revocation. Configure the resource for delegated human users. Its access tokens must carry the configured resource as audience, the player's stable subject, the OAuth client ID and a space-separated scope grant in a signed RS256 access JWT. Issuer and subject together identify the workspace.

Reading requires `planet.read`. Adding, replacing or deleting a goal also requires `planet.write`. Personal data is selected from the verified request. Reusing the same goal ID in two workspaces creates independent goals. Catalogue lookups are shared public reference data.

## Exercise two players

Set `PETIT_TEST_DATABASE_URL` to a disposable PostgreSQL database and run `uv run --locked --extra community python -m unittest discover -s tests -p test_community.py`. The test uses a local signing key and two synthetic users, saves a differently named goal under the same ID for each, and compares their answers over Streamable HTTP. It also checks discovery and the read-only grant. Running this exercise establishes the implementation path. A real authorization server, public ingress, client consent, upstream linking, account deletion and recovery require separate qualification before inviting players.
