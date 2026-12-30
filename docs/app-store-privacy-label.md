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
| Data types | **Identifiers: Device ID** and **Usage Data: Product Interaction**, plus the two Diagnostics types below | TD-Apple (the SDK is used without a custom user identifier, so not "User ID") |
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

## Diagnostics types (decided 2026-12-30)

TelemetryDeck's guidance names only Device ID and Product Interaction.
GateOpener's own signals also carry failure categories and timing ranges, and
Apple defines "Other Diagnostic Data" as "Any other data collected for the
purposes of measuring technical diagnostics related to the app" and
"Performance Data" as "Such as launch time, hang rate, or energy use" (Apple).
Taking the cautious reading, the label also declares **Diagnostics: Performance
Data** and **Diagnostics: Other Diagnostic Data**, each Analytics only, not
linked, not used for tracking. The iOS and watch privacy manifests declare the
same four types.

## Outside TelemetryDeck

These answers cover what is sent to TelemetryDeck. The app also sends your
Comelit sign-in and commands to Comelit's cloud to provide its function; the
developer of GateOpener does not receive them, and this page does not declare
them.
