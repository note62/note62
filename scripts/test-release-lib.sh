#!/usr/bin/env bash
# Tests of scripts/release-lib.sh: `scripts/test-release-lib.sh` (make test-scripts). No network, no Xcode.
set -u
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=release-lib.sh
source "$here/release-lib.sh"

failed=0
check() { # description expected actual
  if [[ $2 != "$3" ]]; then
    echo "FAIL: $1: expected '$2', got '$3'"
    failed=1
  fi
}
version() { rl_marketing_version "$1" 2>/dev/null || echo "-"; }
tag() { rl_is_release_tag "$1" && echo yes || echo no; }
build() { rl_build_number "$1" 2>/dev/null || echo "-"; }

check "plain tag" "1.2.3" "$(version v1.2.3)"
check "tag with commits after it" "1.2.3" "$(version v1.2.3-14-g1a2b3c4)"
check "dirty tag" "1.2.3" "$(version v1.2.3-dirty)"
check "dirty with commits" "0.10.0" "$(version v0.10.0-2-gabcdef0-dirty)"
check "multi-digit parts" "10.20.30" "$(version v10.20.30)"
check "single number" "33" "$(version v33)"
check "single number with commits" "33" "$(version v33-4-gabc1234)"
check "single number dirty" "33" "$(version v33-dirty)"
check "single number with commits, dirty" "33" "$(version v33-4-gabc1234-dirty)"
check "single digit" "1" "$(version v1)"
check "leading zero" "-" "$(version v033)"
check "zero" "-" "$(version v0)"
check "single number with a dot" "-" "$(version v33.1)"
check "single number pre-release" "-" "$(version v33-beta)"
check "old tag" "0.0.32" "$(version v0.0.32)"
check "old tag with commits" "0.0.32" "$(version v0.0.32-5-gabc1234)"
check "old tag dirty" "0.0.32" "$(version v0.0.32-dirty)"
check "no tag, bare hash" "-" "$(version 1a2b3c4)"
check "missing v" "-" "$(version 1.2.3)"
check "two parts" "-" "$(version v1.2)"
check "pre-release suffix" "-" "$(version v1.2.3-beta.1)"
check "empty" "-" "$(version "")"

check "exact tag is a release" "yes" "$(tag v1.2.3)"
check "commits after tag" "no" "$(tag v1.2.3-1-gabc1234)"
check "dirty tag" "no" "$(tag v1.2.3-dirty)"
check "bare hash" "no" "$(tag 1a2b3c4)"
check "single number is a release" "yes" "$(tag v33)"
check "single number with commits" "no" "$(tag v33-4-gabc1234)"
check "single number dirty" "no" "$(tag v33-dirty)"
check "single number leading zero" "no" "$(tag v033)"
check "single number zero" "no" "$(tag v0)"
check "single number with a dot" "no" "$(tag v33.1)"
check "old tag is a release" "yes" "$(tag v0.0.32)"
check "old tag with commits" "no" "$(tag v0.0.32-1-gabc1234)"

check "build number" "412" "$(build 412)"
check "build number 1" "1" "$(build 1)"
check "zero" "-" "$(build 0)"
check "leading zero" "-" "$(build 012)"
check "not a number" "-" "$(build abc)"
check "empty build" "-" "$(build "")"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/Local.xcconfig" <<'X'
// comment
DEVELOPMENT_TEAM = FAKE
SPARKLE_PUBLIC_ED_KEY = abc+/=   // trailing comment
  NOTARY_PROFILE=profile name
DEVELOPER_ID_IDENTITY = first
DEVELOPER_ID_IDENTITY = second
// RELEASE_ENTITLEMENTS = commented
X
check "xcconfig value" "abc+/=" "$(rl_xcconfig_value "$tmp/Local.xcconfig" SPARKLE_PUBLIC_ED_KEY)"
check "no spaces around =" "profile name" "$(rl_xcconfig_value "$tmp/Local.xcconfig" NOTARY_PROFILE)"
check "last assignment wins" "second" "$(rl_xcconfig_value "$tmp/Local.xcconfig" DEVELOPER_ID_IDENTITY)"
check "commented key" "" "$(rl_xcconfig_value "$tmp/Local.xcconfig" RELEASE_ENTITLEMENTS)"
check "missing key" "" "$(rl_xcconfig_value "$tmp/Local.xcconfig" NOPE)"
check "missing file" "" "$(rl_xcconfig_value "$tmp/none.xcconfig" NOTARY_PROFILE)"
check "config falls back to file" "profile name" "$(unset NOTARY_PROFILE; rl_config NOTARY_PROFILE "$tmp/Local.xcconfig")"
check "environment wins" "env" "$(NOTARY_PROFILE=env rl_config NOTARY_PROFILE "$tmp/Local.xcconfig")"

cat >"$tmp/Slash.xcconfig" <<'X'
SPARKLE_PUBLIC_ED_KEY = AAAA/$()/BBBB+CC=  // comment
PLAIN = a//b
X
check "slash escape" "AAAA//BBBB+CC=" "$(rl_xcconfig_value "$tmp/Slash.xcconfig" SPARKLE_PUBLIC_ED_KEY)"
check "bare // is a comment" "a" "$(rl_xcconfig_value "$tmp/Slash.xcconfig" PLAIN)"

good=$(head -c 32 /dev/zero | base64)
pkey() { rl_valid_public_key "$1" && echo yes || echo no; }
check "valid public key" "yes" "$(pkey "$good")"
check "key too short" "no" "$(pkey "${good%?=}=")"
check "key truncated by comment" "no" "$(pkey "AAAA")"
check "key not base64" "no" "$(pkey "$(printf '!%.0s' {1..43})=")"
check "empty key" "no" "$(pkey "")"
check "44 chars but 33 bytes" "no" "$(pkey "$(head -c 33 /dev/zero | base64)")"

rl_add_secret IDENT "Developer ID Application: Some Name (ABCDE12345)"
rl_add_secret PROFILE "/some dir/with space/profile.provisionprofile"
rl_add_secret EMPTY ""
rl_add_secret ADHOC "-"
check "mask value with spaces and parentheses" "codesign --sign <IDENT> app" \
  "$(rl_redact_command codesign --sign "Developer ID Application: Some Name (ABCDE12345)" app)"
check "mask value inside a longer argument" "cp <PROFILE> x" "$(rl_redact_command cp "/some dir/with space/profile.provisionprofile" x)"
check "mask value embedded in an argument" "--id=<IDENT>;" "$(rl_redact_command "--id=Developer ID Application: Some Name (ABCDE12345);")"
check "lone dash is not masked" "codesign -s - x" "$(rl_redact_command codesign -s - x)"
check "empty argument stays visible" "a '' b" "$(rl_redact_command a "" b)"

printf '<key>keychain-access-groups</key>\n' >"$tmp/with.entitlements"
printf '<dict>\n</dict>\n' >"$tmp/empty.entitlements"
rl_entitlements_need_profile "$tmp/with.entitlements" && r=yes || r=no
check "keychain entitlements need a profile" "yes" "$r"
printf '<!-- mentions keychain-access-groups in a comment -->\n<dict>\n</dict>\n' >"$tmp/empty.entitlements"
rl_entitlements_need_profile "$tmp/empty.entitlements" && r=yes || r=no
check "empty entitlements need no profile" "no" "$r"

if ((failed)); then
  exit 1
fi
echo "release-lib: all checks passed"
