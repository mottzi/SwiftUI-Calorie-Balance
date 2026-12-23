# Investigate delays during sharing setup and history restoration

## What to build

Determine why the recipient can wait several minutes before consent and why the sender can still see a pending request after acceptance. Check how long both people wait for usable cards. Review empty history charts while a new permission is being set up.

## Blocked by

None.

## Status

Open for pre-release investigation. Reproduced on two physical iPhones running the local development build against production CloudKit on December 22–23, 2026. See the [test report](../../../build/lifecycle/QA.md). The first exchange populated without a cold restart after acceptance. The cause is unproven.

## Acceptance criteria

- Measure both directions from handoff to proposal, acceptance to mutual readiness, and readiness to displayed cards. Distinguish push receipt, refresh scheduling, CloudKit retry delays, permission validation and local persistence using privacy-safe timings.
- Verify foreground recovery without special navigation or a relaunch. Cover a second existing contact, day rollover, new invitation, reduction and re-grant.
- Confirm that an accepted request does not keep asking the sender to wait for approval after the client learns of acceptance. Review any proposed visible change with the user.
- Preserve consent boundaries, remove retired records and honor CloudKit throttling. Check both phones for the six actual prior cards after restoring access.

## Recovery observation

The recipient accepted history restoration. At 00:13 both phones had empty historical bars and different readiness counts. After relaunching Count.kcal on Berken only, both showed all seven dates and the correct previous-day totals. By 00:14 the new grant was ready on both sides with zero retired history records in all four local caches. Unassisted recovery and the cause remain unverified.

## Local changes on December 23

The bounded foreground checks now include outgoing permission changes. Previously only the initial proposal triggered those checks. A new push can supersede a local failure delay. Pushes received during a server throttle now share one retry at the server deadline, cancelled on an account change. The SharingSync log records refresh origin, deferrals, discovery, setup and verification without identity, payload or record identifiers.

The removal banners are gone from both screens. Permission cleanup still runs. Before a first card, the row uses the missing-update label with a setup caption. The permission sheet uses the same initial sizing as the invitation sheet and animates subsequent edits.

The local app and iOS test targets built. 113 protocol checks and four focused checks passed on the Mac. Berken's iPhone kept the seven populated days and all three permissions through the install. See the [sheet opening comparison](../../../build/sharing-ui12/Sheet-openings.mp4) with the earlier version on the left.

Keep this issue open. The original waits include manual navigation. Their full cause, first-link latency and automatic recovery with a newly restored permission still need a timed two-phone run of the new local build without relaunching either app.

## Existing connection retest · December 23

The [30-screen retest](../../../build/retest12/Sharing-review.pdf) and [timings](../../../build/retest12/QA.md) confirm automatic history restoration on both physical phones without an app restart or refresh. The original review recorded a decline and was excluded. On the retry, acceptance was saved at 01:23:36 CET. Berken’s pending label cleared by 22 seconds. Both devices had verified the permission by 81 seconds. Six historical cards reached Berken’s presentation store by 101 seconds and Mottzi’s by 140 seconds. Charts were visibly complete by 113 and 153 seconds respectively. These are sampling bounds.

The existing relationship, unrelated contact and other permissions survived. No retired history cards or roots remained in the four caches. Keep open for the delay between agreement and visible cards, date-only placeholders in 025–027, and the separate initial invitation path. The run did not measure ordinary meal delivery.
