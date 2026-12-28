# Tellurion

A native macOS app for managing long-running services and scheduled scripts on your own Mac, using
launchd.

- **Launch Agents:** browse, create, edit, clone, import and delete LaunchAgents and LaunchDaemons;
  load, start and stop them; see what is running.
- **Groups:** collect related jobs, filter to just those, and load or unload them together. Turn off
  "Start at login" for sets you only want on demand. Groups are saved in the app's settings, not in
  the job files.
- **Docker in groups:** add Compose projects or single containers next to launchd jobs. Load runs
  `docker compose up -d`; Unload runs `docker compose stop` and never removes anything. Whether
  containers start at login is up to their own `restart` setting.
- **Menu bar:** see a group's status and start or stop its jobs without opening the window. The icon
  changes when a job in your startup group fails, or in any group if you haven't chosen one. Closing
  the window leaves Tellurion in the menu bar.
- **Schedules:** calendar, interval and watched-path triggers, edited as a form or as raw XML.
- **Logs:** view and clear a job's stdout/stderr files, or query the system log.
- **Services:** see what is listening on local TCP ports, including published Docker ports, stop it,
  or turn a running process into a LaunchAgent.

Jobs run through launchd, so they keep running when Tellurion is closed. The app makes no network
requests. Changes to jobs in `/Library` ask for an administrator password.

## Requirements

- macOS 15.2 or later
- Xcode 16 or later

## Install

```bash
xcodebuild -project Tellurion.xcodeproj -scheme Tellurion -configuration Release -derivedDataPath build
ditto build/Build/Products/Release/Tellurion.app /Applications/Tellurion.app
```

To sign with your own Apple team, copy `DeveloperSettings.xcconfig.example` to
`DeveloperSettings.xcconfig` and edit it.

## Test

```bash
xcodebuild test -project Tellurion.xcodeproj -scheme Tellurion -destination 'platform=macOS' -only-testing:TellurionTests
```

## Security notes

- Commands that run as root go through `PrivilegeService`. Quote every interpolated value with
  `ShellQuote.quote`.
- Job labels can come from pasted or imported XML. Build plist paths with `PlistService.plistURL`,
  which rejects labels that would escape the launchd directory.

## License

MIT. Tellurion is a fork of LaunchManager by Shi-Cheng Ma; see [LICENSE](LICENSE) and
[NOTICE](NOTICE.md).
