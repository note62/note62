#!/usr/bin/env bash
# Pure helpers of scripts/release-direct.sh (versions and local configuration). Sourced, never run on its own;
# tested by scripts/test-release-lib.sh.

# rl_marketing_version <git describe output>
# Prints MAJOR.MINOR.PATCH from `vMAJOR.MINOR.PATCH`, `vMAJOR.MINOR.PATCH-N-gSHA` or the same with `-dirty`.
# Fails (prints nothing) for anything else, e.g. a bare commit hash when the repository has no tag yet.
rl_marketing_version() {
  local d=$1
  if [[ $d =~ ^v([0-9]+\.[0-9]+\.[0-9]+)(-[0-9]+-g[0-9a-f]+)?(-dirty)?$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    return 1
  fi
}

# rl_is_release_tag <git describe output>
# Succeeds only when HEAD is exactly a release tag `vMAJOR.MINOR.PATCH` of a clean tree (no -N-gSHA, no -dirty).
rl_is_release_tag() {
  [[ $1 =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# rl_build_number <commit count>
# CFBundleVersion: the number of commits, a positive integer that only grows (Sparkle compares it).
rl_build_number() {
  if [[ $1 =~ ^[1-9][0-9]*$ ]]; then
    printf '%s\n' "$1"
  else
    return 1
  fi
}

# rl_xcconfig_value <file> <KEY>
# The value of the last `KEY = value` line of an xcconfig file (no output when the key or the file is missing).
# A trailing `// comment` and surrounding blanks are dropped; `$(...)` references are not expanded.
rl_xcconfig_value() {
  local file=$1 key=$2
  [[ -f $file ]] || return 0
  sed -n -E "s|^[[:space:]]*${key}[[:space:]]*=[[:space:]]*||p" "$file" \
    | sed -E 's|[[:space:]]*//.*$||; s|[[:space:]]+$||' | tail -n 1
}

# rl_config <KEY> <xcconfig file>
# Configuration of a release: the environment variable KEY wins, otherwise the value in the xcconfig file.
rl_config() {
  local key=$1 file=$2
  if [[ -n ${!key:-} ]]; then
    printf '%s\n' "${!key}"
  else
    rl_xcconfig_value "$file" "$key"
  fi
}
