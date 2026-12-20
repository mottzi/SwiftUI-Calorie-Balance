# Count.kcal on resizable displays

13 December 2026 · Local baseline `d339067` · Xcode 27.2 · iOS 17 deployment target

## What the running app showed

On a 12.9-inch iPad Pro simulator, the standard dashboard already fit on one portrait screen with sample health data. The problem was the distance between related values. Burned and Eaten sat at one edge of the window and the balance ring sat at the other. In landscape, each of seven days occupied nearly 200 points horizontally but the graph was only 60 points high. The 130-point Weight chart made it hard to see changes over time. Opening the calendar displaced the daily cards. Onboarding separated its prompt from its action by most of the screen height.

## Design decisions

- **One selected day.** The chart, calendar, and daily cards all act on the same date. Keep swiping, direct selection, the Today control and a single navigation stack. Wide layouts also offer previous and next day buttons and Command–Left and Command–Right. See Apple's [iPadOS guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-ipados) and [sidebar guidance](https://developer.apple.com/design/human-interface-guidelines/sidebars).
- **Compare days in place.** Testing the first two-column design exposed a cost of the calendar popover. Every date selection closed the month, and comparing dates required repeatedly reopening it. The month shows which days met the goal, while the week shows the size of the balance. Put both beside the dashboard when there is enough width for two daily columns. In tall portrait windows, place the month beside the week above the daily cards. The calendar button lets people reclaim the space. Keep the popover for smaller regular windows and the inline calendar for compact widths.
- **Resize in place.** Measure the window and pass the usable content width to the dashboard. A SwiftUI layout places the same ordered daily views in one or two columns. The standard two-column layout needs 720 points including card margins. Increase the requirement as text grows and stack the cards at accessibility sizes. Keep Weight outside the horizontal day pager so browsing dates doesn't move the history. See [Layout](https://developer.apple.com/design/human-interface-guidelines/layout) and [Compose custom layouts with SwiftUI](https://developer.apple.com/videos/play/wwdc2022/10056/).
- **Readable controls.** Keep a compact group of calorie values and a ring, limit bar widths, and reserve more height for Weight. Give the two Weight periods separate targets where space allows. Keep setup actions near their prompts and allow scrolling in short windows. Use standard buttons and localized labels for pointer, keyboard, and assistive input. See [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility), [Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards), and [Pointing devices](https://developer.apple.com/design/human-interface-guidelines/pointing-devices).
- **Sharing.** The existing CloudKit runtime is iPhone-only. Explain availability in iPad Settings so it doesn't compete with daily measurements. The device check here describes a product capability. It doesn't determine card layout.

The width thresholds and proportions above are Count.kcal design choices. Check widths on both sides of each transition with a historical date, a monthly Weight selection, reordered cards, and Steps hidden. Preserve the selected date and displayed period through interactive resizing.

## iPhone Duo

Apple confirms the product name and dynamic resizing on the inner and outer displays in [Prepare for iPhone Duo](https://developer.apple.com/iphone-duo/prepare/). The [Xcode 27.2 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_2-release-notes) and this Mac's installed runtimes confirm simulator support. The local Duo uses the separate iOS 27.2 runtime for iPhone19,4. A regular-width iPhone still has phone sharing capabilities.

Preserve selection when the display changes. Let native bars account for asymmetric safe areas, and check text-only toolbar content separately from symbol buttons. Inspect the fold on the actual Duo simulator before introducing displacement. See Apple's [Duo design guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo), [Raise the bar with iPhone Duo](https://developer.apple.com/videos/play/tech-talks/111462/), and [Strike a pose](https://developer.apple.com/videos/play/tech-talks/111463/).

The iPhone Duo simulator exposed a specific problem on the outer display. The day and week scrollers drew part of the next page behind the vertical toolbar. SwiftUI had already reduced the dashboard's proposed width. Subtracting the horizontal safe area a second time truncated four-digit energy totals in German with Swiss number formatting. Clip the horizontal pages to the measured dashboard bounds and keep that full proposed width.

## Regression checks

- On a 744-point iPad mini, complete setup and check the default dashboard at the transition to two columns. On the 12.9-inch iPad Pro, select several dates without dismissing the month. Switch between portrait, landscape and a smaller window while viewing a past day. Check a six-week month, calendar collapse and reopening, Settings return, and both Weight periods.
- At accessibility text sizes, scroll from the calorie breakdown to Weight. Check that the dotted average line leaves the individual weight labels legible.
- On Duo, select a past day, unfold the device and close it again. Check the date and energy totals, both edges of the week and day pagers, and the system toolbar at each step.
- Run `DashboardLayoutTests` for all six card orders with Steps visible and hidden. Run `SharingRuntimeTests` on both device families to check the existing iPhone-only publication behavior.
