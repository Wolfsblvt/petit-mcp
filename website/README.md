# Dear Little Planet website

## Meaning

This Astro component builds the homepage, player guide, support, and privacy and data preview for Dear Little Planet. It uses the project’s approved Sprout artwork and synthetic simulator screenshots. The preview has no public hostname, account signup, or App Store link. All pages are marked `noindex`.

Run `npm ci` in this directory, then `npm run dev` for a local preview. Run `npm run build` for the static output in `../artifacts/site/` and `npm run preview` to serve that output. For the selected language and product promise, see [Identity and voice](../docs/BRANDING.md).

## Edit the player guide

Edit the [player Markdown files](../docs/planet-journal/) for both GitHub and the website. Keep their published paths and heading IDs because the app and MCP servers link to them. [Chapters](src/guide/chapters.js) maps the start of each website chapter to a heading and orders the topics in the index. The build renders the rest of the text up to the next chapter and resolves guide links to the chapter that contains the target heading.
