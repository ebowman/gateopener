# App Store Connect: App Privacy answers (iPhone and watch app)

Enter these under **App Store Connect > Apps > GateOpener > App Privacy**. The
watch app ships inside the iPhone app and is covered by the same answers.
Sources fetched on 2026-12-29:

- **TD-Apple:** <https://telemetrydeck.com/docs/articles/apple-app-privacy/>
- **TD-FAQ:** <https://telemetrydeck.com/faq/analytics-data-privacy/>
- **Apple:** <https://developer.apple.com/app-store/app-privacy-details/>

| Question | Answer | Source |
|---|---|---|
| Do you or your third-party partners collect data from this app? | **Yes** | TD-Apple |
| Data types | **Identifiers: Device ID** and **Usage Data: Product Interaction**, nothing else | TD-Apple (the SDK is used without a custom user identifier, so not "User ID") |
| Device ID: used for | **Analytics** only | TD-Apple |
| Device ID: linked to the user's identity? | **No** | TD-Apple |
| Device ID: used for tracking? | **No** | TD-Apple, TD-FAQ |
| Product Interaction: used for | **Analytics** only | TD-Apple |
| Product Interaction: linked to the user's identity? | **No** | TD-Apple |
| Product Interaction: used for tracking? | **No** | TD-Apple, TD-FAQ |

No App Tracking Transparency prompt is needed, since nothing is used for
tracking
(<https://telemetrydeck.com/docs/articles/app-tracking-transparency/>).

The opt-out switch does not make this data "optional to disclose": Apple's
criteria for that (see Apple) are not met.

## To decide before submitting

TelemetryDeck's guidance names only the two types above. GateOpener's own
signals also carry failure categories and timing ranges, and Apple defines
"Other Diagnostic Data" as "Any other data collected for the purposes of
measuring technical diagnostics related to the app" and "Performance Data" as
"Such as launch time, hang rate, or energy use" (Apple). Declaring one or both
(Analytics, not linked, not tracking) would be the cautious reading. If you do,
add the same types to the app's privacy manifest.

## Outside TelemetryDeck

These answers cover what is sent to TelemetryDeck. The app also sends your
Comelit sign-in and commands to Comelit's cloud to provide its function; the
developer of GateOpener does not receive them, and this page does not declare
them.
