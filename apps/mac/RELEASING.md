# Releasing True Convo

How the owner makes, checks and puts up a new version of the Mac app, and how
he replaces a lost or leaked update key or Developer ID. The plan is
[docs/plans/app-self-update.md](../../docs/plans/app-self-update.md). Every
step here runs on the owner's Mac, as a command he starts himself. No agent,
script or service account ever reads the update key, its backup, the
Developer ID or the Apple credentials.

## The Two Locks

Each update carries two locks, and the app takes an update when either one
matches the copy that is installed:

- **The update key (EdDSA).** Made once with Sparkle's `generate_keys`. The
  private half lives in the owner's login Keychain, with a backup in one of
  his personal 1Password vaults, never the agents' vault "True Convo AI".
  Only the public half goes in the app (`SUPublicEDKey`).
- **The Developer ID.** The Apple signing identity in his login keychain.

Either one on its own is enough to push an update to every installed copy, so
each is guarded as if it were the only lock.

## Once, Before The First Release

1. Make the notarytool keychain profile: `xcrun notarytool store-credentials`
   (it asks for the Apple ID details and keeps them in the keychain).
2. Make the update key: `apps/mac/.build/artifacts/sparkle/Sparkle/bin/generate_keys`
   (after `swift package resolve` in `apps/mac`). It stores the private half
   in the login Keychain and prints the public half. Back up the private half
   with `generate_keys -x <file>`, put that file in a personal 1Password vault,
   then delete the file.
3. Choose the download site's address (the feed address and the folder for
   the files).

## Each Release

1. Raise `CFBundleShortVersionString` (for people) and `CFBundleVersion` (a
   whole number that always goes up) in `Packaging/Info.plist`, through a
   reviewed pull request.
2. Package and sign from a clean checkout of `main`:
   `TRUE_CONVO_WITH_DESK=1 TRUE_CONVO_SIGN_IDENTITY=<fingerprint> TRUE_CONVO_FEED_URL=https://<site>/appcast.xml TRUE_CONVO_UPDATE_PUBLIC_KEY=<public key> scripts/package_app.sh`
3. Notarize: `TRUE_CONVO_NOTARY_PROFILE=<profile> scripts/notarize_app.sh "dist/True Convo.app"`
4. Make the release files:
   `TRUE_CONVO_SIGN_IDENTITY=<fingerprint> TRUE_CONVO_NOTARY_PROFILE=<profile> TRUE_CONVO_DOWNLOAD_BASE_URL=https://<site>/<folder>/ scripts/make_release.sh "dist/True Convo.app"`
5. Upload by hand, in this order: the update archive, then `appcast.xml`,
   then the disk image. The download page offers only the disk image.

## Replacing A Lost Or Leaked Update Key

Use the Developer ID to bring in a new key. Never change both locks in one
release.

1. Make a new key with `generate_keys --account <new name>`, and back it up
   the same way (`generate_keys --account <new name> -x <file>`).
2. Package the next version with the new public key in
   `TRUE_CONVO_UPDATE_PUBLIC_KEY`, signed with the current Developer ID.
3. Sign its update archive with the new key: run `make_release.sh` with
   `TRUE_CONVO_UPDATE_KEY_ACCOUNT=<the new account name>`, and keep setting
   it for every later release. The installed copies can't check that seal, but
   they accept the update because the app inside is signed by the same
   Developer ID, and from then on they expect the new key.
4. From the version after that, sign updates with the new key only.
5. If the old key leaked, remove its backup and Keychain item once the new
   version is out.

## Replacing A Changed Developer ID

Use the update key to bring in the new Developer ID. Never change both locks
in one release.

1. Keep the update key as it is.
2. Package the next version signed with the new Developer ID, with the same
   `TRUE_CONVO_UPDATE_PUBLIC_KEY`, and notarize it.
3. Sign its update archive with the update key as usual. The installed copies
   accept it because the key matches.
4. If the old Developer ID leaked, ask Apple to revoke it once the new
   version is out.
