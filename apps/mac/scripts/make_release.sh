#!/usr/bin/env bash
# Make one release of a notarized, stapled "True Convo.app"
# (docs/plans/app-self-update.md, Part 2): the update archive and its appcast
# entry for the app's updater, and the disk image people download first.
#
#   TRUE_CONVO_SIGN_IDENTITY=<Developer ID fingerprint> \
#   TRUE_CONVO_NOTARY_PROFILE=<notarytool keychain profile> \
#   TRUE_CONVO_DOWNLOAD_BASE_URL=https://<your site>/<folder>/ \
#   scripts/make_release.sh "dist/True Convo.app"
#
# It writes dist/release-<version>-<build>/ with:
#   True-Convo-<version>.zip  the update archive (named only in the appcast;
#                             the download page never offers it)
#   appcast.xml               the feed, with this version's entry, signed
#                             with the update key by Sparkle's sign_update
#   True-Convo-<version>.dmg  the first download: the app and an
#                             Applications shortcut, signed with the
#                             Developer ID, notarized and stapled
#
# TRUE_CONVO_UPDATE_KEY_ACCOUNT names the update key's Keychain account when
# it isn't Sparkle's default ("ed25519"), as after a key replacement
# (RELEASING.md). sign_update reads the private update key from the owner's
# login Keychain
# (macOS may ask him to allow it); this script never reads, prints or stores
# the key, the Developer ID or the Apple credentials. It stops there:
# uploading the three files is the owner's own step, by hand. Running it is
# the owner's call each time.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIGN_UPDATE="${ROOT_DIR}/.build/artifacts/sparkle/Sparkle/bin/sign_update"
APP="${1:-}"
IDENTITY="${TRUE_CONVO_SIGN_IDENTITY:-}"
PROFILE="${TRUE_CONVO_NOTARY_PROFILE:-}"
BASE_URL="${TRUE_CONVO_DOWNLOAD_BASE_URL:-}"
KEY_ACCOUNT="${TRUE_CONVO_UPDATE_KEY_ACCOUNT:-}"

if [[ $# -ne 1 || -z "${APP}" ]]; then
  echo "Usage: scripts/make_release.sh <path to the notarized True Convo.app> (see the top of this script)" >&2
  exit 2
fi
if [[ ! "${IDENTITY}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
  echo "TRUE_CONVO_SIGN_IDENTITY must be your Developer ID certificate's 40-character SHA-1 fingerprint. Nothing was made." >&2
  exit 2
fi
if [[ -z "${PROFILE}" ]]; then
  echo "Set TRUE_CONVO_NOTARY_PROFILE to your notarytool keychain profile's name. Nothing was made." >&2
  exit 2
fi
if [[ ! "${BASE_URL}" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?/([^[:space:]\"\<\>\&]*/)?$ ]]; then
  echo "TRUE_CONVO_DOWNLOAD_BASE_URL must be an https:// address ending in /, where the update archive will be put. Nothing was made." >&2
  exit 2
fi
if [[ -n "${KEY_ACCOUNT}" && ! "${KEY_ACCOUNT}" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "TRUE_CONVO_UPDATE_KEY_ACCOUNT must be a plain account name (letters, digits, dot, dash, underscore). Nothing was made." >&2
  exit 2
fi
if [[ -L "${APP}" || ! -d "${APP}" || "$(basename "${APP}")" != "True Convo.app" ]]; then
  echo "${APP} is not a True Convo.app folder (or is a link). Nothing was made." >&2
  exit 2
fi
APP="$(cd "${APP}" && pwd -P)"
if [[ ! -x "${SIGN_UPDATE}" ]]; then
  echo "Sparkle's sign_update is missing from .build/artifacts; run swift package resolve in apps/mac first. Nothing was made." >&2
  exit 1
fi
if ! security find-identity -v -p codesigning 2>/dev/null | grep -i "${IDENTITY}" | grep -q '"Developer ID Application:'; then
  echo "No valid Developer ID Application certificate with that fingerprint on this Mac. Nothing was made." >&2
  exit 2
fi

plist() { plutil -extract "$1" raw -o - "${APP}/Contents/Info.plist"; }
VERSION="$(plist CFBundleShortVersionString)"
BUILD="$(plist CFBundleVersion)"
MINIMUM_SYSTEM="$(plist LSMinimumSystemVersion)"
if [[ "$(plist CFBundleIdentifier)" != "com.trueconvo.voice-cursor" ]]; then
  echo "This is not the real app (bundle id). The test copy is never released. Nothing was made." >&2
  exit 2
fi
if [[ ! "${VERSION}" =~ ^[0-9]+(\.[0-9]+)*$ || ! "${BUILD}" =~ ^[0-9]+$ ]]; then
  echo "CFBundleShortVersionString must be numbers and dots, and CFBundleVersion a whole number that goes up every release. Nothing was made." >&2
  exit 2
fi
for key in SUFeedURL SUPublicEDKey; do
  if ! plist "${key}" >/dev/null 2>&1; then
    echo "The app has no ${key}, so it could never find this update or the next. Package it with TRUE_CONVO_FEED_URL and TRUE_CONVO_UPDATE_PUBLIC_KEY. Nothing was made." >&2
    exit 2
  fi
done

echo "Checking the app is signed, notarized and stapled..."
codesign --verify --deep --strict "${APP}"
xcrun stapler validate "${APP}"
if ! spctl -a -vv -t exec "${APP}" 2>&1 | grep -q 'source=Notarized Developer ID'; then
  echo "The Mac does not accept the app as notarized. Run scripts/notarize_app.sh first. Nothing was made." >&2
  exit 1
fi

OUT="${ROOT_DIR}/dist/release-${VERSION}-${BUILD}"
if [[ -e "${OUT}" || -L "${OUT}" ]]; then
  echo "dist/release-${VERSION}-${BUILD} already exists; refusing to overwrite a release. Nothing was made." >&2
  exit 1
fi
ZIP_NAME="True-Convo-${VERSION}.zip"
DMG_NAME="True-Convo-${VERSION}.dmg"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/true-convo-release.XXXXXXXX")"
# Everything is made in PARTIAL and takes the release's name only once every
# check has passed, so a failed try never blocks the next one.
mkdir -p "${ROOT_DIR}/dist"
PARTIAL="$(mktemp -d "${ROOT_DIR}/dist/.release-partial.XXXXXXXX")"
trap 'rm -rf "${WORK}" "${PARTIAL}"' EXIT

# 1. The update archive, sealed with the update key.
echo "Making the update archive..."
ditto -c -k --sequesterRsrc --keepParent "${APP}" "${PARTIAL}/${ZIP_NAME}"
SIGN_ARGS=()
[[ -n "${KEY_ACCOUNT}" ]] && SIGN_ARGS=(--account "${KEY_ACCOUNT}")
SIGNATURE_ATTRIBUTES="$("${SIGN_UPDATE}" ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} "${PARTIAL}/${ZIP_NAME}")"
if [[ ! "${SIGNATURE_ATTRIBUTES}" =~ ^sparkle:edSignature=\"[A-Za-z0-9+/=]+\"\ length=\"[0-9]+\"$ ]]; then
  echo "sign_update did not give a signature; is the update key in your login Keychain? Nothing was published." >&2
  exit 1
fi

# 2. The appcast, with this version's entry.
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
cat > "${PARTIAL}/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>True Convo</title>
    <item>
      <title>True Convo ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>${MINIMUM_SYSTEM}</sparkle:minimumSystemVersion>
      <enclosure url="${BASE_URL}${ZIP_NAME}" type="application/octet-stream" ${SIGNATURE_ATTRIBUTES}/>
    </item>
  </channel>
</rss>
XML
xmllint --noout "${PARTIAL}/appcast.xml"

# 3. The first download: a disk image with the app and an Applications
#    shortcut, signed, notarized and stapled.
echo "Making the disk image..."
mkdir "${WORK}/stage"
ditto "${APP}" "${WORK}/stage/True Convo.app"
ln -s /Applications "${WORK}/stage/Applications"
hdiutil create -volname "True Convo" -srcfolder "${WORK}/stage" -fs HFS+ -format UDZO -ov "${PARTIAL}/${DMG_NAME}" >/dev/null
codesign --force --timestamp --sign "${IDENTITY}" "${PARTIAL}/${DMG_NAME}"
echo "Sending the disk image to Apple's notary service and waiting for the answer..."
xcrun notarytool submit "${PARTIAL}/${DMG_NAME}" --keychain-profile "${PROFILE}" --wait --output-format json > "${WORK}/dmg.json"
STATUS="$(plutil -extract status raw -o - "${WORK}/dmg.json" 2>/dev/null || true)"
if [[ "${STATUS}" != "Accepted" ]]; then
  ID="$(plutil -extract id raw -o - "${WORK}/dmg.json" 2>/dev/null || true)"
  echo "Apple did not accept the disk image (status: ${STATUS:-unknown}). See why with: xcrun notarytool log ${ID:-<id>} --keychain-profile <profile>" >&2
  exit 1
fi
xcrun stapler staple "${PARTIAL}/${DMG_NAME}"
if ! spctl -a -t open --context context:primary-signature -vv "${PARTIAL}/${DMG_NAME}" 2>&1 | grep -q 'source=Notarized Developer ID'; then
  echo "The Mac does not accept the disk image as notarized." >&2
  exit 1
fi

chmod 755 "${PARTIAL}"
mv "${PARTIAL}" "${OUT}"

echo "Release ${VERSION} (build ${BUILD}) is ready in dist/release-${VERSION}-${BUILD}:"
echo "  ${DMG_NAME}  for the download page"
echo "  ${ZIP_NAME}  goes at ${BASE_URL}${ZIP_NAME}"
echo "  appcast.xml  replaces the feed the app reads"
echo "Nothing was uploaded. Put the update archive up first, then the appcast, then the disk image."
