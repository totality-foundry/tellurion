# Changelog

## [Unreleased]

First version of Tellurion, forked from
[LaunchManager v1.8.1](https://github.com/Sean10000/LaunchManager/blob/v1.8.1/CHANGELOG.md).

### Added
- Job groups: show only the jobs you choose, load or unload them together with one password prompt,
  and pick a group to show when the app opens.
- Compose projects and Docker containers in job groups.
- Menu bar panel with group status and controls, an icon that shows failures, and an option to open
  Tellurion at login.
- "Start at login" switch for each job and group.

### Security
- Quote job labels and file paths in every command run as administrator.
- Reject job labels that would write a plist outside the launchd directories.

### Fixed
- Saving a loaded job now reloads it, so the change takes effect.
- Creating a job whose label is already in use no longer overwrites the existing file.
- LaunchDaemons now show their real running state.
- Clearing a log no longer detaches it from the running job.
- Stop no longer force-kills a job that launchd has already restarted, and cancelling the password
  prompt cancels the stop.
- Commands that print more than 64 KB no longer hang the app.

### Removed
- Crontab, Homebrew services, Login Items guide, onboarding, module settings, update checker,
  website links, and the release and Homebrew tap scripts.
