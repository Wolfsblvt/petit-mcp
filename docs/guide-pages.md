# Building a guide page

## Meaning

The app's guide pages share the journal's look: a native list on dotted paper under a small piece of night sky, section headings in the journal's handwriting, one honey note for the answer and one honey button for the main action. In the dark appearance the paper becomes the night sky and the ink becomes paper. This note says how a page is put together from the shared blocks in [`products/ios/App/GuidePage.swift`](../products/ios/App/GuidePage.swift), so a new page follows without another design round.

Every page a player opens to look something up or plan a visit is built this way. The journal, Today, the Market room with its bag and price pages, the play plan with its collection notes, settings, sign-in, and every sheet or share form keep their own look.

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

A page that reads as a column of text and cards, such as the game calendar, takes `GuideReadingPage` in place of its `ScrollView`. A page shown beside the list it was chosen from, as a Neighbor's page is on iPad, takes `besideIndex: true` and leaves the title bar to that list.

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
| `GuidePagePalette` | a colour a row sets itself | Use `ink` where a row used `.primary` as a tint. Text marked `.secondary` already resolves to the quiet ink. A row that sets its own `listRowBackground` uses `slip`, or `mark` when selected. |

`GuideLook` switches the two-by-two conditions and the row stamps off in one place each. No page changes when either goes.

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
