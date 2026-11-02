#!/usr/bin/env bash
set -euo pipefail

test_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)"
installer="${1:-$test_root/install.sh}"
test_tmp="$(mktemp -d "${TMPDIR:-/tmp}/netdisk115-release-test.XXXXXX")"
trap 'rm -rf "$test_tmp"' EXIT

# Load only the resolver declaration. Never source the installer or execute its setup.
awk '/^resolve_latest_release_tag\(\) \{$/ { copying = 1 } copying { print } copying && /^\}$/ { exit }' \
  "$installer" > "$test_tmp/resolver.sh"
source "$test_tmp/resolver.sh"
declare -F resolve_latest_release_tag >/dev/null

mock_body=''
mock_failure=0
curl() {
  local url=''
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -H) [[ "$2" != Authorization:* ]] || return 97; shift 2 ;;
      --retry|--retry-delay) shift 2 ;;
      -fsSL) shift ;;
      https://*) url="$1"; shift ;;
      *) echo "Unexpected curl argument: $1" >&2; return 97 ;;
    esac
  done
  [[ "$url" == 'https://api.github.com/repos/example/releases/releases?per_page=1' ]] || return 97
  printf '%s\n' "$url" >> "$test_tmp/calls"
  printf '%s' "$mock_body"
  return "$mock_failure"
}

test_count=0
check_release() {
  local label="$1" expected="$2" actual code
  mock_body="$3"
  mock_failure="${4:-0}"
  : > "$test_tmp/calls"
  if actual="$(resolve_latest_release_tag example/releases 2> "$test_tmp/error")"; then
    code=0
  else
    code=$?
  fi
  [[ "$(wc -l < "$test_tmp/calls" | tr -d ' ')" == 1 ]] || { echo "$label: expected one API lookup" >&2; exit 1; }
  if [[ -n "$expected" ]]; then
    [[ "$code" == 0 && "$actual" == "$expected" ]] || { echo "$label: unexpected result ($code): $actual" >&2; cat "$test_tmp/error" >&2; exit 1; }
  else
    [[ "$code" != 0 && -z "$actual" ]] || { echo "$label: invalid release was accepted: $actual" >&2; exit 1; }
    [[ "$(cat "$test_tmp/error")" == *--version* ]] || { echo "$label: missing explicit-version guidance" >&2; exit 1; }
  fi
  test_count=$((test_count + 1))
}

check_release 'compact beta1' v0.1.0-beta1 '[{"tag_name":"v0.1.0-beta1","draft":false,"prerelease":true}]'
check_release 'pretty beta2' v0.1.0-beta2 '[
  {
    "draft": false,
    "author": {"login": "tester", "id": 1},
    "assets": [{"name": "a.tar.gz", "size": 2}],
    "tag_name": "v0.1.0-beta2",
    "body": "Release notes\nwith unicode \u4e2d and escaped slash \/"
  }
]'
check_release 'stable' v0.1.0 '[{"tag_name":"v0.1.0","draft":false,"prerelease":false}]'
check_release 'unprefixed beta' 0.1.0-beta2 '[{"tag_name":"0.1.0-beta2","draft":false}]'
check_release 'escaped body and nested decoys' v0.1.0-beta2 '[{"body":"\"tag_name\":\"v9.9.9\",\"draft\":false} ] \\","author":{"tag_name":"v8.8.8","draft":false},"tag_name":"v0.1.0-beta2","draft":false}]'
check_release 'empty releases' '' '[]'
check_release 'API failure with plausible body' '' '[{"tag_name":"v0.1.0-beta1","draft":false}]' 22
check_release 'API error object' '' '{"message":"API rate limit exceeded"}'
check_release 'draft release' '' '[{"tag_name":"v0.1.0-beta1","draft":true}]'
check_release 'missing draft' '' '[{"tag_name":"v0.1.0-beta1"}]'
check_release 'string draft' '' '[{"tag_name":"v0.1.0-beta1","draft":"false"}]'
check_release 'body-only decoys' '' '[{"body":"\"tag_name\":\"v0.1.0-beta1\",\"draft\":false"}]'
check_release 'nested-only decoys' '' '[{"author":{"tag_name":"v0.1.0-beta1","draft":false}}]'
check_release 'path traversal tag' '' '[{"tag_name":"../../private","draft":false}]'
check_release 'command substitution tag' '' '[{"tag_name":"$(touch /tmp/never-run)","draft":false}]'
check_release 'newline tag' '' '[{"tag_name":"v0.1.0-beta1\n","draft":false}]'
check_release 'beta zero' '' '[{"tag_name":"v0.1.0-beta0","draft":false}]'
check_release 'beta leading zero' '' '[{"tag_name":"v0.1.0-beta01","draft":false}]'
check_release 'other prerelease' '' '[{"tag_name":"v0.1.0-rc1","draft":false}]'
check_release 'truncated JSON' '' '[{"tag_name":"v0.1.0-beta1","draft":false}'
check_release 'multiple releases' '' '[{"tag_name":"v0.1.0-beta1","draft":false},{"tag_name":"v0.5.0","draft":false}]'
check_release 'duplicate tag' '' '[{"tag_name":"v0.1.0-beta1","tag_name":"v9.9.9","draft":false}]'
check_release 'trailing junk' '' '[{"tag_name":"v0.1.0-beta1","draft":false}] invalid'

printf 'PASS: %s release-resolution fixtures; only the helper ran, all HTTP calls were mocked.\n' "$test_count"
