import { chapters, translations } from "./chapters.js";
import firstVisitImage from "../../../docs/images/iphone-first-visit.png";
import samplePlanetImage from "../../../docs/images/iphone-sample-planet.png";

const sources = import.meta.glob("../../../docs/planet-journal/**/*.md", { eager: true });
const repositoryDocs = "https://github.com/Wolfsblvt/petit-mcp/blob/main/docs/";
const docsRoot = "https://docs.invalid/";
const guideRoot = `${docsRoot}planet-journal/`;
const images = {
  "../images/iphone-first-visit.png": firstVisitImage.src,
  "../images/iphone-sample-planet.png": samplePlanetImage.src,
};

function routeFor(slug) {
  return slug === "privacy" || slug === "support" ? `/${slug}/` : `/guide/${slug}/`;
}

// Use Astro's compiled Markdown and heading IDs. The source stays readable on
// GitHub, and fragments on the site follow the section even when it moves.
const locations = new Map();
const pages = Object.entries(chapters).flatMap(([file, entries]) => {
  const source = sources[`../../../docs/planet-journal/${file}`];
  const headings = source.getHeadings();
  const starts = entries.map(([anchor]) => {
    const index = headings.findIndex(({ slug }) => slug === anchor);
    if (index < 0) throw new Error(`Guide chapter heading missing: ${file}#${anchor}`);
    return index;
  });
  if (starts[0] !== 2 || starts.some((start, index) => index > 0 && start <= starts[index - 1])) {
    throw new Error(`Guide chapter headings are out of order in ${file}`);
  }

  return entries.map(([, slug, title], index) => {
    const first = index === 0;
    const sections = headings.slice(first ? 1 : starts[index], starts[index + 1]);
    const href = routeFor(slug);
    if (first) locations.set(file, href);
    for (const section of sections) locations.set(`${file}#${section.slug}`, `${href}#${section.slug}`);
    return { file, slug, title, href, source, sections, language: "en", end: headings[starts[index + 1]] };
  });
});

for (const [language, { pages: translated }] of Object.entries(translations)) {
  for (const [name, [slug, title]] of Object.entries(translated)) {
    const file = `${language}/${name}`;
    const source = sources[`../../../docs/planet-journal/${file}`];
    const sections = source.getHeadings().slice(1);
    const href = `/${language}${routeFor(slug)}`;
    locations.set(file, href);
    for (const section of sections) locations.set(`${file}#${section.slug}`, `${href}#${section.slug}`);
    pages.push({ file, slug, title, href, source, sections, language });
  }
}

export const guidePages = pages.filter(({ href }) => href.startsWith("/guide/"));

function siteLink(file, url) {
  if (images[url]) return images[url];
  // Links are relative to their own file, and a translation lives one folder deeper.
  const full = new URL(url, guideRoot + file).href;
  if (!full.startsWith(docsRoot)) return url;
  if (!full.startsWith(guideRoot)) return repositoryDocs + full.slice(docsRoot.length);
  const target = decodeURI(full.slice(guideRoot.length));
  if (!locations.has(target)) throw new Error(`Unresolved guide link in ${file}: ${url}`);
  return locations.get(target);
}

function headingPosition(html, { depth, slug }) {
  const position = html.indexOf(`<h${depth} id="${slug}"`);
  if (position < 0) throw new Error(`Compiled guide heading missing: ${slug}`);
  return position;
}

export async function renderChapter(page) {
  const compiled = await page.source.compiledContent();
  const end = page.end ? headingPosition(compiled, page.end) : compiled.length;
  const firstHeading = page.sections.find(({ slug }) => slug !== "meaning");
  const titleId = firstHeading.text === page.title ? firstHeading.slug : "chapter-title";
  let hasParent = false;
  const headings = [];
  // A translation opens with its introduction right under the title.
  const opening = firstHeading === page.sections[0] && page.language !== "en"
    ? `<div class="chapter-intro">${compiled.slice(compiled.indexOf("</h1>") + 5, headingPosition(compiled, firstHeading))}</div>` : "";
  const body = opening + page.sections.map((section, index) => {
    const next = page.sections[index + 1];
    const block = compiled.slice(headingPosition(compiled, section), next ? headingPosition(compiled, next) : end);
    if (section.slug === "meaning") {
      return `<div id="meaning" class="chapter-intro">${block.slice(block.indexOf("</h2>") + 5)}</div>`;
    }
    if (section.slug === titleId) {
      return block.slice(block.indexOf(`</h${section.depth}>`) + 5);
    }

    // A subsection that starts its own page becomes a top-level section there.
    if (section.depth === 2) hasParent = true;
    const level = section.depth === 3 && hasParent ? 3 : 2;
    headings.push(section);
    return block.replace(/^<h[23]\b/, `<h${level}`).replace(/<\/h[23]>/, `</h${level}>`);
  }).join("");
  const html = body.replace(/\b(href|src)="([^"]*)"/g, (_, attribute, url) => `${attribute}="${siteLink(page.file, url)}"`);

  return { html, headings, titleId };
}

export function getChapter(slug, language = "en") {
  const page = pages.find((candidate) => candidate.slug === slug && candidate.language === language);
  if (!page) throw new Error(`Unknown guide page: ${language} ${slug}`);
  return page;
}

/** The same page in every language it exists in, English first. */
export function languagesOf(slug) {
  return pages.filter((page) => page.slug === slug).map(({ language, href }) => ({ language, href }));
}
