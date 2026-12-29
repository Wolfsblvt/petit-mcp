# A public Petit Planet companion on the phone

## Meaning

Build an open-source iOS companion that ordinary players can install from the App Store and use with their own planet. The app contains the source integrations, account/session handling, history, game operations, MCP server, agent loop and native interface. Apple’s on-device model is the default chat engine. Players may deliberately choose Apple Private Cloud Compute, OpenAI or Claude without moving the companion’s runtime to a developer-operated backend.

The app is **Dear Little Planet**, with **Dear Planet** on the Home Screen. Earlier development builds say Planet Journal. See [Identity and voice](BRANDING.md).

This is the selected product and engineering direction from Wolf’s 12 December 2026 correction, documented by Nyxara. The SwiftUI app already plans visits, compares dated readings and harvest bids, and sets aside ingredients and gifts before pricing a sale. Its local MCP tools run on the device. Direct sign-in and model conversations still need verification on a physical phone. App Store distribution remains in development. [Architecture](ARCHITECTURE.md) describes the current Swift and Python implementations.

> “I want an app, running solely on the phone. One that is public, that we can submit to the app store, and people use.”

## The complete product

A player installs the app, connects their own game account through an understandable phone flow, and gets useful personal information immediately. They can browse their planet and markets, plan an evening of play, maintain goals and ask a capable assistant to use the same operations. The player supplies no server, desktop collector, developer environment or app-specific hosting account.

The app is valuable outside chat. Its overview, collection views, market comparisons, recipe details, Neighbor plans, observations and reminders remain accessible when a model is unavailable. Cards and illustrations make actual game information readable. A conversation can open a relevant detail view or update a plan; the detail view can become context for a conversation.

The full destination includes the existing MCP’s useful operation families and further obtainable personal data. A first native delivery sequences that work; it does not replace the destination with a catalogue browser, a chat demonstration or a small permanent subset of tools.

“Running on the phone” describes where application logic and private state live. Live account and market information still requires HTTPS requests to the original sources. Optional cloud inference sends selected context to the chosen model provider. Neither requires our own application server.

## Remembering a planet

Planet Journal has dated offline pages with both voices, screenshot import, draft recovery, visible-text picture search and printable keepsakes. A player can link memories to places and choose a landmark for the journal widget. Personal and planet journals have separate histories. The [player guide](planet-journal/README.md#keep-a-page) covers the current workflows. The requirements below carry the rest of the [journal vision](VISION.md#a-planet-worth-remembering).

The player can start a page offline before choosing an account. Show which personal or planet journal receives it. Support text, pictures or both, including a share from Photos and a save from a chat message. Let the player date a memory approximately, record why it mattered and link it to a place, project, visit or discovery. Keep capture time, event time and the time of writing distinct. A draft survives interruption. A successful save opens the actual page and offers Edit and Undo. Retrying a dropped save must not duplicate it.

Offer **All**, **Me** and **Agent** in the timeline, gallery, search, place pages and recaps. Group related contributions without turning an agent’s interpretation into a player quote. Start with **Write along** on for pictures sent to Sprout. Let each journal turn it off and keep **Just look this time** beside Send. Show the saved page with Undo. An ordinary bag scan or price question stays transient. Keep a separate control for excluding a page from recall.

Use the same local operations from the app, Shortcuts and the in-process MCP. Retain selected originals independently of temporary photo access, model sessions and the frequently rewritten plan. Derive search text and previews separately. Resolve ambiguous matches with thumbnails. Where supported, inspect the original and let a new conversation compare it with another picture. Tell the player when only a caption was available. Offer side-by-side pages on iPad and a readable alternative to gestures and motion. Support large text, editable image descriptions and VoiceOver.

Corrections and privacy changes must reach later answers, suggestions, indexes, recaps and widgets. Recheck access before displaying late results and discard conversation context that still exposes excluded material. Keep a page private even when the rest of the journal is shared with a model. Preview the actual pictures, extracted text and captions before optional external use. A screenshot can independently disclose a name or UID. Keep a crop or redaction local when sharing is declined.

Private and community MCP installations need their own scoped capture and recall, including image return. A phone reference alone gives a remote client no access. Support deliberate transfer with authorship, duplicate detection and an explicit destination. Preserve the independence of personal, imported, connected and sample journals. A private archive with its originals and links needs a restore preview and verification on an empty installation. A readable album and a deliberately shared invitation have different audiences. Preview outgoing content, strip private metadata and explain that forwarded copies can survive deletion.

## Execution and code boundaries

Use SwiftUI for the interface and a native Swift package for the companion core. Keep the current Python private/hosted product operational while porting behavior. The native application must not embed Python, depend on a Python bridge or call a hosted Petit backend to perform its ordinary work.

| Component in the app | Responsibility |
| --- | --- |
| Source adapters | Direct account, Chronicle, Starmigo and catalogue requests; source-specific authentication, decoding, rate limits and errors |
| Companion core | Normalized facts, source identity, region/time semantics, deterministic comparisons, recipes, planning and capability coverage |
| Local store | Account-scoped observations, history, goals, notes, inventory reports, watches and conversation state |
| Tool registry | Complete implemented operation catalogue, schemas, descriptions, effects and callable implementations |
| MCP server and client | A real local MCP interface over an in-process transport, used by the app’s agent |
| Agent runtime | Tool selection/discovery, provider sessions, tool execution, cancellation, continuation and context management |
| Model adapters | Apple on-device, Apple Private Cloud Compute, OpenAI and Claude inference |
| Native presentation | Browsing, rich chat cards, account settings, model settings, notifications, import and export |

The official [Swift MCP SDK](https://github.com/modelcontextprotocol/swift-sdk) supplies an in-memory client/server transport. Connect both ends inside the app process. This satisfies the local-server requirement without an HTTP listener or an independently running daemon. Pin a released SDK and use that release’s API; the stable and release-candidate branches currently differ.

The native UI and tools call the same application operations. Keep arithmetic, ownership checks, inventory allocation and source freshness in ordinary code. Model choice affects interpretation and explanation, not whether a harvest calculation uses the correct units.

Suggested source placement is a Swift core package plus an iOS application under the existing product repository, with provider-specific code separated from game behavior. Create only the modules the actual implementation needs. Public operation schemas and sanitized examples should make parity review possible across Swift and Python.

### Port the useful behavior, not the desktop process

The existing Python code is a working specification and an integration reference. Preserve its distinctions, results and failure behavior while implementing native equivalents. Important families include connection/capability reporting, account snapshots, change summaries, Greenmarket listings and sale comparisons, goals and notes, recipes and ingredient allocation, Arbor rewards, Memos, daily tasks, seasonal plans and Neighbor visits.

The native `add_saved_task` tool accepts a screenshot capture time for an individual task the player confirms as open. `save_daily_tasks` can save several confirmed counters from one screenshot when their titles and sets match the guide. The [screenshot importer and saved journal page](planet-journal/README.md#review-a-batch) also open the native checklist review. The app matches visible text locally. New counters keep the capture time or show that it is unknown. Earlier checkmarks and evidence stay with their own counters. The Python planner accepts provenance for a submitted checklist.

Reuse synthetic fixtures and expected domain results where their licenses permit it. Maintain the [native capability comparison](native-capability-comparison.md) so a missing Swift operation cannot silently become a product decision. Where the source provides only category totals, neither runtime may infer which individual items the player owns.

A native port is additional engineering work. It is selected because the requested product must work independently on the phone. The original advantage of genshin.py remains relevant to the Python distribution; it no longer determines the native execution boundary.

## Personal data and phone account access

Account access is part of the application, not a setup task delegated to the player. Support role/region selection, reconnecting, changed accounts, expired sessions, source challenges, disconnecting and removing local data.

Port the supported account readers and their request signing to native requests. Preserve separate coverage for role discovery, Chronicle profile/progress, Planet Card and Starmigo. A logged-in web page does not itself prove that every API reader has a usable session.

Some current Starmigo observations come from a Playwright-controlled browser. That mechanism cannot simply be renamed into an iOS component. Implement the necessary phone acquisition path with direct requests where supported and an app-owned web session where the source requires browser interaction. Establish the exact authentication and data-read behavior on a real device.

For a source’s normal web login, a dedicated WKWebView/WKWebsiteDataStore can be a candidate. Its cookie store and carefully scoped page interaction may support subsequent reads where the source allows that flow. ASWebAuthenticationSession belongs to a provider-defined callback flow; it is not an interface for extracting arbitrary Safari cookies. WebKit navigation callbacks also do not expose every fetch/XHR response body. The implementation must account for these differences rather than assuming desktop network interception exists on iOS.

Success means obtaining the real fields needed by the product: verified role identity, item/crop identifiers, price and unit, listing scope, deadline, Star Code and observation times where available. Reading only a few visible labels is insufficient if it discards those semantics. Source challenges and unsupported fields must stay visible and actionable.

Credentials remain in device-protected storage. Never put source cookies, refresh tokens or API keys into tool arguments, model context, exported diagnostics or the public repository. Ordinary source login happens with the source, without asking users to paste credentials into chat.

The app uses its persistent WebKit website data store and retains the Planet Card and Starmigo documents independently. Card checks share one admitted document with account-level web check-in; interactive review can take over and return that document. Each check obtains new provider responses and validates the displayed role. Review, clearance or a failed document retires affected operations and a later check can reacquire the page. The saved observation keeps its original date if a check fails. Real sign-in, session longevity, renewal and live field coverage still need verification on a signed physical build. The native acceptance condition is a phone-only account flow.

## A useful native interface

### Opening and window layouts

Orbit is the opening on a normal iPhone. The phone preview has a four-room book with Today, Journal, Market and Almanac. The latest source links the planet's opening and dock positions as the book rises. Reduce Motion uses a short cross-fade. The small planet, the upper handle and the Today tab provide direct routes back to Orbit. [Ratified phone design](https://github.com/Wolfsblvt/emergency-meeting/issues/1185#issuecomment-7856547741)

The [ratified iPad and Duo design](https://github.com/Wolfsblvt/emergency-meeting/issues/1185#issuecomment-7857701082) puts the book beside the planet on wide screens and below it in narrower windows. Across a resize or unfold, keep the selected journal, page or place, unfinished words and pictures, and the current Sprout conversation. Continuous resize and use on a physical Duo still need verification.

The iPad simulator exercised a harvest comparison with quantities and results side by side. On the Duo simulator in its starting pose, a journal search found an original screenshot from words visible in it. The cover uses prototype artwork. Remembered place names rotate around it and open the corresponding journal pages. Final planet artwork remains open. [Earlier iPad simulator run](https://github.com/Wolfsblvt/petit-mcp/actions/runs/49978415481) · [Earlier Duo simulator run](https://github.com/Wolfsblvt/petit-mcp/actions/runs/50081101584)

### Play tools

The main views should support actual play:

- **Planet:** current personal observations, changes since the last visit, goals and a suggested next activity with reasons and timestamps.
- **Market:** comparable crop listings, home versus visiting prices, proceeds for a recorded quantity, reservations for recipes/goals and Star Code copying.
- **Collections and crafting:** reference entries joined to known personal progress, recipes, substitutions, required materials and shopping/collection plans.
- **Neighbors and activities:** visits, gift packing, Memos, daily tasks and seasonal plans using the account facts and player records that actually exist.
  Sprout's `lookup_neighbor_gifts` operation can compare explicit public item IDs, including the catalogue's color, material and dish details alongside dated category hints. The Neighbor guide's comparison view lets players search public names and collect several candidates for inspection, with a fictional offline practice example. The local `plan_neighbor_gift_round` operation matches names to the public profile index on device and allocates one shared pantry to gifts and learned dishes. It includes dated gift reports and next listed Bond Memos where available. Unlisted reactions stay unknown and saved bag counts stay local.
- **Journal and watches:** goals, notes, explicit inventory reports, watch conditions and the observations behind a notification.
- **Chat:** a conversation capable of reading and changing the same companion state, with links to those views and structured result cards.
- **Connections and privacy:** source coverage, session status, selected model, allowed cloud context, export, deletion and diagnostic controls.

Use icons and permitted images beside real entities, including accessible labels and useful empty states. Show when something is a catalogue fact, an account observation, a player report or a recommendation. Cached information should remain usable with its original timestamp.

Layouts should adapt to normal iPhones, larger/folding displays and iPad. A wider screen can show a collection or market alongside the current plan/conversation. Do not make a particular phone model the public app’s only meaningful experience.

Screenshot and share-sheet import can fill gaps the sources do not expose. Local OCR and on-device vision can apply confident, newer counts with visible changes and undo. Ask for review when item, quantity or capture time is uncertain. Distinguish automatic readings from player-confirmed counts and official observations. Optional cloud image analysis follows the same explicit provider/data choice as chat.

Cooking book screenshots use the same iPhone and iPad import as other references. In a planet journal, save the picture as **Cooking book** and choose **Review learned recipes**. The app matches visible names on device using the public cooking guide. Confirm each card you can read. Saving learned recipes adds the confirmed entries to this planet’s collection for Sprout and keeps the capture date when known. Locked recipes can show published cookware and Chef Level when available. They stay out of the learned list and the wanted list.

Sprout can also keep dated Chef XP and per-dish progress from a confirmed screenshot transcription or typed report. These reports live in the open planet’s play plan and transfer with the other [saved player data](planet-journal/saved-data.md). Chef planning uses them alongside learned marks and dated ingredient counts. A cap applies to a plan only when the player confirms the matching game day. Each suggested rotation allocates one shared pantry after any requested reserves. The quest dish tool compares name and ingredient clues against public recipe cards and Memo text. It shows remaining uncertainty and leaves recipe marks untouched.

Widgets and App Intents can expose selected cached facts, saved plans and useful actions. They use the same core and truthful freshness rules; they do not imply an always-running agent.

## Complete tools with model-directed selection

On iOS 26 and later, Planet chat reads the operations that the open journal advertises through MCP. The on-device selector sees their names and short cues, the type of plan open and recent conversation. When the index exceeds the context allowance, the selector reads it in pages. The answering call starts a fresh model session with recent text and the selected schemas that fit. It can discover more operations and ask for their full schemas. For example, it can read the goal list, use a returned goal ID to open a saved recipe, and price the bag after reserving that recipe’s ingredients. Choosing operations alone leaves the journal untouched.

Keep every implemented tool reachable. There is no product-wide limit of five tools, twenty tools or one fixed domain per conversation. Apple’s small-toolset recommendation is context/performance guidance, not a documented five-tool API ceiling. The catalogue grows when useful capabilities exist.

Wolf’s proposed selection step is the default strategy where a complete set of schemas would waste the chosen model’s context:

1. Build a compact catalogue of stable tool IDs and short descriptions from the full local registry.
2. Give the on-device model the request, relevant recent context, current screen/selection and that catalogue.
3. Have it return a typed list of tool IDs.
4. Validate the IDs and load their complete schemas for the main model call, leaving room for calls, evidence and the answer.
5. Execute requested tools locally and continue the conversation with their results.
6. Let the main call discover or request additional tools and expand the active set during the same turn.

The selector is an optimization, not an authority that permanently withholds capabilities. Recover from an empty, invalid or incomplete selection through discovery, expansion or another selection call. A multi-domain request must remain possible. For example, the assistant can check a bag, reserve ingredients for a goal, compare sale opportunities and revise the evening’s plan in one conversation.

Apple documents dynamic instructions/profiles and a planner tool that activates skills by ID. That is a supported mechanism for adapting tool availability between model requests. Our exact registry, selector output and discovery behavior are product implementation choices, not a requirement to copy Apple’s example. See [dynamic sessions](https://developer.apple.com/documentation/foundationmodels/composing-dynamic-sessions-with-instructions-and-profiles) and [context management](https://developer.apple.com/documentation/foundationmodels/managing-the-context-window).

The installed model supplies its context limit where the SDK exposes it. The on-device path uses Apple’s token counts from iOS 26.4 where available and uses an estimate on older systems. Apple’s [device and model reference](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models) describes the 4,096-token starting point and model differences. Previous messages remain visible. If a reading would crowd out the answer, its full text stays under **Journal evidence**, including its dates, figures, sources and uncertainties. The model receives its leading lines and how many more there are, or a pointer when no line fits. If the question itself is too long and no change was attempted, the draft stays available to edit. If a change may have started, the chat reports that and keeps any confirmed receipt visible.

The agent loop belongs to the phone for every provider. Cloud models return function calls; the app invokes its local tools and sends the required results back. Do not select a cloud “remote MCP” feature that requires making the phone’s server publicly reachable.

Cancellation, retries and provider changes must not repeat a completed state change. Record operation outcomes and resume or explain them coherently. Preserve ordinary companion writes; this design does not add a blanket permission prompt before every tool.

## Model providers and access

The model is replaceable while the companion remains local. The initial implementation uses Apple’s system model and adds the following providers as complete, supported choices. Exact models come from runtime availability or the provider’s supported catalogue, rather than a permanently hard-coded marketing name.

**Home entry.** A fresh install starts **On device**. The app remembers **Sprout chat provider** under **Options** and **Your planet → Who answers**. **Ask Sprout** opens the selected journal directly in on-device chat, Private Cloud Compute setup or API setup with OpenAI or Claude selected. Opening the screen sends no question or journal data to a model. Remote setup starts with **Include this journal** off. Listing API models and sending a question each require a separate action.

If access is unavailable, the screen explains what’s missing. **Ask the journal** opens offline questions for the same journal. The player can try another provider from setup or use the API and cloud controls in on-device chat. A choice made here lasts for this visit. Only Settings changes the starting provider.

The [simulator journey](../products/ios/AppUITests/JournalNavigationTests.swift) checks the fresh default, relaunch with Claude and on-device chat, a cloud limit, the selected planet’s offline answer and a temporary switch. Live provider access and physical-device behavior require separate verification.

| Provider | Planned access | Where inference runs | Material qualification |
| --- | --- | --- | --- |
| Apple on-device | Foundation Models system model | Phone | Supported hardware/OS, enabled/downloaded model and runtime availability |
| Apple Private Cloud Compute | Foundation Models PCC integration | Apple cloud | Managed entitlement, distribution eligibility and user quota |
| OpenAI | User API key; Sign in with ChatGPT where approved for plan usage | OpenAI | API billing and ChatGPT-plan authorization are distinct routes |
| Claude | User API key | Anthropic | A native consumer-subscription OAuth route is not established by the current documentation |

### Apple on-device

Use the system model out of the box when available. Start with iOS 27 APIs for the native design, with runtime capability detection and an explicit compatibility policy before release. Read the actual model/context capabilities; do not assume every supported iPhone has the same context or vision features.

Model unavailability should explain the actual state and leave browsing/tools through the native interface useful. It must not silently enable cloud inference. Downloaded open-weight models can later fit the same provider seam if there is a concrete benefit, without making model management a normal player’s setup burden.

### Apple Private Cloud Compute

PCC is a real optional Foundation Models provider, not a hypothetical relay to build ourselves. Apple currently documents native access without a developer API key, a 32K context and user quotas. Public App Store access requires its managed entitlement and eligibility, including the Small Business Program and the documented download threshold. Test distribution has different eligibility rules. These conditions must be verified for the publishing account; approval is not already granted. [Apple PCC](https://developer.apple.com/private-cloud-compute/) · [Foundation Models integration](https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute)

Keep signing/entitlement verification separate from model availability checks. Display quota or temporary unavailability clearly. If the user permits fallback to the local model, continue with an appropriate context and existing tool receipts. Never silently switch a local-only conversation to PCC.

### OpenAI API keys and ChatGPT login

Provide a user-owned API-key route with the credential stored on the phone and requests sent directly to OpenAI. Usage belongs to that user’s API billing account; the project does not embed a shared developer key.

Also implement the documented Sign in with ChatGPT route when the app has the relevant plan-use access. Current OpenAI documentation includes a native public-client flow: system-browser authorization, a registered HTTPS app callback, PKCE and on-device token exchange without a client secret or application backend. A static associated-domain file is compatible with this architecture. Identity-only sign-in does not grant model inference. [Native sign-in](https://developers.openai.com/siwc/native-mobile) · [Plan access](https://developers.openai.com/siwc/quickstart)

The separate open-source flow dynamically registers a client and requires an HTTP callback on `127.0.0.1`. Its app preview is disabled. A local debug build can set `SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG CHATGPT_PLAN_PREVIEW"` to expose **OpenAI → ChatGPT plan** beside the API key. The preview presents Apple’s system authentication sheet while a short-lived listener receives the exact loopback redirect. It verifies the returned identity and keeps plan credentials in device-only Keychain. Sign-out removes those credentials and reports when OpenAI’s revocation could not be confirmed. [Open-source registration](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) · [Apple authentication sessions](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession)

If OpenAI refuses plan permission, the preview keeps the sign-in and offers to enable sharing again. A confirmed unusable refresh credential requires a fresh sign-in with the saved registration. A temporary outage leaves the sign-in available for retry. If the first sign-in code no longer works, another attempt reuses the issued registration and still requires verified identity before activating the account. [OpenAI errors and recovery](https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery)

The open-source documentation describes locally hosted apps and does not settle App Store eligibility. Apple’s sheet documentation describes in-app presentation and scheme or HTTPS callbacks. The preview relies on the sheet making an ordinary HTTP request to the listener while the app can still run. A Mac can build the preview, run the synthetic package tests, and exercise the [Apple window’s local handoff on an iPhone simulator](DEVELOPMENT.md#native-game-operations). The physical iPhone handoff and OpenAI admission still need separate qualification before the option can be enabled for players. [Open-source eligibility](https://developers.openai.com/siwc/quickstart) · [Native registration](https://developers.openai.com/siwc/request-client-id) · [iOS background execution](https://developer.apple.com/documentation/uikit/about-the-background-execution-sequence)

For authorized plan inference, follow the documented Responses endpoint, permitted account model catalogue and client-managed state requirements. Tools still execute on the phone. [Open-source sign-in](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) · [Models and inference](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference)

### Claude API keys and the subscription distinction

Provide direct Claude API access using the player’s own Console API credential, subject to the applicable provider distribution terms. Verify the supported native integration and usage behavior before advertising it as a released option.

Current Claude Linked Billing OAuth is not consumer subscription login: it connects a Console billing organization and requires a developer backend with workload identity. That does not meet this app’s selected boundary. Claude Code sign-in also does not establish a general OAuth contract for an independent native app. Do not extract its tokens or advertise “use your Claude subscription” without a supported contract. [Linked Billing architecture](https://platform.claude.com/docs/en/manage-claude/oauth-apps/overview) · [Account eligibility](https://support.claude.com/en/articles/18467148-use-your-claude-platform-account-in-a-third-party-app)

Anthropic separately documents an App Attest beta for direct requests from genuine native apps without our proxy. It bills the developer workspace, rather than the player’s consumer subscription. It is a possible future funded mode, not the default and not a spending decision made by this plan. [App Attest](https://platform.claude.com/docs/en/manage-claude/app-attest)

The model-adapter design leaves room for a supported Claude consumer-login route when one exists. Its absence does not block the rest of the app or the BYOK provider.

## Privacy that matches the actual data flow

The default is local inference, local history and local credentials. The app needs no developer-operated account or database. Calls to original sources still reveal the normal request/account information to those sources.

Cloud inference is an explicit choice. Explain which provider receives the current message, selected history, images, tool schemas and tool results. Provide usable controls for personal account facts and screenshot sharing. Credentials never become model context. Apple’s review guidelines require explicit permission before personal information is shared with third-party AI. [App Review Guidelines, 5.1.2](https://developer.apple.com/app-store/review/guidelines/#data-use-and-sharing)

Switching providers does not automatically upload the complete local history. Build a suitable context for the selected provider under the player’s settings. Keep the full conversation locally, preserve facts needed for continuity, and make any excluded personal context visible when it affects the answer.

Use Keychain and appropriate file protection, account-scoped storage, privacy-conscious backup choices and redacted diagnostics. Make export/deletion and disconnection understandable. Removing a local credential stops this app’s access; explain separately when upstream session revocation is needed.

### Device journal and chosen MCP connections

Planet Journal can keep pictures, words and memory entirely on the device. The on-device model can receive selected originals and their journal context through the tools running in the app. **Write along** can add a page to this local journal, with the per-book switch and the one-time **Just look this time** choice.

The selected design adds an optional private MCP connection in Settings. It opens access to a player-chosen destination. Show where the selected picture and words will be stored before they leave the device, and confirm the destination in the save receipt. A connection remains separate from the decision to send a page. An existing journal, private pages and unfinished drafts do not sync as a consequence of connecting.

Players can also choose a hosted workspace, where the operator stores the data they upload. The Python origins accept explicit page saves and authenticated recall. The app can connect to one and send a copy of a page the player picks. A signed-device check and the public hosted service are still open. Self-hosting remains supported through the repository’s [private origin](private-origin.md) and [community workspace](community-origin.md) instructions. The one-click self-hosting experience is a possible next delivery route.

The private iOS connection uses the system authentication session on iOS 17.4 or later. In **Build unsigned iPhone app**, use the optional `companion_callback_url` input to set `PETIT_MCP_CALLBACK_URL` and verify it in the packaged app. Enter a public HTTPS host and plain callback path. Leave it blank for a build without Companion MCP sign-in.

A signed connection build needs that host’s `webcredentials` associated domain in the main app’s entitlements. The host’s `apple-app-site-association` file lists the app under `webcredentials`, and the authorization server allows the exact callback. **Options → Companion MCP** checks the signed-in endpoint and its journal tools. It stores the authorization in this device’s Keychain. **Disconnect** removes the local grant. From an eligible saved journal page, **Send a copy to companion** lets the player review the destination and select pictures before sending. On a multi-player service, the preview and receipt show the short workspace ID for the signed-in player. The same ID appears as `display` in `get_workspace`. The copied agent note starts with its author’s name. If the player kept that copy private or took it back on the companion, the app reports that choice and stops offering the same send. The signed device journeys still need verification. [Apple HTTPS callbacks](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession/callback/https%28host%3Apath%3A%29) · [Associated Domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains)

## Reference data, icons and images

Planet Journal uses [Sprout](../brand/bundle/planet-journal/assets/icon-application/universal.svg) as its app icon. The orbit frames a smiling sprout above a landscape folded into an open journal. [Preview the icon at four sizes](../brand/bundle/planet-journal/qualification/icon-application/universal.png). The preview approximates the corner mask. The source PNG is opaque and square so iOS and iPadOS can apply their own masks.

The [asset bundle](../brand/bundle/planet-journal/manifest.json) and the Xcode AppIcon set share the same 1024 × 1024 PNG. To reproduce them from the committed artwork, run `python brand/source/planet-journal/export.py` from the repository root. The exporter copies the approved render unchanged. When revising the drawing, update the SVG, full-size PNG and small-size preview together in `brand/source/planet-journal/` and commit them before exporting.

Fetch selected community APIs directly from the phone and cache according to their terms, freshness and rate limits. Keep public catalogue caches distinct from private observations. Honor retry guidance, coalesce duplicate requests and avoid fetching an entire catalogue for every conversation.

Miracle Parade is an existing integration source. Preserve origin URLs, entity identifiers, version/freshness and source-specific restrictions. API availability, repository software licensing and rights to game artwork are separate questions. Do not treat an API response as permission to relicense every included image. [Miracle Parade API terms](https://github.com/ptrlrd/miracle-parade/blob/main/API_TERMS.md)

Use licensed or permitted entity art with attribution and a defined cache policy. Do not commit harvested art into the project’s code license. Sources whose terms exclude mobile use cannot be a silent native dependency; seek a concrete integration agreement or use another source.

Rich chat presentation comes from structured operations and native views: a price comparison, a recipe/material list, a Neighbor gift card or a plan can be rendered reliably. A model does not need to invent layout code to show useful images and actions.

In **Ask Sprout** and **Ask the journal**, each operation builds its card from its own result and sends it beside the text as device-only metadata under `planet-journal/cards`. The model's existing text input and context budget stay the same. The conversation keeps the written reply and the full operation text is available to read or copy under **Journal evidence**. The card wording is available to VoiceOver, to copy, and when saving the reply to the journal. Card actions open an existing guide or copy a Star Code.

- A visit plan shows timed steps as pieces of the minutes the player gave. A step without a known time takes no share of the bar and wears a dashed ring. Recipes and gift rounds show what the bag covers and what needs checking. A harvest sale compares destinations using the same stacks and shows when the bid ends.
- A catch list keeps known needs, creatures with no saved mark, and discoveries or donations in their own sections. Listed windows describe possible catches. An old collection note keeps its date.
- A shopping card shows prices per item and keeps regular and conditional offers separate. Saved shelf sightings show their own display dates and refresh times when known. A catalogue price and a saved sighting answer different questions about the item.
- An earnings card compares a representative sale, catch, gathering or cooking option as available. An amount refers to its own unit or dish. A quote keeps its own expiry, and a card with examples points to the full written comparison.
- A reset card orders steps by deadline, distinguishes checks from confirmed opportunities, and shows the basis for the game-day clock. A bid or seasonal task may end before the game day.

At accessibility text sizes and on narrow screens, the comparison options stack in reading order. An excerpt is labelled on the card. A new kind adds a builder for the shared `AnswerCard` shape. Per-step deadlines are only used where one action or shelf may expire independently.

## Freshness, background work and reminders

Run source refreshes when the app is active and through system-supported background opportunities. Cache observations with source time and fetch time. A stale record remains a dated observation, not “live” because the app displays it attractively.

The optional **Options → Reading refresh settings** uses a SwiftUI app-refresh task with its registered background-fetch identifier. With the setting enabled, one system opportunity can check a due saved Card and an already opted-in Market. A single connected Card can be selected automatically; with several Cards the player selects one explicitly. The same readers, due times, source permissions and checked save operations are used. Clearing game website sign-ins also disables background checks. Settings records when iOS last granted an opportunity, independently of the actual reading dates. The OS may provide no opportunity at all. Real scheduling and signed-in WebKit execution require physical-device qualification. [Apple app-refresh tasks](https://developer.apple.com/documentation/backgroundtasks/bgapprefreshtask)

Price watches use successful Starmigo review saves and automatic refreshes, including the existing background opportunity. The player opts in per saved target. Only that switch requests notification permission for a watch. The phone checks current permission and the exact grade’s confirmed bid, then records the home period end in the device plan before submitting an immediate local notification. A board bid must also be within its own deadline. The notification carries the crop, price and dated observation for the tap, without buyer codes or player details. Plan files omit the local choice and period record.

The separate price-period reminder schedules a known time. A watch depends on a qualifying observation. iOS decides when to grant background time, so a price can come and go unseen. [Apple background execution guidance](https://developer.apple.com/forums/thread/685525)

This is a lifecycle property to explain in watch settings and status. It is not a reason to require a hosted backend. Any future hosted alert service would be separately optional and would disclose the changed data/operation boundary.

## Existing MCP clients and ChatGPT presentation

Retain the private Python MCP and the hosted community MCP as independent product distributions. They serve players who prefer an external assistant or a hosted connection. Their authentication, multi-tenant operations and ingress work remain valid for those distributions.

The native app does not wait for hosted sign-in, a public endpoint or a ChatGPT connector. Shared source semantics, schemas and examples matter; sharing a remotely running process is not required.

Rich ChatGPT embeds are a separate client presentation track. The Python server provides an MCP Apps view of the first move, session budget and remaining suggestions for compatible assistants. The native journal presents its own local plan. ChatGPT cannot directly reach an in-process server inside a suspended iPhone app. [Private connection and play-plan card](private-origin.md)

## Delivery approach and product acceptance

Deliver the native runtime, usable account connection, browsing and local assistant together as the first coherent native tranche. Continue through complete useful operation parity, richer personal data, imports, adaptive presentation and the optional model providers. Qualify source authentication and provider registration in parallel with implementation so those external conditions are exposed early.

The owning project workplace carries the active order, assigned work and delivery evidence. This document preserves the architecture and complete product; it is not a second synchronized task queue.

The public native destination is delivered when:

- A new community player can install the distributed app, connect their own supported account and get an accurate useful personal answer without our backend, a desktop collector or self-hosting.
- The app performs source reads, storage, planning and MCP tool execution locally, and ordinary native browsing works independently of chat.
- The full implemented catalogue is available to the assistant, including multi-domain requests and recovery when the selector initially omits a needed tool.
- Source timestamps, missing fields, expired sessions, region differences, offline states and reported inventory are represented correctly.
- Local inference is the default. Each available cloud provider has a working, truthful authentication/billing flow and explicit data-sharing behavior.
- Tool retries, cancellation and provider changes preserve completed operations without duplicate writes.
- Native views, screenshots/imports, accessible images and larger-screen layouts support real gameplay rather than merely demonstrating chat.
- Reminders and watches behave within the actual iOS lifecycle and state their freshness.
- An ordinary player can export/delete local data, disconnect accounts and understand what a selected remote provider received.
- TestFlight/device evidence and the actual App Store release complete distribution; a developer build or published source alone does not close the goal.

Public release also needs accurate privacy/support pages, source attribution, a buildable repository and normal contributor/support information. The project’s existing AGPL-3.0-or-later decision remains in force. Resolve the exact native distribution/dependency license terms before submission; any required additional permission or license change is a concrete maintainer decision, not something silently introduced by this architecture update.

### App Store product page draft

The English copy is for the first native listing. Check it against the submission build. The selected subtitle needs the same third-party name and metadata review as the rest of the listing.

| Field | Draft |
| --- | --- |
| Name | Dear Little Planet |
| Subtitle | Companion for Petit Planet |
| Promotional text | Every little world has a story. Plan a short visit, keep a picture of your favorite corner, and bring Sprout along for the memories. |
| Keywords | journal,planner,scrapbook,harvest,photobook,recipes,market,garden,keepsake |

**Description**

Give your next visit to Petit Planet a little direction, then keep the moments you want to come back to.

Plan what fits into the time you have. Keep a harvest list, look up a recipe, or check a saved crop price and see when it was read. Try a sample planet before connecting a game account.

Bring game screenshots from Photos or Files. Keep a photo with friends, turn a quest screenshot into a goal, or add confirmed backpack counts to your saved planet. Find a memory by date, place, or something you wrote. Put your favorite pages into a printable album or share a postcard as an image.

On supported devices, ask Sprout about a place you kept and open the saved page behind the answer. You choose which pages stay just for you. The journal and visit planner work offline, and optional online features explain their connection when you use them.

Dear Little Planet is an independent, open-source companion for Petit Planet, built by Wolfsblvt Works.

**German listing**

The same limits apply: 30 characters for the subtitle, 170 for the promotional text and 100 for the keywords. Wolf reviews this copy before it is used.

| Field | Draft |
| --- | --- |
| Name | Dear Little Planet |
| Subtitle | Begleiter für Petit Planet |
| Promotional text | Jede kleine Welt hat etwas zu erzählen. Plane einen kurzen Besuch, halte deine Lieblingsecke im Bild fest und nimm Sprout für die Erinnerungen mit. |
| Keywords | tagebuch,planer,sammelalbum,ernte,fotobuch,rezepte,markt,garten,andenken,erinnerungen |

Gib deinem nächsten Besuch in Petit Planet eine kleine Richtung und behalte die Momente, zu denen du zurückkehren möchtest.

Plane, was in deine Zeit passt. Führe eine Ernteliste, schlag ein Rezept nach oder sieh nach, was eine Feldfrucht zuletzt eingebracht hat und von wann der Preis stammt. Probier alles auf einem Beispielplaneten aus, bevor du ein Spielkonto verbindest.

Hol Screenshots aus Fotos oder Dateien dazu. Behalte ein Bild mit Freunden, mach aus einem Quest-Screenshot ein Ziel oder übernimm bestätigte Rucksackbestände für deinen Planeten. Finde Erinnerungen nach Datum, Ort oder einem Satz, den du geschrieben hast. Druck deine liebsten Seiten als Album oder verschick eine Postkarte als Bild.

Auf unterstützten Geräten kannst du Sprout nach einem Ort fragen und die Seite öffnen, aus der die Antwort kommt. Du entscheidest, welche Seiten nur für dich bleiben. Tagebuch und Besuchsplaner funktionieren offline. Funktionen mit Internet erklären ihre Verbindung, wenn du sie benutzt.

Dear Little Planet ist ein unabhängiger Open-Source-Begleiter für Petit Planet von Wolfsblvt Works.

**Screenshot order**

1. **What fits into fifteen minutes?** Show the first move and remaining time in the sample visit on a standard iPhone.
2. **Some moments deserve a page.** Open a dated journal page with a picture and clearly attributed writing. Use an original or cleared image and a synthetic journal.
3. **Remember the corner you made yours.** On a supported device, capture a real Sprout answer with a link back to its saved page.
4. **Give the journal room to breathe.** Capture the native iPad layout at its actual viewport, with a page and its companion navigation visible where the shipped layout supports that. Add a Duo capture only when its distinct layout is verified in the submission build.

Use the real submission build for captures. Check the first screenshots at listing size and the final files against the device specifications. The [Apple product-page guide](https://developer.apple.com/app-store/product-page/), [metadata reference](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/) and [screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) define the store inputs.

### App Review and distribution

The development app links to [Privacy and data](planet-journal/privacy.md) and [Dear Little Planet support](planet-journal/support.md) from **About Dear Little Planet**. Before submission, confirm the final operator disclosure and contact details, verify the published destinations, and complete the App Privacy answers for the exact distributed build and its providers. [Apple App Privacy instructions](https://developer.apple.com/app-store/app-privacy-details/) · [App Review submission requirements](https://developer.apple.com/app-store/review/)

In App Store Connect, use a Support URL that reaches current contact information without a sign-in. From a clean install, verify that **About Dear Little Planet** reaches both help and privacy, **Options → Manage saved data** removes a selected local journal, and **Clear game website sign-ins** disconnects the game sites on that device. Explain these controls in the review notes. The current app creates no Dear Little Planet account. Check the exact submission’s game sign-in flow for any exposed account creation and apply Apple’s in-app deletion requirement if that flow qualifies. [App Store Connect Support URL](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/) · [Apple’s account deletion guidance](https://developer.apple.com/support/offering-account-deletion-in-your-app/)

Before choosing an App Store agreement, resolve how the store’s limits on license transfer and use apply to the binary. Apple’s minimum terms still apply to a custom agreement, while AGPL section 10 protects recipients from further restrictions on the rights it grants. Review the actual distribution terms with the exact app, Share extension, widget and runtime dependencies in scope. If the store build requires separate licensing permission, establish who can grant it for the material in that build and record the maintainer’s decision before submission. The repository’s AGPL-3.0-or-later license remains selected. [App Store license settings](https://developer.apple.com/help/app-store-connect/manage-app-information/provide-a-custom-license-agreement/) · [Required minimum terms](https://www.apple.com/legal/internet-services/itunes/dev/minterms/) · [Project license](../LICENSE)

The app declares `ITSAppUsesNonExemptEncryption` as false. It uses HTTPS and Keychain from iOS, and computes hashes with CryptoKit to check files. Reconsider the declaration before adding encryption of its own. [Apple’s export compliance guide](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations)

The device-build workflow stamps its source revision into the app. **About** uses that revision to open the corresponding repository tree. For a submission candidate, verify that this link resolves to the buildable source for the distributed binary and that the archive includes the applicable license notices.

For review, **Explore a sample planet → What fits into 15 minutes?** shows the local plan, and **Home crop bids → Explore a sample shop** shows a synthetic market. To try the journal without a game login, tap **Open my journal**, add a picture from Photos or Files, and save it as a moment. Reopen it from **Pictures** to check that the original stays with the page. These entry points demonstrate the on-device workflow. Review of live Planet Card and Starmigo access needs a provider-authorized test route or Apple’s prior approval of a demo that covers the account features. Keep the maintainer’s personal account out of review materials. [App Review guideline 2.1](https://developer.apple.com/app-store/review/guidelines/#performance)

Apple can ask for authorization for third-party services. Miracle Parade publishes terms for its hosted API. Confirm permission to distribute the live HoYoLAB and Starmigo integrations. Review the app’s artwork and listing materials against the applicable permissions before submission. [App Review guideline 5.2.2](https://developer.apple.com/app-store/review/guidelines/#intellectual-property) · [Miracle Parade API terms](https://github.com/ptrlrd/miracle-parade/blob/main/API_TERMS.md) · [Petit Planet Fan Creations Guide](https://planet.hoyoverse.com/en-us/news/168315)

Provider onboarding, a managed entitlement or a source-specific agreement may require a real external action. Prepare those from the actual integration. This plan does not require speculative pre-project emails to HoYoverse, launch public infrastructure, spend developer-funded inference credit or claim any platform approval has already occurred.
