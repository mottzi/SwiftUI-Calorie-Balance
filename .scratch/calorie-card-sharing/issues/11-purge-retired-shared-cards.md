# Purge retired cards from the shared CloudKit cache

## What to build

Remove downloaded calorie records for a permission version once the app has reliable evidence that the version was revoked. Repair existing installations and prevent a later download from restoring retired records. Preserve current sharing and the download checkpoint.

## Blocked by

No earlier local ticket. Use the verified consent history introduced in issue 10.

## Status

Completed locally and reviewed by Neon High. Cache and visual checks passed on both physical devices. Observed on internal 1.6.0 (9) on 22 December 2026. The fix still needs to ship in a subsequent build.

## Evidence

On both phones the shared CloudKit download cache contained six retired History card records with a payload field and no retired root. Each presentation store had just the six current History cards. The original sender’s production database showed seven deletion markers for the old root and cards. Only that sender’s database was checked directly. These observations establish local retention. They do not demonstrate renewed access or display. See the [Build 9 QA report](../../../build/sharing-fix9/QA.md).

The [post-relaunch comparison](../../../build/sharing-fix9/relaunched.txt) reproduced the six retired records with a payload field on each phone after restarting Count.kcal on both. Both devices retained the current seven-day view and all three permissions. The comparison did not establish a maximum retention time.

## Acceptance criteria

- Match the signed-in account, peer’s zone, connection, scope and exact retired generation using verified consent history or a confirmed incoming revocation. A failed fetch or missing parent alone is insufficient.
- Remove existing retired records from memory and disk. Repeat the check on restore and after deltas, including a late page arriving after retirement. Ensure a failed persistence attempt can recover on restart.
- Keep the replacement grant, sibling permissions, unrelated peers and active records intact. Test partial fetches, uncertain access, account changes, relaunch and re-grant with the existing checkpoint.
- Verify on both upgraded phones that retired card counts reach zero, the current seven-day views persist and all three current permissions remain mutual. Inspect only record metadata and field presence. Reserve fresh reduction and removal for a separate pair.


## Local verification

The cache stores the retired permission version alongside the download checkpoint and filters replayed records. The coordinator uses verified control history and confirmed incoming revocations. The iOS regression suite covers late deltas, an absent root, other peers, sibling scopes, re-grant, account verification after a failed cache write and cold restart. See [local QA](../../../build/local-sharing/QA.md).

The local upgrades removed all six retired shared cards per device. The [two-device comparison](../../../build/local-sharing/final-phones.txt) retained all current cards, mutual grants and connections. The seven-day chart remained visible on both [Berken’s iPhone](../../../build/local-sharing/Berken.png) and [Mottzi’s iPhone](../../../build/local-sharing/Mottzi.png).
