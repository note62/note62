#!/usr/bin/env bash
# Pure helpers of scripts/release-direct.sh (versions and local configuration). Sourced, never run on its own;
# tested by scripts/test-release-lib.sh.

# rl_marketing_version <git describe output>
# Prints N from `vN` (a positive integer without leading zeros), `vN-M-gSHA` or the same with `-dirty`.
# The old `vMAJOR.MINOR.PATCH` forms are still accepted and print MAJOR.MINOR.PATCH.
# Fails (prints nothing) for anything else, e.g. a bare commit hash when the repository has no tag yet.
rl_marketing_version() {
  local d=$1
  if [[ $d =~ ^v([0-9]+\.[0-9]+\.[0-9]+|[1-9][0-9]*)(-[0-9]+-g[0-9a-f]+)?(-dirty)?$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    return 1
  fi
}

# rl_is_release_tag <git describe output>
# Succeeds only when HEAD is exactly a release tag `vN` (or an old `vMAJOR.MINOR.PATCH`) of a clean tree
# (no -M-gSHA, no -dirty).
rl_is_release_tag() {
  [[ $1 =~ ^v([0-9]+\.[0-9]+\.[0-9]+|[1-9][0-9]*)$ ]]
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
# Like Xcode: everything from the first `//` is a comment (so a value with `//` is written `/$()/`, and the empty
# `$()` is removed after the comment is cut); surrounding blanks are dropped; other `$(...)` references are not expanded.
rl_xcconfig_value() {
  local file=$1 key=$2
  [[ -f $file ]] || return 0
  sed -n -E "s|^[[:space:]]*${key}[[:space:]]*=[[:space:]]*||p" "$file" \
    | sed -E 's|[[:space:]]*//.*$||; s|[[:space:]]+$||; s|\$\(\)||g' | tail -n 1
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

# rl_valid_public_key <key>
# A Sparkle EdDSA public key: 44 characters of base64 that decode to exactly 32 bytes.
rl_valid_public_key() {
  local key=$1 decoded
  [[ $key =~ ^[A-Za-z0-9+/]{43}=$ ]] || return 1
  decoded=$(printf '%s' "$key" | { base64 -d 2>/dev/null || base64 -D 2>/dev/null; } | wc -c | tr -d ' ')
  [[ $decoded == 32 ]]
}

# Masking of private values in printed commands. Register every value once, then mask each argument on its own
# (before any quoting), so values with spaces or parentheses are covered as well as values inside longer paths.
RL_SECRET_NAMES=()
RL_SECRET_VALUES=()

# rl_add_secret <NAME> <value>   (an empty value or a lone "-" is ignored)
rl_add_secret() {
  [[ -n $2 && $2 != "-" ]] || return 0
  RL_SECRET_NAMES+=("$1")
  RL_SECRET_VALUES+=("$2")
}

# rl_redact_arg <argument>  replaces every registered value in the argument with <NAME>
rl_redact_arg() {
  local s=$1 i
  for ((i = 0; i < ${#RL_SECRET_NAMES[@]}; i++)); do
    s=${s//"${RL_SECRET_VALUES[$i]}"/<${RL_SECRET_NAMES[$i]}>}
  done
  printf '%s' "$s"
}

# rl_redact_command <arg>...  one printable line, every argument masked on its own
rl_redact_command() {
  local out="" a
  for a in "$@"; do
    a=$(rl_redact_arg "$a")
    [[ -n $a ]] || a="''"
    out+="$a "
  done
  printf '%s' "${out% }"
}

# rl_entitlements_need_profile <entitlements file>   succeeds when the file asks for keychain-access-groups
rl_entitlements_need_profile() {
  [[ -f $1 ]] && grep -q '<key>keychain-access-groups</key>' "$1"
}
