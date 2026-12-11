// Loads the shared task grammar (task-grammar.json, also read by Swift) and compiles its tokens.
import grammar from "./task-grammar.json" with { type: "json" };

export { grammar };

/** RegExp of a named token; `prefix` is prepended to the pattern (e.g. "^" to anchor it). */
export function tokenRegExp(name, prefix = "") {
  const t = grammar.tokens[name];
  return new RegExp(prefix + t.pattern, t.flags);
}
