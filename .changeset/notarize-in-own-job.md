---
"swash": patch
---

Releases no longer time out while Apple notarizes the Mac download. The build job sends the app to Apple and goes on to the App Store uploads, and a separate job waits for Apple, staples the ticket and publishes the release.
