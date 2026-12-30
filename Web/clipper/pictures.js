// Which pictures of a page belong to its article (docs/10, #1586): the address and size of a picture, the main picture
// when it is outside the element with the text, and advertising blocks. General rules only, no names of sites.

import { LIMITS } from "./article.js";

/** The widest picture taken from a set, in pixels: enough for a note on a big screen. */
const WIDEST = 2000;

/** How many pictures of a page are looked at as its main one. */
const MOST = 200;

/** `value` as an `http(s)` address, else `null`. */
export function webAddress(value, base) {
  if (!value) return null;
  try {
    const url = new URL(value, base);
    if (url.protocol !== "http:" && url.protocol !== "https:") return null;
    return url.href;
  } catch {
    return null;
  }
}

/**
 * The biggest picture of a `srcset` by its width or density, of widths over `WIDEST` the smallest one. Read word by
 * word: a page can make it very long.
 */
export function largest(srcset, base) {
  let best = null;
  let address = null;
  const take = (size) => {
    const url = address && webAddress(address, base);
    if (url && (!best || size > best.size)) best = { url, size };
    address = null;
  };
  for (const word of (srcset ?? "").slice(0, 20000).split(/\s+/)) {
    const size = address && /^([\d.]+)([xw])(?:,|$)/.exec(word);
    if (size) take(size[2] === "w" && Number(size[1]) > WIDEST ? 1 / Number(size[1]) : Number(size[1]));
    else take(1);
    const rest = (size ? word.slice(size[0].length) : word).replace(/^,+/, "");
    if (!rest) continue;
    address = rest;
    if (rest.endsWith(",")) {
      address = rest.slice(0, -1);
      take(1);
    }
  }
  take(1);
  return best?.url ?? null;
}

const LAZY_SETS = ["data-srcset", "data-lazy-srcset"];
const LAZY = ["data-src", "data-lazy-src", "data-original"];
const FILE = /\.(?:jpe?g|png|webp|avif|gif|heic)$/i;
const HAS_FILE = /\.(?:jpe?g|png|webp|avif|gif|heic)\b/i;

/** Whether `value` of an attribute is the address of a picture or a set of them, not a text or data. */
function namesPicture(value) {
  const [address, size] = value.trim().split(/\s+/, 2);
  return HAS_FILE.test(address) && !/["'{}]/.test(address) && (!size || /^[\d.]+[xw],?$/.test(size));
}

/** A set of more than one picture, which no page makes of a placeholder. */
const SEVERAL = /\s[\d.]+[xw]\s*,\s*\S/;
const PLACEHOLDER = /[/_.,:-](?:blank|blur(?:red)?|placeholder|spacer|transparent|pixel|lqip|loading|loader|1x1)(?=[/_.,:?-]|\d|$)/i;

/** Whether `address` says that its picture only holds the place of another one, by its name or its tiny width. */
function isPlaceholder(address) {
  const width = /[?&/,](?:w|width)[=_-](\d+)/i.exec(address)?.[1];
  return PLACEHOLDER.test(address) || (width !== undefined && Number(width) <= 64);
}

/** The formats the app stores; a browser passes over a source in a format it does not know. */
const FORMATS = /^\s*image\/(?:jpe?g|png|gif|webp|avif|hei[cf]|svg\+xml)\s*(?:;|$)/i;
const isKnown = (source) => !source.getAttribute("type") || FORMATS.test(source.getAttribute("type"));

/** Whether the page would take its picture from `source` now: a source may be only for print or for another width. */
function isForScreen(source) {
  const media = source.getAttribute("media");
  return !media || globalThis.matchMedia?.(media.slice(0, 1000)).matches !== false;
}

/**
 * The address of `image`. The page may give it in the set, a lazy-loading attribute, `src` or the sources of its
 * `picture`, with a placeholder in the others: the first one in the order below that is no placeholder is taken.
 */
export function pictureAddress(image, base) {
  const read = (name) => {
    const value = image.getAttribute(name);
    return value && value.length <= LIMITS.attribute ? webAddress(value, base) : null;
  };
  const isReal = (address) => address && !isPlaceholder(address);
  const sets = (element, names) => names.map((name) => largest(element.getAttribute(name), base));
  const picture = image.parentNode?.nodeName === "PICTURE" ? Array.from(image.parentNode.children) : [];
  const every = picture.filter((element) => element.nodeName === "SOURCE" && isKnown(element)).slice(0, 20);
  const sources = every.filter(isForScreen);
  const plain = read("src");
  const isLazy = /lazy/i.test(image.getAttribute("class"));
  const all = LAZY.map(read);
  if (!all.some(isReal) && (isLazy || !isReal(plain))) {
    // Every library has its own attribute: one that holds the address of a picture, or a set of them.
    for (const { name, value } of Array.from(image.attributes)) {
      if (name.startsWith("data-") && value.length <= LIMITS.attribute && namesPicture(value)) all.push(largest(value, base));
    }
  }
  const lazy = all.find(isReal);
  const isLazyFirst = lazy && (isLazy || HAS_FILE.test(lazy)) && !SEVERAL.test(image.getAttribute("srcset"));
  const addresses = [
    ...sets(image, LAZY_SETS),
    ...sources.flatMap((source) => sets(source, LAZY_SETS)),
    isLazyFirst ? lazy : null,
    ...sets(image, ["srcset"]),
    ...sources.flatMap((source) => sets(source, ["srcset"])),
    plain,
    ...all,
    ...every.flatMap((source) => sets(source, [...LAZY_SETS, "srcset"])),
  ];
  return addresses.find(isReal) ?? addresses.find(Boolean) ?? null;
}

/** Gives every picture of `copy` its address as a plain `src`, so that the reader neither drops nor changes it. */
export function settlePictures(copy, base) {
  for (const image of copy.querySelectorAll("img")) {
    const address = pictureAddress(image, base);
    if (!address) continue;
    for (const { name } of Array.from(image.attributes)) {
      if (name === "srcset" || name.startsWith("data-")) image.removeAttribute(name);
    }
    if (image.parentNode?.nodeName === "PICTURE") {
      for (const source of image.parentNode.querySelectorAll("source")) source.remove();
    }
    image.setAttribute("src", address);
    const names = image.getAttribute("class");
    if (names) image.setAttribute("class", names.replace(/lazy/gi, "")); // Readability would search other attributes
  }
}

/** The `side` (width or height) `image` is drawn in, else the one it says, else `null`. */
function sideOf(image, side) {
  const drawn = side === "width" ? image.clientWidth : image.clientHeight;
  if (drawn > 0) return drawn;
  const said = Number.parseFloat(image.getAttribute(side));
  return said >= 0 && !/%\s*$/.test(image.getAttribute(side)) ? said : null;
}

const SIZING = new Set(
  "w h q s width height quality size fit crop auto format fm fl dpr resize strip ssl".split(" "),
);

/**
 * What stays of an address without the size of the picture and what a service does with it (a list with commas). Where
 * the path names no file, the parameters may be all that tells two pictures apart, so only plain sizes are left out.
 */
function identity(address) {
  const url = new URL(address);
  const path = url.pathname
    .replace(/\/(?:(?:w|h|width|height|size)[_-]?\d+|\d+x\d*)(?:,[^/]*)?(?=\/)/gi, "")
    .replace(/[-_]\d{2,4}x\d{2,4}(?=\.\w+$)/, "");
  const isSizing = FILE.test(path)
    ? ([name, value]) => SIZING.has(name) || value.includes(",")
    : ([name]) => /^(?:w|h|q|width|height|quality|dpr)$/.test(name);
  const kept = Array.from(url.searchParams).filter((parameter) => !isSizing(parameter));
  return `${url.host}${path}?${new URLSearchParams(kept)}`;
}

export function samePicture(one, other) {
  return identity(one) === identity(other);
}

/** A word of a class, an `id` or an address that says advertising. */
const AD = /^(?:ads?|adinfo|adchoices|adsbygoogle|adslot|adunit|aboutads|whythisad|adverts?|advertisements?|advertising|reklam[ay]|reklamni|werbung|publicite|publicidad)$/;

const words = (text) => text.toLowerCase().split(/[^a-z0-9]+/);
const named = (element) => words(`${element.getAttribute("class") ?? ""} ${element.id || ""}`.slice(0, 1000));

const OTHER_PARTS = new Set(["NAV", "ASIDE", "FOOTER", "BUTTON"]);
const OTHER_NAMES = new Set(
  "author authors avatar byline icon logo promo recommended related sidebar".split(" "),
);

/** Whether the page hides `element` itself. */
function isHidden(element) {
  const style = element.getAttribute("style") ?? "";
  const isStyled = /(?:display\s*:\s*none|visibility\s*:\s*hidden)/i.test(style.slice(0, LIMITS.attribute));
  return element.hasAttribute("hidden") || element.getAttribute("aria-hidden") === "true" || isStyled;
}

/** Whether `image` can be the main picture: nothing hidden, no advertisement, logo, icon, face of an author or picture of another article. */
function isMain(image, address, headline, isDeclared) {
  const width = sideOf(image, "width");
  const height = sideOf(image, "height");
  if ((width !== null && width < 200) || (height !== null && height < 100)) return false;
  if (/\.svg$/i.test(new URL(address).pathname)) return false;
  if (image.checkVisibility?.() === false) return false;
  let isShown = isDeclared || width >= 300;
  // What holds the headline too is a part of the page, its name says nothing about the picture.
  for (let node = image; node?.nodeType === 1 && !(headline && node.contains(headline)); node = node.parentNode) {
    if (OTHER_PARTS.has(node.nodeName) || isHidden(node)) return false;
    if (named(node).some((word) => OTHER_NAMES.has(word) || AD.test(word))) return false;
    if (node.nodeName === "FIGURE" || node.nodeName === "PICTURE") isShown = true;
    const link = node.nodeName === "A" && webAddress(node.getAttribute("href"), node.baseURI);
    if (!link) continue;
    const url = new URL(link);
    const page = new URL(node.baseURI);
    const isHere = url.host === page.host && url.pathname === page.pathname;
    if (!isHere && (url.pathname === "/" || (!isDeclared && !FILE.test(url.pathname)))) return false;
  }
  return isShown;
}

const letters = (text) => (text ?? "").replace(/\s+/g, " ").trim().toLowerCase();

/** The first longer text in `root`, by which the beginning of the article is found in the page. */
function firstText(root) {
  const walker = root.ownerDocument.createTreeWalker(root, 4);
  while (walker.nextNode()) {
    const text = walker.currentNode.data.trim();
    if (text.length >= 40) return text;
  }
  return null;
}

/**
 * The main picture of the page as `{image, address, isDeclared}`: the first one between the headline and the text of
 * the article, else the one the page names as its picture (`og:image`).
 */
function mainPicture(document, title, start) {
  const base = document.baseURI;
  const declared = Array.from(document.querySelectorAll('meta[property="og:image"], meta[name="twitter:image"]'))
    .slice(0, 4)
    .map((meta) => meta.getAttribute("content") ?? "")
    .map((value) => (value.length <= LIMITS.attribute ? webAddress(value, base) : null))
    .filter(Boolean);
  const onlyHeadline = document.querySelectorAll("h1").length === 1;
  const isHeadline = (element) => {
    if (element.nodeName !== "H1" && element.nodeName !== "H2") return false;
    const text = letters(element.textContent);
    if (!text) return false;
    return (element.nodeName === "H1" && onlyHeadline) || text === title || (text.length > 9 && title.includes(text));
  };
  let headline = null;
  let between = null;
  let named = null;
  let isBefore = start !== null;
  let count = 0;
  const walker = document.createTreeWalker(document.body, 5);
  while (count < MOST && walker.nextNode()) {
    const node = walker.currentNode;
    if (node.nodeType === 3) {
      if (headline && isBefore && node.data.trim() === start) isBefore = false;
      if (!isBefore && between) break;
    } else if (isBefore && isHeadline(node)) {
      headline = node;
      between = null;
    } else if (node.nodeName === "IMG") {
      count++;
      const address = pictureAddress(node, base);
      if (!address) continue;
      const isDeclared = declared.some((other) => samePicture(other, address));
      if (isBefore && headline && !between && isMain(node, address, headline, isDeclared)) {
        between = { image: node, address, isDeclared: false };
      }
      if (isDeclared && !named && isMain(node, address, headline, true)) named = { image: node, address, isDeclared: true };
    }
  }
  return isBefore ? named : (between ?? named);
}

/** Puts the main picture of the page before the text in `content`, unless it is there already. */
export function addMainPicture(document, content, title) {
  const start = firstText(content);
  const main = mainPicture(document, letters(title), start);
  if (!main) return;
  const owner = content.ownerDocument;
  const walker = owner.createTreeWalker(content, 5);
  const same = [];
  let isBefore = true;
  while (walker.nextNode()) {
    const node = walker.currentNode;
    if (node.nodeType === 3 && node.data.trim() === start) isBefore = false;
    if (node.nodeName !== "IMG") continue;
    const address = pictureAddress(node, document.baseURI);
    if (!address || !samePicture(address, main.address)) continue;
    if (isBefore || main.isDeclared) return;
    same.push(node);
  }
  let caption = main.image.closest("figure")?.querySelector("figcaption");
  for (const image of same) {
    const figure = image.closest("figure");
    image.remove();
    if (!figure || figure.querySelector("img, table, pre, video, audio, iframe, object, embed, math")) continue;
    // The figure goes only when nothing is lost with it: its caption is the one kept, or becomes it.
    const own = figure.querySelector("figcaption");
    if (letters(figure.textContent) !== letters(own?.textContent)) continue;
    if (own && caption && letters(own.textContent) !== letters(caption.textContent)) continue;
    caption ??= own;
    figure.remove();
  }
  const figure = owner.createElement("figure");
  const image = figure.appendChild(owner.createElement("img"));
  image.setAttribute("src", main.address);
  image.setAttribute("alt", (main.image.getAttribute("alt") ?? "").slice(0, LIMITS.attribute));
  if (caption) figure.append(owner.importNode(caption, true));
  content.prepend(figure);
}

const ABOUT_ADS = /^(?:no|has|have|with|without|hide|show|enabled|disabled|free)$/;

const TEXT_PARTS = new Set(
  "H1 H2 H3 H4 H5 H6 ARTICLE MAIN PRE TABLE BLOCKQUOTE FIGCAPTION UL OL DL MATH DETAILS".split(" "),
);

/**
 * Whether `element` is a box with no more than a label or a slogan. A heading, a list, a table and the like are of the
 * article, whatever the box is called. Stops soon, so a deep page takes no long time.
 */
function isAdBox(element) {
  if (!/^(?:DIV|ASIDE|SECTION|INS|.*-.*)$/.test(element.nodeName)) return false;
  const walker = element.ownerDocument.createTreeWalker(element, 5);
  let length = 0;
  for (let nodes = 0; walker.nextNode(); nodes++) {
    const node = walker.currentNode;
    if (nodes > 500 || TEXT_PARTS.has(node.nodeName.toUpperCase())) return false;
    const isText = node.nodeType === 3 && !/^(?:SCRIPT|STYLE|NOSCRIPT)$/.test(node.parentNode.nodeName);
    if (isText && (length += node.data.trim().length) > 100) return false;
  }
  return true;
}

/**
 * Removes advertising from `copy`, the copy of `document`: short blocks whose class or `id` says so, and icons that link
 * to a page about the advertisement.
 */
export function removeAds(document, copy) {
  const drawn = document.querySelectorAll("img");
  const icons = Array.from(copy.querySelectorAll("img")).filter((image, index) => {
    const width = drawn[index] ? sideOf(drawn[index], "width") : null;
    const address = pictureAddress(image, document.baseURI);
    return width === null ? address && /\.svg$/i.test(new URL(address).pathname) : width <= 64;
  });
  for (const icon of icons) {
    const link = icon.closest("a[href]");
    const address = link && webAddress(link.getAttribute("href").slice(0, LIMITS.attribute), document.baseURI);
    if (!address || link.textContent.trim() || link.querySelectorAll("img").length > 1) continue;
    const url = new URL(address);
    if (words(`${url.host} ${url.pathname}`).some((word) => AD.test(word))) link.remove();
  }
  for (const element of copy.querySelectorAll("body [class], body [id]")) {
    const names = named(element);
    if (names.some((word) => AD.test(word)) && !names.some((word) => ABOUT_ADS.test(word)) && isAdBox(element)) {
      element.remove();
    }
  }
}
