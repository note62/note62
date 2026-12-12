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
check "no tag, bare hash" "-" "$(version 1a2b3c4)"
check "missing v" "-" "$(version 1.2.3)"
check "two parts" "-" "$(version v1.2)"
check "pre-release suffix" "-" "$(version v1.2.3-beta.1)"
check "empty" "-" "$(version "")"

check "exact tag is a release" "yes" "$(tag v1.2.3)"
check "commits after tag" "no" "$(tag v1.2.3-1-gabc1234)"
check "dirty tag" "no" "$(tag v1.2.3-dirty)"
check "bare hash" "no" "$(tag 1a2b3c4)"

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

if ((failed)); then
  exit 1
fi
echo "release-lib: all checks passed"
