// DOMPurify configuration for the rendered HTML (docs/02 "Co se nepodporuje": scripts and iframes
// are removed, safe tags such as kbd, sub, sup, details, br stay).

export const PURIFY_CONFIG = {
  // KaTeX emits MathML with <semantics>/<annotation>, which DOMPurify drops by default
  ADD_TAGS: ["semantics", "annotation"],
  ADD_ATTR: ["encoding"],
  // DOMPurify's default URI list does not know our scheme (it contains a digit)
  ALLOWED_URI_REGEXP: /^(?:(?:https?|mailto|tel|note62):|[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|$))/i,
  FORBID_TAGS: ["style", "form", "input", "textarea", "select", "object", "embed"],
};

export function sanitize(DOMPurify, html, extra = {}) {
  return DOMPurify.sanitize(html, { ...PURIFY_CONFIG, ...extra });
}
