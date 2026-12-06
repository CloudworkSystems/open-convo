#!/usr/bin/env bash
# Send a Developer ID-signed "True Convo.app" to Apple's notary service, staple
# the ticket and check it (docs/plans/app-self-update.md, Part 1).
#
#   TRUE_CONVO_NOTARY_PROFILE=<profile> scripts/notarize_app.sh "dist/True Convo.app"
#
# The profile is a notarytool keychain profile the owner makes once on his
# Mac (`xcrun notarytool store-credentials`). This script only names it: it
# never reads, prints or stores the Apple credentials. It refuses an app that
# isn't signed with a Developer ID, the hardened runtime and a secure
# timestamp, since Apple would reject it. It uploads only to Apple's notary
# service; it never publishes anything. Running it is the owner's call each
# time.
set -euo pipefail

APP="${1:-}"
PROFILE="${TRUE_CONVO_NOTARY_PROFILE:-}"
if [[ $# -ne 1 || -z "${APP}" ]]; then
  echo "Usage: TRUE_CONVO_NOTARY_PROFILE=<profile> scripts/notarize_app.sh <path to True Convo.app>" >&2
  exit 2
fi
if [[ -z "${PROFILE}" ]]; then
  echo "Set TRUE_CONVO_NOTARY_PROFILE to your notarytool keychain profile's name. Nothing was sent." >&2
  exit 2
fi
if [[ -L "${APP}" || ! -d "${APP}" || "${APP}" != *.app ]]; then
  echo "${APP} is not an app folder (or is a link). Nothing was sent." >&2
  exit 2
fi
APP="$(cd "${APP}" && pwd -P)"

# Every program inside must carry a Developer ID signature, the hardened
# runtime and a secure timestamp ("Timestamp=", not "Signed Time=").
check_signatures() {
  local path display failed=0
  while IFS= read -r -d '' path; do
    if ! display="$(codesign -dvv "${path}" 2>&1)"; then
      echo "${path#"${APP}/"}: not signed." >&2
      failed=1
      continue
    fi
    if ! grep -q '^Authority=Developer ID Application:' <<< "${display}"; then
      echo "${path#"${APP}/"}: not signed with a Developer ID." >&2
      failed=1
    fi
    if ! grep -q '^Timestamp=' <<< "${display}"; then
      echo "${path#"${APP}/"}: no secure timestamp." >&2
      failed=1
    fi
    if ! grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<< "${display}"; then
      echo "${path#"${APP}/"}: no hardened runtime." >&2
      failed=1
    fi
  done < <(
    printf '%s\0' "${APP}"
    find "${APP}/Contents/Frameworks" -depth \( -name '*.framework' -o -name '*.xpc' -o -name '*.app' -o -name Autoupdate \) -not -type l -print0 2>/dev/null
  )
  return "${failed}"
}

codesign --verify --deep --strict "${APP}"
if ! check_signatures; then
  echo "Sign it with scripts/package_app.sh and TRUE_CONVO_SIGN_IDENTITY first. Nothing was sent." >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/true-convo-notarize.XXXXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
ZIP="${WORK}/$(basename "${APP}" .app).zip"
ditto -c -k --sequesterRsrc --keepParent "${APP}" "${ZIP}"

echo "Sending to Apple's notary service and waiting for the answer..."
RESULT="${WORK}/result.json"
xcrun notarytool submit "${ZIP}" --keychain-profile "${PROFILE}" --wait --output-format json > "${RESULT}"
STATUS="$(plutil -extract status raw -o - "${RESULT}" 2>/dev/null || true)"
ID="$(plutil -extract id raw -o - "${RESULT}" 2>/dev/null || true)"
if [[ "${STATUS}" != "Accepted" ]]; then
  echo "Apple did not accept it (status: ${STATUS:-unknown}). See why with: xcrun notarytool log ${ID:-<id>} --keychain-profile <profile>" >&2
  exit 1
fi

xcrun stapler staple "${APP}"
xcrun stapler validate "${APP}"
ASSESSMENT="$(spctl -a -vv -t exec "${APP}" 2>&1)"
echo "${ASSESSMENT}"
if ! grep -q 'source=Notarized Developer ID' <<< "${ASSESSMENT}"; then
  echo "The Mac does not accept it as notarized. Nothing else was done." >&2
  exit 1
fi
echo "Notarized and stapled: ${APP}"
