# Changelog

All notable changes to Bethesda Archive Manager are listed here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.2.3] - 2026-12-16

### Added

- **Upscale textures with AI.** Right-click textures in an archive or a project › **Upscale with AI…** makes them two or four times bigger with the Real-ESRGAN AI model, adding detail instead of blur, and writes them as new `.dds` files in a folder you pick. **Build Archive…** can upscale a project's textures on the way into the archive too. Choose **Fast** or **Quality**, **2x** or **4x**, and whether transparency is upscaled by the AI or just enlarged. Normal maps stay valid normal maps, grey maps stay grey, packed mask maps are upscaled channel by channel, and flow maps are only enlarged. It all runs locally on your own graphics card: nothing is uploaded, there's no account or online service, and it works offline. It needs an NVIDIA RTX graphics card on Windows or Linux; elsewhere the option is greyed out with the reason. On the command line: `--ai fast|quality`, `--ai-scale 2|4` and `--ai-alpha ai|lanczos`.

- **Archives are built the way Cathedral Assets Optimizer builds them.** New projects now pack a mod the way CAO does, so it loads like the mods people are used to:
  - **Textures get their own archive** in Skyrim SE, Fallout 4 and Starfield: `MyMod.bsa` and `MyMod - Textures.bsa`, or `MyMod - Main.ba2` and `MyMod - Textures.ba2`. Name the archive after your plugin when **Build Archive…** asks, and the other one is named to match. Turn off **Textures in Their Own Archive** to put everything in one archive. Older games always get one archive, as they only load one per plugin.
  - **Very big mods are split** before an archive gets too large for the game: at 2000 MB for a `.bsa` and 4000 MB for a `.ba2`. The next archives are numbered (`MyMod1.bsa`, `MyMod1 - Textures.bsa` …). Each needs a plugin with its own name, such as `MyMod1.esp`, for the game to load it.
  - **Sounds, voices, lip files, compiled scripts, strings and menus are stored uncompressed**, as the game reads them.
  - **Files the game doesn't read from archives are left out** (dimmed in the list): plugins, other archives, readmes and anything else at the top of the folder, `.json` and `.mp3` files, and the `SKSE`, `F4SE`, `MCM` and `fomod` folders. Select one and press **Space** to pack it anyway.
  - **Choose Options From Contents** sets each `.bsa`'s options from what it holds: Retain Strings for meshes, Embed File Names for textures (as Bethesda's own texture archives), and the sound file names kept for sounds. Turn it off to set them yourself.
  - **Textures the game already reads are packed as they are.** When processing textures, a texture already compressed in a format the game reads, with all its mipmaps, is no longer converted again, so it loses no quality. Only uncompressed textures, ones in a format the game can't use, ones missing mipmaps, and downscaled ones are converted. Turn off **Keep textures the game already reads as they are** to convert them all (`--convert-all` on the command line).
  - Projects saved with an older BAM still build one archive with the options they had.
  - On the command line, `--build` splits like CAO too; add `--one-archive` after the target for a single archive.

- **Choose how textures are shrunk.** When you downscale textures while building, the new **Downscale filter** picks how the pixels are blended: Bicubic Mitchell (the default, as before), Bicubic Catmull-Rom, Lanczos 2 and 3, Kaiser (sharper), Bilinear, Box, Gaussian and Cubic B-spline (softer), or Point for hard pixel edges. The **Mipmap filter** offers the same list. On the command line, `--resample NAME` sets the downscale filter (for example `--resample LANCZOS3`) and `--filter NAME` the mipmaps'.

### Changed

- **A clearer file list.** Each file now shows its name with its full path underneath, and the texture type (Diffuse, Normal …) sits on the right of the row. Folders have rows of the same height, so the list stays even.

### Fixed

- **Projects work on Linux.** In a project made from a folder whose files have capital letters in their names (a Mod Organizer 2 `mods` folder, for example), every file showed 0 B and opening one said "file not found". BAM now finds each file under its real name, so previews, opening files and building the archive work. Projects saved with 1.2.2 open fine too, and projects keep working when moved between Windows and Linux.
- **No more games listed twice after uninstalling.** Uninstalling a game can leave its Data folder behind when it holds Creation Club content or mods. BAM listed that leftover as a second copy of the game (for example two "Skyrim SE (Steam)"). A game is now only listed when its exe is there; games you add by hand with **+ Add Game…** are always kept.
- **Double-clicking a `.bsa` or `.ba2` in a project opens it in BAM**, where you can look inside and use **Extract Selected**, instead of handing it to another program.

## [1.2.2] - 2026-12-09

### Added

- **BAM runs on Linux and macOS.** Each release now has three downloads: `windows-x64` for Windows, `linux-x64` for Linux, and `macos` for Macs with Apple silicon or Intel. Opening, previewing, extracting and building archives work as on Windows, and the launcher keeps each one up to date with the download for its own system.
  - **Linux** needs a recent distribution (glibc 2.43 or newer, such as Ubuntu 26.04 or Arch) and runs on X11 or Wayland (through XWayland).
  - **Mac:** the zip holds the **Bethesda Archive Manager** app. The first time, right-click it › **Open**. Settings are kept in `~/Library/Application Support/BethesdaArchiveManager`.
  - **Games are found** in every Steam library (games run with Proton included), and the games installed with Heroic or Lutris, or in Wine prefixes, CrossOver, Whisky and Bottles bottles.
  - Each game shows the icon of its `.exe`, as on Windows.
  - Dragging files out of the window to the file manager works on Windows only for now. On Linux and Mac, use **Extract Selected**.

### Fixed

- **Big compressed archives open much faster the first time.** Opening Skyrim SE's `Skyrim - Textures0.bsa` to `Textures8.bsa` together used to take many seconds when Windows hadn't read those files recently, for example after a restart. It now takes a fraction of a second. This helps every compressed BSA, from Oblivion to Skyrim SE.
- **Huge file lists are quicker to show and filter.** With all of Starfield's mesh and texture archives open together (over 900,000 files), the file list now appears, and updates as you type in the filter, more than twice as fast.
- **Dragging files inside a project moves them.** Dragging files or folders onto another folder in a project used to add a second copy and leave the originals where they were. Now they move to the new folder. This only changes where they go in the archive you build: your files on disk are never moved, renamed or deleted. Folders can now be dragged too, though not into themselves, and a drag that would clash with a name already in the folder does nothing. Dragging project files out to Explorer still copies them.

## [1.2.1] - 2026-12-07

### Added

- **GOG games are found.** Games installed with GOG Galaxy or GOG's offline installers now show up on the left, as Steam games always have: Morrowind, Oblivion, Fallout 3, Fallout: New Vegas, Skyrim Special Edition / Anniversary Edition and Fallout 4.
- **Add a game by hand.** If a game isn't found, click **+ Add Game…** and choose its install folder or its Data folder. BAM recognises the game, or asks you which one it is. The game stays in the list until you right-click its name › **Remove from the List**.
- **Where each game comes from.** A small Steam or GOG logo next to each game's name shows where it was found, and a folder for the ones you added. A game you own in both stores is listed twice, labelled **(Steam)** and **(GOG)**.
- Right-click a game's name to open its Data folder or copy its path.
- **Clear games from the list.** Right-click any game's name › **Remove from the List**, including games BAM found by itself. Its files aren't touched, and the game stays out of the list until you add it again with **+ Add Game…** or click **Auto Detect**.
- **Auto Detect** button above the game list: looks for installed Steam and GOG games again and adds the ones missing from the list.
- **Your settings are kept** in `settings.toml`, next to `Bethesda-Archive-Manager.exe`: your game list and the theme you picked. Updates leave it alone. BAM looks for installed games the first time it starts; after that it opens the list you've made, unless you set `auto_detect = true` in the file (it's off by default).
- **Export textures as PNG, BMP or TGA.** Right-click textures (or a folder) › **Export** › **PNG…**, **BMP…** or **TGA…**. Each one is saved at full size in the folders it has in the archive, with its alpha channel when it uses one.

### Changed

- The theme you pick with the theme button is remembered the next time BAM starts. Switch back to the look your system uses and BAM follows the system again.
- Model export moved into the same **Export** submenu of the right-click menu: **Export › OBJ…** and **Export › FBX…**.

## [1.2.0] - 2026-12-07

### Added

**Updates and the app**

- **Launcher with automatic updates.** Start BAM with `Bethesda-Archive-Manager-Launcher.exe` and it checks GitHub for a newer release, then downloads, checks and installs it by itself, showing its progress. The download must match the checksum GitHub publishes, and the old version is put back if anything fails. Offline, or when GitHub can't be reached, it simply starts the version you have. Hold **Shift** while starting it to turn the check off.
- **App icon** for both exes, in Explorer, on the taskbar and in the title bar.

**Browsing archives**

- **Open every subfolder at once.** Alt + double click a folder to open it and all the folders inside it (again to close them all), or select it and press `*` on the numeric keypad.
- **Texture tags in archives.** The coloured texture-type tags of projects (Diffuse, Normal, Specular …) now show in opened archives too, worked out from each texture's name.
- **Better file filter.** It takes `*`, `?` and `|` like the archive filter, several words must all match, and `tag:` (or `#`) finds textures by type: `tag:normal`, `tag:spec*`, `armor tag:normal`.

**Model previews**

- **3D model previews.** Click a `.nif` file to see the model in the panel on the right, lit and textured, and drag to turn it. Models of every game from Morrowind to Starfield are read. Textures are found the way the game finds them: loose in the Data folder first, then in its archives. Starfield's shapes come from their `.mesh` files and their textures from the game's material database. A few Oblivion models (mostly particle effects) show only the parts that could be read, and their tooltip says so.
- **Large preview.** Double click a preview to open it in a big window of its own. Turn a model any way with the left button, move it with the right or middle button, and zoom on the point under the pointer with the wheel. **R** or a double click goes back to the first view. **Esc**, the **✕** or a click outside the window closes it.
- **View cube.** In the large preview, a small cube in the corner turns with the model. Click a face to look from the front, back, sides, top or bottom, or an edge or corner to look from in between.
- **Preview All.** Select several models (or a folder), right-click › **Preview All**, and they open together in the large preview as one model, each where it sits in the game: a set of armour pieces, say, or a weapon with its mods.
- **See-through, cut-out and glowing parts.** Glass, hair, leaves and fences are cut out or blended as in the game, by the settings in the model, in Fallout 4's and Fallout 76's material files (`.bgsm`, `.bgem`) and in Starfield's materials. Fire, magic and other effects are drawn unlit in their colour, fading towards their edges.
- **Vertex colours.** Models are tinted by the colours painted on their vertices (the shading baked into rocks, trees and buildings), following each game's rules. Starfield models use them where their material says to: as a tint, as the opacity of a see-through part, or blended into an effect's colour and opacity.
- **Every texture map in the large preview.** Models show the maps their game uses, read from the model and its material files the way the game reads them:
  - **Morrowind and Oblivion:** dark, detail, decal, gloss and glow textures, Oblivion's `_g` glow maps, and the shine in the `_n` normal map's alpha.
  - **Fallout 3 and New Vegas:** glow, parallax and environment maps with their masks.
  - **Skyrim and Skyrim Special Edition:** specular colour and strength, glow, parallax, environment maps with their masks, model-space normals (`_msn`), back lighting (`_b`), rim and soft lighting, skin and hair tints, and the tint and detail masks of faces.
  - **Fallout 4:** smooth-spec (`_s`), glow, environment maps with their masks, greyscale to palette (`_grad`), back lighting and subsurface, from the `.bgsm` files.
  - **Fallout 76:** physically based lighting with its reflectance (`_r`) and lighting (`_l`) maps.
  - **Starfield:** roughness, metalness, opacity, ambient occlusion, height and emissive maps.

  Reflections use the model's cube map, the game's default one, or a plain studio. Not drawn yet: Starfield's extra material layers, translucency, Skyrim's multilayer parallax, Fallout 4's wrinkle maps and Morrowind's bump maps.
- **Transparency in texture previews.** See-through pixels show over a checkerboard. In the large preview, the **Alpha** button (or **A**) shows the alpha, hides it (handy when it's a gloss or specular mask) or shows it on its own in grey.
- **Previews in projects.** A project's models and textures preview like an archive's. A model's textures and materials come first from the project's own files, by the paths they'll have in the archive (wherever they sit on disk, and as renamed in the project), then from the mod's folder, then from the game the project builds for, so a mod's meshes show what the built archive will show. Exporting and **Preview All** find them the same way.

**Getting models out**

- **Export models as OBJ or FBX.** Right-click `.nif` files (or a folder) › **Export as OBJ…** or **Export as FBX…** writes each model with its textures as PNG files, connected to its materials (colour, normal map, and the alpha of see-through parts), ready for Blender and other 3D programs. Each part becomes its own object, with its vertex colours. FBX files import at the model's real size; OBJ files keep the game's units. Works for every game from Morrowind to Starfield, from archives and projects, and from the command line with `--export-model`.
- **Extract a model with what it uses.** With **Include textures and materials of models** on (under **Extracting**), **Extract Selected** also brings out the selected models' textures, their material files and the textures those name, and Starfield's `.mesh` files, keeping their folders so the result works as a mod.

### Fixed

- **Starfield models opened by double click now load in NifSkope.** Their shapes live in separate `.mesh` files, which are now copied out with the model so NifSkope finds them.
- **Long archive names ran under the filter box.** The name now has its own row above the filter box, and a name still too long is shortened in the middle, with the full name in its tooltip.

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

[Unreleased]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.2.3...HEAD
[1.2.3]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.2.2...v1.2.3
[1.2.2]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.2.1...v1.2.2
[1.2.1]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.2.0...v1.2.1
[1.2.0]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.1.2...v1.2.0
[1.1.2]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.1.1...v1.1.2
[1.1.1]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/compare/1.0.0...v1.1.0
[1.0.0]: https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/releases/tag/1.0.0
