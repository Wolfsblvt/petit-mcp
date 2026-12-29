# Building a guide page

## Meaning

The app's guide pages share the journal's look: a native list on dotted paper under a small piece of night sky, section headings in the journal's handwriting, one honey note for the answer and one honey button for the main action. In the dark appearance the paper becomes the night sky and the ink becomes paper. This note says how a page is put together from the shared blocks in [`products/ios/App/GuidePage.swift`](../products/ios/App/GuidePage.swift), so a new page follows without another design round.

Every page a player opens to look something up or plan a visit is built this way. The working rooms of the book, which are the journal, the play plan, the Market and the pages they open, stand on the same ground without the sky card. [A room is a list on the same ground](#a-room-is-a-list-on-the-same-ground) says how. Ask Sprout stands on the same ground too, with Sprout's hello on a slip of paper. [Ask is a conversation on the same ground](#ask-is-a-conversation-on-the-same-ground) says what it takes from the look and what it leaves. Today, the Orbit home, sign-in, and the sheets and share forms that come up over a page keep their own look.

## A page is a list with a kind and a title

Replace the page's `List` or `Form` and its `.navigationTitle` with `GuidePage`. Everything else stays where it was: sections, rows, `.searchable`, `.task`, sheets, toolbar items.

```swift
GuidePage(.gallery, title: "Omni-Gallery") {
    Section {
        GuideAnswer("3 marked donated · 2 marked not donated") {
            Text("Other creatures remain unknown.").font(.footnote)
        }
        ForEach(reports) { … }
    } header: {
        GuideHeading("My donation reports")
    }
    GuideSection("Find a creature to mark") { … }
    NavigationLink { MuseumCatchTripView(…) } label: {
        GuideLinkLabel("Plan a catch trip", symbol: "fish")
    }
}
```

`GuidePage` draws the sky card, the paper ground, the ink and the tint, and sets the navigation title itself. On iPad it also keeps the rows in their reading column, so drop the page’s own `.tabletReadingWidth()`. Don't set `.navigationTitle` or the title display mode on the page again.

A page that reads as a column of text and cards, such as the game calendar, takes `GuideReadingPage` in place of its `ScrollView`. What belongs together there stands on one `GuidePaper { … }` with a `Divider()` between its rows, and a link or a button on it is a `GuidePaperRow("…")`. A page shown beside the list it was chosen from, as a Neighbor's page is on iPad, takes `besideIndex: true` and leaves the title bar to that list.

The kind chooses the stamp on the sky card, which is how a player tells the pages apart. The kinds follow the Almanac's shelves: `.tonight` and `.voyage` under the late sky, `.cooking`, `.neighbors`, `.growing`, `.season`, `.daily`, `.catching`, `.gallery`, `.collecting`, `.shopping`, `.making`, `.reference`. A new family of pages gets a new case with its SF Symbol in `GuidePageKind`.

## The blocks

| Block | Use it for | Rule |
| --- | --- | --- |
| `GuideSection("…") { rows }` | a section with a heading | The short form of a `Section` with a `GuideHeading`. It takes a `footer:` too. |
| `GuideHeading("…")` | a header that `GuideSection` can't write, or a heading on a reading page | Words only. A heading that carries a count or a range takes `figures: true` and stays in the system typeface. |
| `GuideAnswer("…") { details }` | the line that answers the page's question, with what qualifies it | At most one per page, as the first row of its section. A page that has no answer yet, such as a search before searching, has none. |
| `GuideMainButtonStyle()` | the one action that produces the answer, such as **Search recipes** | One per page. Every other button stays plain and takes the page's tint. |
| `GuideLinkLabel("…", symbol:)` | a link to another page | Links sit below the answer, so the question comes first. |
| `GuideFactLine(line, money:)` | a planner's line whose facts are joined by “ · ” | The first fact is the name. The second stands apart as the price when it names the currency. Nothing is reordered, and VoiceOver reads the line as one sentence. |
| `GuideConditions { GuideCondition(…) }` | the choices that set the question, where leaving one open is a choice | Two by two, so the answer starts higher. One ordinary picker row each at accessibility sizes. |
| `GuideStampedRow(mark, spoken:) { row }` | a row that is still needed, has no mark yet or is already there | The stamps differ in sign and outline as well as colour. `spoken` is what VoiceOver says, such as the group's heading. |
| `GuideStamp(symbol:, size:)` | a row that opens a guide page and shows what that page is for | The honey stamp of the page's sky card, smaller. Use the symbol of the page's `GuidePageKind`, and let the stamp step aside at accessibility sizes. |
| `GuidePaperDots()` | a card drawn as a journal page on the sky | The dot grid of the day ground. The card sets `OrbitPalette.paper` and the fixed ink itself. |
| `GuidePagePalette` | a colour a row sets itself | Use `ink` where a row used `.primary` as a tint. Text marked `.secondary` already resolves to the quiet ink. A row that sets its own `listRowBackground` uses `slip`, or `chosen` when selected. |

`GuideLook` switches the two-by-two conditions, the row stamps, the look of the rooms and the ground behind the rooms off in one place each. No page changes when one goes.

## A room is a list on the same ground

A room is a place where a player works through a long list: the journal, the play plan, the Market, the Almanac, a planet's page, and every page one of them pushes. It takes the guide pages' ground, slips, ink and tint, and nothing else. It has no sky card, because the book already shows the sky around it. It keeps its own title bar, search field, toolbar, swipe actions and selection.

Replace the room's `List` or `Form` with `GuideRoom`. Nothing else in the file moves.

```swift
GuideRoom(readingColumn: true) {
    GuideSection("Ideas") {
        ForEach(ideas) { page in
            Button { open(page) } label: { IdeaPageLabel(page: page).guideRoomInk() }
                .guideRoomRow(chosen: reading == page.id)
        }
    }
}
.navigationTitle("My journal")
```

| Part | Use it for | Rule |
| --- | --- | --- |
| `GuideRoom { rows }` | the room's list | By day the rows are slips on dotted paper. In the dark appearance, and everywhere inside the book, they are slips on the night sky. |
| `readingColumn: true` | a room that had `.tabletReadingWidth()` | The rows keep their reading column on iPad and the ground reaches the edges. Drop the room's own `.tabletReadingWidth()`. |
| `plain:` | a list that is a room only some of the time | `true` gives the plain list. The Almanac passes it while it is the phone's cover, a screenshot review while it is a sheet. |
| `underOwnSky:` | a room that brings its own sky, as the sample planet wears the opening screen's | The room keeps its ink, tint and headings and leaves the ground to that sky. Its rows take `GuidePagePalette.skySlip`, because the night slip has the sky's own blue and would vanish on it. The page sets the night appearance itself. |
| `.guideRoomGround()` | what stands around the list: a picker above it, the page beside it on iPad, the line shown while it loads | It draws the ground and sets no colours. |
| `.guideRoomTint()`, `.guideRoomInk()` | a control or a line of words that stands beside the list | The rows inside the list need neither. |
| `.guideRoomRow(chosen:)` | a row that can be the chosen one | The chosen row takes a solid honey slip. Don't give such a row a `listRowBackground` of `nil`, which would take its slip away. |
| `.guideRoomMainButton()` | the one filled button of a room | The system's filled button writes white on the tint, and the tint is honey at night. |

What keeps a room quick to work in:

- Contrast, reading speed, selection, swipe actions, search and tap targets come before atmosphere. A room gets no decoration that a guide page doesn't have, and less of it.
- Headings take `GuideSection` and `GuideHeading`, as on a guide page. A heading that carries a count, or a name the player typed, takes `figures: true`.
- The ink and the tint are set on the rows and not on the list, because a sheet takes the colours of the view that presents it. A sheet attached to the list keeps the system's colours. Attach a room's sheets to the list or outside it, not to a row.
- A page pushed from a room is a room. A form, a picker or a share form that comes up as a sheet stays plain, as over a guide page.
- The journal page is the one exception. It is the page itself, and on the phone it only ever comes up over the list, so it is a room there too.
- A row that draws its own card in fixed colours, as a greeting card or a widget preview does, sets its own text colour as well. The room's ink follows the appearance and the card does not.
- `GuideLook.rooms` set to `false` gives every room its plain list back. The guide pages keep their look.
- `GuideLook.roomGround` set to `false` is the step in between. The rooms keep their slips, ink and tint, and inside the book they stand on the book's own blue panel in place of the night ground.

## The sample planet shows the app before it lists the tools

The sample planet is a room under the opening screen's sky. Its parts are in [`SamplePlanetPage.swift`](../products/ios/App/SamplePlanetPage.swift), and `PlanetTimeline` arranges them. A player's own planet page keeps its own order.

- The page opens with the planet's name in the opening screen's salutation and one line that says the planet is made up and nothing is kept.
- A journal page, a Neighbor with a gift they like and a dish come first. Each opens the real page filled with the sample: the journal's page view, the Neighbor's gift page and the dish's cooking page.
- The journal page is shown and never stored. `MemoryPage.shownOnly` makes it, and `ShownOnlyJournalPage` shows it with a picture drawn in code. The sample has no journal of its own on the device.
- **Try a 15-minute visit** is the one honey button. The two ways to a planet of one's own follow it, as on the opening screen. Both leave the sample.
- Every tool follows in the Almanac's groups. A plan or checklist the visitor makes leads the page, and an entry they want joins **Collect**. Reading differences and saved readings close the page.
- A made-up dish leads on. Its cooking page ends with **Look up any dish**, which searches every dish in the game, and with the way to the Almanac, whose guides work without a planet.

## Ask is a conversation on the same ground

Ask Sprout is a scrolling conversation over a text field, not a list, so it takes the look in parts. The parts are in `SproutHello.swift`.

- `sproutAskGround()` puts the room's ground behind the conversation and the field.
- An empty conversation opens with `SproutHello`: Sprout's mark, one handwritten line, one sentence, and a `GuidePaper` slip whose rows are the questions that stand ready. The first row is the offline answer the page always had. It keeps its label and opens the same sheet. `SproutRowButtonStyle` draws a button as such a row.
- Words take the ink: `sproutAskInk()` on a line that presents no sheet, and `onPaper: true` on a `JournalMessageRow` for a message's speaker and text.
- Controls in the conversation keep the system's tint. A message, its recalled pages, its price advice and the picture row under the field each present their own sheets from inside, and a sheet takes the colours of the view that presents it. Moving those sheets out to the page would let the conversation take the journal's tint as well.
- The list behind **What is sent** is a plain sheet attached to the page.
- `GuideLook.ask` set to `false` takes the ground and the ink away again. Sprout's hello keeps its slip.

## What keeps a page fast to read

- Handwriting is for headings. An amount, a price, a time or a date is never handwritten.
- Rows keep the system typeface and their existing wording. Converting a page changes no text and nothing that is saved.
- A literal such as `GuideHeading("Bond")` is a key for the string catalogue, as it is for `Text`. A name that is already in the player's language goes in as a `String` value.
- Text that is a third longer has to fit: titles, headings, link names and the main button all wrap. Apart from `GuideConditions`, don't put two controls side by side in a row to save height.
- Nothing extra is needed for large text. At accessibility sizes the planet, the link glyphs and the row stamps step aside, the conditions take one row each, and the title keeps the full width.
- A sheet or a share form that comes up over a page stays a plain form. A page that also appears as a sheet, as Daily tasks does for a screenshot review, chooses a plain `List` there.
- Catalogue artwork appears only in rows whose data already carries a catalogue icon. Don't add other game artwork.
- A section shared with a page that is still plain needs no second version. The blocks draw that page's ordinary heading, picker rows and unstamped rows there.

## What the pages taught

- When a filter or a sort stands between the choices and the answer, it moves below the answer. On “What can I catch?” the two switches follow the honey note.
- A journey that drives a picker by its row, as the creature outing's location does, keeps ordinary picker rows until that journey is changed with it.
- Under a clock that redraws the page, as on Neighbor chats, `GuidePage` goes inside the `TimelineView` in the list's place.
