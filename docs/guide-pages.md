# Building a guide page

## Meaning

The app's guide pages share the journal's look: a native list on dotted paper under a small piece of night sky, section headings in the journal's handwriting, one honey note for the answer and one honey button for the main action. In the dark appearance the paper becomes the night sky and the ink becomes paper. This note says how a page is put together from the shared blocks in [`products/ios/App/GuidePage.swift`](../products/ios/App/GuidePage.swift), so a page can be converted without another design round.

The recipe guide with its sub-pages and the Omni-Gallery with its catch trip are built this way. The other guide pages are still plain lists.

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
    NavigationLink { MuseumCatchTripView(…) } label: {
        GuideLinkLabel("Plan a catch trip", symbol: "fish")
    }
}
```

`GuidePage` draws the sky card, the paper ground, the ink and the tint, and sets the navigation title itself. On iPad it also keeps the rows in their reading column, so drop the page’s own `.tabletReadingWidth()`. Don't set `.navigationTitle` or the title display mode on the page again.

The kind chooses the stamp on the sky card, which is how a player tells the pages apart: `.cooking`, `.catching`, `.shopping`, `.tonight`, `.gallery`. A new family of pages gets a new case with its SF Symbol in `GuidePageKind`. `.tonight` sits under the late sky.

## The blocks

| Block | Use it for | Rule |
| --- | --- | --- |
| `GuideHeading("…")` | every section header | Words only. A heading that carries a count or a range takes `figures: true` and stays in the system typeface. |
| `GuideAnswer("…") { details }` | the line that answers the page's question, with what qualifies it | At most one per page, as the first row of its section. A page that has no answer yet, such as a search before searching, has none. |
| `GuideMainButtonStyle()` | the one action that produces the answer, such as **Search recipes** | One per page. Every other button stays plain and takes the page's tint. |
| `GuideLinkLabel("…", symbol:)` | a link to another page | Links sit below the answer, so the question comes first. |
| `GuidePagePalette` | a colour a row sets itself | Use `ink` where a row used `.primary` as a tint. Text marked `.secondary` already resolves to the quiet ink. |

## What keeps a page fast to read

- Handwriting is for headings. An amount, a price, a time or a date is never handwritten.
- Rows keep the system typeface and their existing wording. Converting a page changes no text and nothing that is saved.
- Text that is a third longer has to fit: titles, headings, link names and the main button all wrap. Don't put two controls side by side in a row to save height.
- Nothing extra is needed for large text. At accessibility sizes the planet and the link glyphs step aside and the title keeps the full width.
- A sheet or a share form that comes up over a page stays a plain form.
- Catalogue artwork appears only in rows whose data already carries a catalogue icon. Don't add other game artwork.
- A section shared with a page that is still plain needs no second version. `GuideHeading` draws that page's ordinary heading there.

## The three pages designed but not yet built

| Page | Kind | Answer note | Main button |
| --- | --- | --- | --- |
| What can I catch? | `.catching` | the count of matching creatures, with the still needed / no mark / already yours line as its detail | none; the choices answer as they change |
| Where do I buy it? | `.shopping` | the count of matching offers, with the amount entered as its detail | **Show offers** |
| Earn Dough tonight | `.tonight` | the guidance line above the plan, with the conditions and the unknowns as its details | none; **Conditions and counts** stays a plain disclosure |

On all three, the long explanatory footers stay section footers and the links to other pages move into one section at the end.
