# Product decisions

## Meaning

These choices explain why the companion is built this way. The current Python implementation and the selected native architecture have different execution boundaries; planned behavior is identified explicitly.

### Start with the player's next action

Different players prioritize different activities. Wolf selected “what should I do next/first” as the opening question. Selling a harvest and completing a collection both belong in that decision. Recommendations should use actual evidence and the player's priorities.

### Let players inspect what the assistant remembers

Wolf chose a shared journal with player and agent contributions in December 2026. A later conversation needs the original picture and the reason a choice mattered. A chat transcript alone loses that connection when the player starts over or changes models. The intended memory is a collection of dated, editable pages with separate author attribution and permission to recall. A view filtered to one author changes what the player sees. A page kept private changes what the assistant can retrieve.

Game readings, player reports and goals remain separate evidence. A photograph of a plan cannot prove it happened. The [native design](ios-companion.md#remembering-a-planet) describes how this should work across devices and clients.

On 15 December 2026 Wolf chose “Write along by default, let me turn it off” for pictures sent to Sprout in chat. A player can share a milestone and have a dated page to return to without having to think of a save command. The phone offers a per-book switch, a one-time choice to look without saving and a receipt for undo. The earlier opt-in proposal is superseded. Selecting an image in Photos alone never creates a page.

On 16 December 2026 Wolf chose automatic recovery of unfinished journal pages. Interruptions should leave the writer able to resume without publishing a half-written page to Sprout. Drafts belong to the selected journal on that device and stay outside journal exports. This choice applies to the page editor. An unsent chat picture remains temporary.

### Choose where journal data lives

The iOS journal, its local tools and its on-device model can work with text and pictures entirely on the device. Wolf selected an opt-in connection in the app’s settings for players who want a private MCP. An enabled connection makes a destination available. The player chooses what to send there.

The community MCP is an additional service players can choose for their own workspace. Uploaded data is stored by its operator. A self-hosted copy puts the destination under the player's control. A one-click deployment path is a possibility. Neither path is required to use the native journal. The [native plan](ios-companion.md#device-journal-and-chosen-mcp-connections) describes the selected behavior and current implementation.

### Preserve source access for hosted modifications

Wolf selected AGPL-3.0-or-later. Use it for original project code. Upstream game data, art and catalogue material keep their own terms. The native architecture update does not change this license decision; the concrete App Store distribution and dependency terms still need to be resolved for that release.

### Use the Python account client and MCP SDK for the existing distribution

The maintained genshin.py client already handles bound roles and Petit Planet Chronicle requests. Building on it kept signing and upstream identity handling in one place for the initial private and hosted MCP. That remains the rationale for the current Python implementation.

**Revised scope, 12 December 2026:** this choice does not make Python or a remotely running backend a dependency of the native app. Wolf explicitly selected a complete phone-contained community product, including a rewrite where needed. Port its integrations and useful behavior into a Swift core instead of embedding Python or operating a bridge. The earlier argument against a second runtime is superseded for the native distribution because it would otherwise contradict the selected product.

### Contain the public native product on the phone

**Decision:** SwiftUI, a Swift companion core and an in-process MCP server/client; direct source requests, local account custody and local history. Preserve the existing private and hosted MCP as separate distribution paths.

**Why:** ordinary players should install an App Store app and use their own planet without configuring infrastructure. A native interface attached to our hosted backend would not satisfy Wolf’s requested product boundary.

**Consequence:** source authentication and acquisition must be implemented on iOS, including the behavior currently supplied by the desktop collector. Hosted-MCP completion is not a prerequisite for native delivery.

**Source:** Wolf’s 12 December 2026 product correction, preserved in [Vision](VISION.md), and the selected [native architecture](ios-companion.md).

### Keep the complete tool catalogue available

**Decision:** use model-directed tool-ID selection, schema loading and discovery/expansion when the selected model benefits from it. Do not impose a permanent small tool set.

**Why:** Wolf explicitly proposed a small selection call followed by the main call with the selected tools. Context management should preserve capability rather than redefine it.

**Consequence:** the main conversation can acquire additional tools and complete multi-domain tasks. Models that can use the full relevant catalogue need not run an unnecessary selector.

**Source:** Wolf’s 12 December correction and the tool-selection design in [the native companion](ios-companion.md#complete-tools-with-model-directed-selection).

### Make local inference the default and cloud models a choice

**Decision:** support Apple on-device first, optional Apple Private Cloud Compute, and user-funded OpenAI and Claude access. Support provider-authorized subscription login where a real native integration contract exists.

**Why:** Wolf wants a privacy-aware community app with a useful default and advanced users’ choice of larger models. Keeping the core on the phone does not require prohibiting optional remote inference.

**Consequence:** tools and private storage stay local; selected prompt/history/tool results may go to the explicitly chosen model provider. OpenAI’s native ChatGPT-plan route needs the applicable authorization. Current Claude Linked Billing is not consumer subscription login and requires a backend, so it is not the selected native route.

**Source:** Wolf’s 12 December correction and the current primary-source qualifications in [model providers](ios-companion.md#model-providers-and-access).

### Keep planet and galaxy names with the reading

On 15 December 2026 Wolf chose to include both names in the journal, personal exports and on-device assistant. They help players recognize the right planet and follow a rename across devices. The UID and region still identify the timeline. Planet Journal removes those two profile fields when preparing readings for cloud chat. That choice keeps the convenience of asking for a name offline without adding it to data sent to a provider. The [saved data guide](planet-journal/saved-data.md) explains what remains visible.

### Let a player start by talking

On 27 December 2026 the Petit Planet Lead selected conversation-first help for the assistant servers. A new player who asked what to do first was told to set up a collector, and counts or sale questions stalled without a connected planet or live market. The selected outcome is that a player can begin with nothing but a conversation and find it still there next time, with a collector as an optional later step that adds live readings.

The servers now answer from counts said in chat without saving them, rank sales by the catalogue's normal prices with a plain caveat when no market reading exists, and keep a planet the player names. A told planet is keyed by the UID and game server the player gives, so a later collector reading joins the same planet instead of creating a second one. It carries no reading date or profile. A name-only planet was not chosen because nothing could join it to a later reading. The [source coverage](source-coverage.md) table states the current limits, including the region mapping and personal backups.

### Hand a made book over through the owner's session

On 28 December 2026 the Petit Planet Lead asked for a book a player can keep from any assistant, with the file really reaching the player on both servers and only its owner able to fetch it on the hosted one. Hosts differ. Claude implements the MCP Apps `ui/download-file` request. ChatGPT documents no way for a server to hand the user a generated file. The book card therefore collects the file through an app-only tool on the player's own authenticated connection and asks the host to save it. In a host that can only open links, it makes a single-use link that expires after ten minutes. On the private origin that link sits behind the same Access sign-in. On the hosted server the link itself is the credential, because a browser carries no workspace token. The stdio companion also writes the file beside the journal on the player's computer.

Made files stay in memory for half an hour and are never stored, so no copy of a book stays behind in the workspace. Rendering again from saved state was the alternative. It would need either stored books or a signed request that anyone holding the link could replay. The cost is that a restart forgets unfinished handovers, and a hosted deployment with several instances would have to route the card back to the same one.

A cold review the same day changed how the handover is guarded, without changing the design. A link check that sends HEAD no longer spends the single-use link, because on the hosted server that link is the only credential. The file's handle now goes to the card alone, in the result's metadata, so the claim that assistants never see the link holds in a client that ignores the card's app-only visibility. The cost is that a player whose app shows no card cannot be handed the file through the assistant on the hosted server. The assistant is told to say so plainly. On the private origin the answer carries one Access-guarded link instead, which opens nothing without the player's own sign-in. Files are made one at a time, because a picture near the size limit measured about half a gigabyte while it was decoded and the host is shared. A request waits its turn. A page taken back while a file is being made keeps that file from being shelved, so taking a page back always counts.

### Make a postcard's pictures new copies

On 28 December 2026 the Petit Planet Lead asked that a postcard carry no hidden picture data, because an original photo can hold where and when it was taken and a postcard goes to a friend. The phone already prepares postcard pictures as new copies. The servers now do the same: decode, turn the picture upright, shrink it to 1,200 pixels on a side, convert its colours to sRGB and write a new JPEG at the phone's quality. Pillow does this. Removing the metadata segments from the original was the alternative. It needs no dependency, but a sideways photo cannot be turned upright without keeping its orientation tag, and the postcard would still be a 20 MB file. A book keeps the player's originals, and the guide and the book card say they can carry that data.

Both servers choose a book's pages and check its size from the stored picture sizes, then read only the chosen originals. Each player also has their own share of the waiting space, and a full shelf asks the newcomer to wait rather than discarding another player's file.

### Speak the player's language, starting with German

On 28 December 2026 Wolf chose German as the app's second language because he can judge it himself, and asked for clean support for several languages so the large ones can follow. The app, its extensions and the shared Swift code therefore carry a table per language, and an offline check reports texts without a translation. The app's language and the game's language are separate choices, because a player may play in English and read German.

What a player reads and what a tool returns are two wordings of one result. Tool replies, saved data and exports keep their stable English, so assistants, card files and earlier journals continue to work. Translating those replies afterwards was the alternative. It would have needed a model or a sentence parser, and either could change a number or a caveat. The cost is that each planner words its result once for tools and once for the player. A change to the journal runs once and is worded from what it saved.

[Localizing Dear Little Planet](ios-localization.md) explains how to add a language.

### Give Planet Journal a face

The first sunrise over an open journal caught the mood, but Wolf wanted a cuter connection to the planet. He chose Sprout with the wider orbit. The ring makes the smiling sunrise read as a little planet even at Home Screen size. The [drawing](../brand/bundle/planet-journal/assets/icon-application/universal.svg) is original to the companion and uses no game artwork.

### Name the companion Dear Little Planet

On 16 December 2026 Wolf chose **Dear Little Planet** as the public brand and **Dear Planet** as the Home Screen name. The previous working name Planet Journal described a feature; the new name gives the whole companion an affectionate identity, like a letter to a player's own world. Planet & Page was a close alternative with a strong planet-and-book metaphor, but Wolf preferred the personality of Dear Little Planet. The name belongs to the practical companion and its living journal together, not just memory or AI chat.

The [identity and voice](BRANDING.md) preserves the selected name, positioning, product vocabulary, Sprout's separate voice and app and website copy direction. It does not change the existing technical MCP interface, current package or asset coordinates, signing identity, supported capabilities or public release standing. Carry the visible rename across the product deliberately, with a rendered short-name check and ordinary publication qualification.

### Keep the bag in step with what happened, and tell the week without inventing it

On 28 December 2026 real play questions showed two gaps: the server only accepted absolute counts, so an assistant had to ask a player for the total before adding three pumpkins, and no single answer brought together a week of saved pages, gifts, cooking, donations, discoveries and goals.

A bag change is relative to the saved count and never guesses one. An uncounted stack stays unknown, a use below zero is not saved, and a retry is safe through the assistant's `change_id`. Taking a change back restores only stacks nothing has touched since, because a later count is better evidence than an undo. Names match exactly or by their other number; a near match stays a question, since a wrong stack would silently corrupt the bag.

The week states for every entry whether the player said when it happened or the journal only wrote it down, and says what was never saved. Goals had no finish date, so the journal now records one when a goal is finished. Earlier finished goals stay undated and are not placed in a stretch.
