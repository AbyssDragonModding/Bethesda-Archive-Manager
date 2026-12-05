# Changelog

All notable changes to Bethesda Archive Manager are listed here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.1.2] - 2026-12-05

### Fixed

- **v1.1.1 did not start on most PCs** ("VCRUNTIME140D.dll was not found" or "ucrtbased.dll was not found"). The release was linked against Visual Studio's debug runtime, which only exists where Visual Studio is installed. BAM now always uses the normal Visual C++ runtime, and the release workflow refuses to publish a build that needs the debug one.

## [1.1.1] - 2026-12-04

### Added

- **Speed and disk status during jobs.** The status bar shows how fast an extraction or build is going (measured over the last two seconds). When no file has finished for a moment and the files in progress are being written, it says "waiting for the disk to finish writing" with how long it has waited, so a drive that has filled its write cache no longer looks like a frozen job. "Safe mode for damaged archives" now counts the size extracted too.

### Fixed

- **The window could stop updating after a job or after using it.** Frame pacing moved its schedule ahead on every fast frame, so after an extraction or a burst of mouse movement the window slept until that far-off time (minutes after a long extraction) or until the next input. It now never waits more than one 30 fps frame.
- `BAM_UI_STATS` no longer writes its file from the UI thread: on a busy disk the write could freeze the window. It now also notes where the UI thread waits when it stays in one place for more than a second.

## [1.1.0] - 2026-12-04

### Changed

- **Live extraction progress.** While an extraction or build runs, the progress bar and the file count follow the work as it happens, updated every frame instead of four times a second. The "Extracted … files" message appears the moment the job ends.
- **Frame rate follows what you are doing.** While you use the window (moving the mouse, scrolling, clicking or typing) and while a job runs, BAM draws at your monitor's refresh rate. The rest of the time, anything that moves on its own (a toast, say) is drawn at most 30 times a second. A window where nothing changes draws nothing extra.
- **One screen update per frame.** Several changes arriving in the same frame now update the window once instead of once each.
- **The window stays responsive during big jobs.** Extraction and build threads, and the worker processes of "Safe mode for damaged archives", run below normal priority, so the interface always gets the CPU it needs.

### Fixed

- The release workflow now checks out the repository with a plain clone by tag name: `actions/checkout` cannot fetch commits of a SHA-256 repository like this one, so no release could be built before.

### Added

- `BAM_UI_STATS` environment variable: set it to a file path and BAM writes, once a second, how many frames it drew, how often the window was updated and how often the progress was refreshed. Meant for measuring; it does nothing when not set.

## [1.0.0] - 2026-12-04

First release.

- Open and extract `.bsa` and `.ba2` archives of every Bethesda game from Morrowind to Starfield, including texture archives and archives over 4 GB.
- Installed games are detected and listed with their archives; archives can be filtered, and several opened together as one folder tree.
- Texture previews, extraction by button or by dragging files to Explorer.
- Create archives for any supported game, with projects to rebuild them in one click and optional texture optimisation while building.
- New-folder keyboard shortcut in projects.

[Unreleased]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.1.1...HEAD
[1.1.1]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/1.0.0...v1.1.0
[1.0.0]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/releases/tag/1.0.0
