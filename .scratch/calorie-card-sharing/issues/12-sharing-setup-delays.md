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

## Fresh connection and permission change · December 23

The [two-phone report](../../../build/final-local/QA.md) and [screenshots](../../../build/final-local/Sharing-review.pdf) cover the new setup captions, meal, removal and re-invitation. A normal 500 kcal change reached the recipient’s local store within about 38 seconds of saving it in Health. Fresh acceptance to full seven-day data took about 148 seconds on one phone and 180 on the other without refresh. Today arrived before History on the latter.

Two findings keep the local release check open after review with Neon. On requesting History again, the requester temporarily lost its Today card despite unchanged Today and Goals permissions. An [isolated test](../../../build/final-local/RaceProbe.swift) reproduced that behavior when an expansion was queued during discovery. Verify that a delayed proposal cannot hide still-verified data and that an actual access loss still takes effect during the same race. The exact error on the phones is unknown.

The retired History records were gone from all four caches. Six goal outcomes associated with earlier days remained in one sender’s private cache and the recipient’s download cache for over ten minutes while the Goals grant stayed active. Both presentation stores correctly excluded those days. Exercise remote scope reduction while both apps are idle, verify prompt cleanup without a new Health change and confirm a re-grant never uses the previous history generation.

After acceptance at 11:49:58 CET, both phones verified the replacement History grant by 56 seconds. The first complete samples were at about 84 and 96 seconds. Screens 048 and 050 show the dates before the bars populated. Screens 051–052 show both complete charts without a refresh or relaunch. Today and Goals retained their original grants. See the [restoration timeline](../../../build/final-local/restored-summary.txt). This passes the restoration check but leaves the two earlier findings open.

## Review before binding and cache retest · December 23

The [physical retest](../../../build/instant/QA.md) reproduced neither the Today disappearance nor the lingering goals. Today remained present in every available sample, with a gap in Berken’s observations from 15:00:28 to 15:02:32. Within 59 seconds of reducing History, all four local caches had dropped the previous six days of goals without a new meal or manual refresh. History used a new grant after approval. The original Today and Goals grants stayed ready. Both phones showed all seven days again in [screens 018 and 019](../../../build/instant/Sharing-review.pdf).

Mottzi received the review copy before the owner proposal appeared in the samples. Berken’s app restarted around link opening and produced the proposal before the tap. The first run proves the single acceptance persisted across a recipient restart, but leaves acceptance before any owner proposal unverified. Keep this distinction when reviewing screens 007–009.

On a new invitation, Mottzi saved the three-scope reply at or before 15:50:08 CET with no owner proposal present. Berken’s app was closed at the preceding check. After Berken reopened at 15:50:51, both phones automatically accepted the same revision by 15:51:35. The [samples](../../../build/instant/retry/final-acceptance-timing.jsonl) first show both charts complete by 15:53:13 (screens 028–029). Mottzi received Today about 12 seconds before the complete history sample. The delay measured here follows reopening the sender and requires no extra consent.
