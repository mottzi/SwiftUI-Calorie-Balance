# Investigate unexpected loss of Previous 6 Days

## What to build

Distinguish a failed CloudKit read from a confirmed loss of access. Protect data promptly while the grant is uncertain and preserve genuine withdrawals. Make the origin of a reduction diagnosable without logging private links, identities or calorie data.

## Blocked by

No earlier local ticket.

## Status

Implementation under verification. Hold public release pending investigation. Observed 22 December 2026 on two iPhones running iOS 27.2.1 and 1.6.0 (8).

## Evidence

At 17:08 the original reciprocal session showed seven days and goal information. The recipient already showed Today alone at 18:38 before installing the TestFlight copy. Both stores later reported revision 3 with only Today and Goals, no pending request and both grants ready. The recipient had completed outgoing and incoming history revocations. The user did not recall requesting the change. These observations cannot distinguish a manual change from an automatic reduction.

Build 8’s CloudKitSharingTransport.fetchSnapshots maps several errors from verifiedRoot to scopeRevoked. SharingCoordinator then queues a bilateral reduction for the same generation. A single failed lookup can therefore change consent. The observed incident has no matching log to prove that path ran. See the local [QA report](../../../build/sharing-repro8/Sharing-QA.md).

## Acceptance criteria

- Cover missing metadata, inaccessible zones, permission failures and recovery with the same generation. One ambiguous read must not permanently remove a mutual grant.
- Verify real withdrawal and stale-generation handling. Never let retries restore revoked access or expose data while authorization is uncertain.
- Distinguish manual, automatic and remote reductions in privacy-safe diagnostics.
- Exercise foreground refresh, relaunch and a period of inactivity on two physical phones. Verify all agreed scopes and any prior peers remain as intended.
- Verify server-side access in both directions after one phone applies a reduction and the other merges it. A locally absent grant alone does not prove that an old share is inaccessible.

## Build 9 investigation

A read-only metadata count on 22 December found six child records under the previous owner-side History share (participant invited) and six under the current share (accepted). The count establishes retention. It cannot establish recipient readability or identify the original cause of revision 3.

The coordinator now keeps access uncertainty separate from consent. Owner cleanup uses accepted grants retired by verified control events. After re-granting a scope, the old generation remains eligible for deletion and the new generation stays active. Diagnostic messages distinguish local edits, remote changes, automatic reductions and deferrals without recording personal data.

Verify the older hierarchy disappears in production, the current one remains accepted, and the existing connection survives foreground refresh, inactivity and relaunch. Use a separate pair for destructive removal tests.

## Physical Build 9 evidence

The [Build 9 report](../../../build/sharing-fix9/QA.md) records seven production deletion markers on the original sender, no live old History root or cards, and the accepted replacement share with six linked cards. Both phones retained revision 5 and all three current permissions. A brief “Access removal pending” message appeared during automatic cleanup and cleared by itself. The cause of the earlier consent change remains unproven. Track the separate [retired local records finding](11-purge-retired-shared-cards.md) before release.
