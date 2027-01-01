# Preparing OpenConvo Desktop in the public repository

Status: Draft (January 1, 2027): awaiting owner review of the local import.

**Builder:** Codex. **Local reviewer:** Claude. **Finish line:** the two
[offline commands](../../packages/push-gate/README.md#preparing-openconvo-desktop-locally)
reproduce the tested desktop files and executable flags, preserve both
upstream notices and leave all earlier applications in place.

## Scope of the proposed change

Keep the existing public repository and its history. Allow the operator
to name a separate local desktop copy, the tested commit in that copy
and the checked public main commit. Treat both repositories as input.
Use full revision IDs and local Git objects only. Run no candidate code.
Keep Git transport, hooks and automatic downloads off for these commands.

- Prepare only on a clean review branch at the stated main. Read the
  committed free overlay, four registered web edits and original notices
  from the local copy based on T3 v0.1.18 at
  `54edf6af83e72fefa86c2977afdd762b9075101c`. Require upstream pushing
  to be disabled. Exclude private editions, local reports and source history.
- Check file paths, types, text and the registered edits before staging
  anything. Reject unregistered edits, binary or credential-like text,
  an unexpected starting revision, or an inconsistent reconstruction.
  The reviewer still checks the contents. Return fixed error messages
  without printing rejected input.
- Limit staging to `desktop/`. Check one desktop-only commit on the
  stated public main against the tested source tree. A later update must
  reproduce the previous snapshot and continue its desktop history.
  A different upstream release needs a separately reviewed migration.

## Review and recovery

Use invented data to test a successful preparation, verification, later
updates, rejected input and preservation of existing files. Compare the
reconstructed tree with the tested desktop tree. Check that ordinary names
pass and simulated credentials stop both commands. Keep the original
copies intact so the disposable review copy can be discarded.

This proposal adds no account access, sending, installation, payment or
automatic action. It leaves the [local and GitHub reviews](github-app-switch.md#reviews-in-two-stages)
and all [Push Gate limits](push-gate.md) in place. The owner must review
the protected Gate change. Any public submission needs separate permission.

— Codex build, OpenConvo Desktop transition
