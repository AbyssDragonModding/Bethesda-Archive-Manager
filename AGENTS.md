# AGENTS.md: Bethesda Archive Manager (BAM)

Guidance for AI coding agents working on this repository. It comes from the original
design document and is updated to match what is built today. When the two differ,
the code wins; fix this file when you change something it describes.

## 1. Project overview

- **What it is:** a fast, modern desktop app for inspecting, extracting and creating
  Bethesda game archives across generations, from BSA to BA2 and from Morrowind to Starfield.
- **Language:** C3 0.8.6 (`c3c`).
- **GUI:** Raven, vendored in `lib/raven.c3l`. The C3 bindings are in `lib/raven.c3l/src/raven.c3`.
- **Platforms:** the goal is Windows, Linux and macOS. **Today only Windows x64 is built
  and shipped.** Win32-only code sits behind `@feat(WIN32)` or `$if env::WIN32:`, and
  usually has a portable fallback. Keep new platform code behind the same guards.
- **Audience:** modders. `README.md` is written for them and has no technical detail;
  keep it that way. Technical notes go here or in code comments.

## 2. Build, run and test

```powershell
c3c build --trust=full                                   # app + launcher, -O1, into build/
c3c build Bethesda-Archive-Manager-Release --trust=full  # -O3 release, into build/release/
c3c test                                                 # unit tests (test/), no Raven needed
```

- `--trust=full` is required for builds: the `copy-raven-dll` prepare step runs `xcopy`
  to put `raven.dll` next to the exes.
- If linking fails with "permission denied", the app is still running. Close it first,
  for example with `Stop-Process -Name Bethesda-Archive-Manager`.
- The exe icon comes from `resources/icons/app-icon.res`. Rebuild it with
  `scripts/make_icon.py` after changing `app-icon.png`.
- The app also has a command-line mode (`bam --extract …`, `--worker-extract`), described
  at the top of `src/app.c3`.
- Releases are built by `.github/workflows/release.yml`. Add each user-visible change to
  `CHANGELOG.md`.

## 3. Architecture

### 3.1 UI layer: modified Elm (Model-View-Update)

- **View:** declarative XML layouts in `resources/ui/*.xml`, embedded with `$embed`
  (see `src/gui/components.c3`).
- **Update:** widget callbacks build a `Msg` (`MsgKind` in `src/gui/state.c3`) and call
  `Model.update()`. Update is a method on the `Model` struct, not a free function. It
  changes state and sets `DIRTY_*` flags.
- **Render:** `View.render()` in `src/gui/view.c3` refreshes only the widgets whose
  dirty flags are set.
- **Guarding against feedback:** setting widget text from code must not fire the change
  handler again. Do the set while `view.rendering` is true, and have handlers return
  early when it is.
- **Pacing** (top of `src/gui/view.c3`): while the user is interacting or a job is
  running, frames follow vsync. Otherwise, things that move on their own redraw at
  most 30 times a second (`UNATTENDED_FPS`), and an idle window draws nothing.
  Background jobs report progress through atomics that the render step reads. Never
  block the UI thread on IO.
- **Look:** the app follows the OS dark or light mode (`Look.NATIVE_DARK` / `NATIVE_LIGHT`)
  and uses a custom title bar (`CustomHeader="true"` with a `HeaderBar`).
- **Virtualization:** the main file grid builds rows only for what is on screen, so
  archives with hundreds of thousands of files scroll without lag. Don't add
  per-file widgets.

### 3.2 Concurrency and performance

- **Task pool** (`src/core/threading.c3`): `pool()` starts `floor(cores × 0.9)` workers
  and a monitor thread. When the process goes over the **90% CPU cap**, workers pause
  between tasks. Use `TaskPool.submit` / `parallel_for` with a `Batch` for cancellation
  and waiting. Don't start raw threads for archive work.
- **Jobs** (`src/core/jobs.c3`): extraction and building run as a `Job`, with state,
  progress, a cancel flag and per-item errors (`Job.record_error`).
- **Worker processes:** big extractions can run in child processes
  (`--worker-extract`), where isolating the work makes it faster or more stable.
- **Caching** (`src/core/cache.c3`, `LruCache{T}`): an in-memory LRU for open archives,
  decompressed headers (such as DDS headers) and previews.

### 3.3 Errors and diagnostics

- Use C3 faults and optionals (`?`, `!`, `catch`), not null returns or sentinel values.
- **User-facing errors** (`src/diagnostics/error.c3`): `@report(fault, subject)` builds an
  `ErrorReport` with a readable title and description, a remediation hint chosen from
  the error class, and debug context (`File`, `Function`, `Line`). It is shown in
  `resources/ui/error_dialog.xml`.
- **Logging:** use `log_info` / `log_error`. The `$$FILE`/`$$FUNC`/`$$LINE` defaults
  fill in the context for you.
- **Crash handler** (`src/diagnostics/crash_handler.c3`): catches unhandled
  faults and signals, and writes the stack trace, app state and thread context to crash
  log files. The release build is -O3 but keeps panic messages and backtraces, so
  crash reports stay useful.

## 4. Supported formats

| Format | Games | Notes |
|---|---|---|
| BSA v103 (TES3) | Morrowind | uncompressed |
| BSA v103/104 | Oblivion, Fallout 3, New Vegas, Skyrim LE | zlib; a compressed entry stores a 4-byte raw size first, and empty files have size 0 and no stream |
| BSA v105 | Skyrim SE/AE | LZ4 frame |
| BA2 GNRL / DX10 | Fallout 4, Fallout 76, Starfield | zlib; Starfield v3 also LZ4 block |

- The codecs are in `src/formats/compression.c3`. LZMA, from the original design, is not
  implemented. Console-only formats are not supported.
- **Textures** (`src/textures/`): DDS reading and writing, BC1–BC7 encode and decode, and
  resampling. There are per-game presets for the texture-processing dialog.
- **Models** (`src/meshes/`): NIF (old and new versions), Starfield meshes and
  materials (`.bgsm`/`.bgem`/`.mat`), a software rasterizer for previews, and a resolver
  that finds a model's textures and materials so they can be extracted with it.
- **Lighting maps** (large preview): each `Part` has a `Look` (`nif.c3`), the shader
  settings read from the model (Skyrim / Fallout 4 `BSLightingShaderProperty`, Fallout 3
  `BSShaderPPLightingProperty`, old `NiTexturingProperty` / `NiMaterialProperty`) or its
  material file (`bgsm_look`, Starfield `starfield_look`), and the paths of its maps by
  `LightMap` kind. `load_maps` (`textures.c3`) decodes them (cube maps as six stacked faces);
  `draw_lit` (`raster.c3`) uses them, following NifSkope's shaders for each game. Texture
  jobs copy parts with `Part.copy_for_maps` and give material looks back with `Mesh.set_look`.
  Not drawn: Starfield's extra material layers and blend masks, translucency, Skyrim's
  multilayer parallax, Fallout 4 wrinkle maps, Morrowind bump maps, second UV sets.
- **Large preview extras:** `open_big_model` (`preview_dialog.c3`) opens any mesh, not
  just the details panel's. Preview All (`gui/preview_all.c3`) merges the selected models
  with `Mesh.append`. The view cube's geometry and picking are `meshes/view_cube.c3`
  (`cube_pick`, `looking_from`); `gui/view_cube.c3` paints it.
- **Texture folders:** a `data_dir` may list folders split by `;`. `find_file` looks for
  loose files in each, and in archives (and Starfield's databases) only in the last
  (`archive_dir`). The entry `meshes::PROJECT_FILES` (`@project`) stands for the open
  project's files by archive path (`set_project_files`, which `Model.share_project_files`
  calls before a project preview, export or Preview All). `Model.model_data_dir`
  (`convert.c3`) gives a project's model `@project`, its folder, then the Data folder of
  the game the project builds for.
- **Model export** (`src/meshes/export.c3`, GUI in `src/gui/convert.c3`): OBJ + MTL and
  binary FBX 7.4, one object per part, textures written as PNG (`src/textures/png.c3`).
  OBJ is Y up in game units; FBX is Z up with its unit scale set to the game's (70 units
  a metre; Starfield metres). Checked by importing into Blender. Colour textures of
  opaque parts are written without alpha, because Blender's FBX importer turns any alpha
  into transparency.
- **Texture export** (`src/gui/export_textures.c3`, right click › Export › Textures): the
  selected `.dds` files decoded at full size (`decode_for_view` with `uint::max`) and
  written by `encode_picture` (`src/textures/picture.c3`: PNG, BMP, TGA) under their
  archive folders. The right-click menus build one **Export** submenu with Models and
  Textures parts (`add_export_items` in `components.c3`).
- **Projects** (`src/core/project.c3`): `.bamproj` build manifests that hold
  work-in-progress archives.

## 5. GUI layout

```
+------------------------------------------------------------------------------+
| Title bar / toolbar (custom HeaderBar: project name, actions, window buttons) |
+------------------+----------------------------------------+------------------+
| Left: games      | Main: archive contents                 | Right: build     |
| [icon] Skyrim    | [Extract Selected] [Extract All]       | Target version   |
|   archives…      | [x] name              | size | type    | Compression      |
| [icon] Fallout 4 | (virtualized grid)                     | Options, project |
+------------------+----------------------------------------+------------------+
| Status bar: game | selection | job progress, speed | CPU                     |
+------------------------------------------------------------------------------+
```

- **Left pane:** the games found through registry keys and default paths
  (`src/core/detection.c3`): Bethesda's and GOG's registry keys (`GOG.com\Games\<id>`,
  ids from gogdb.org in `GameDef.gog_ids`), every Steam library, and the GOG folders,
  whose game folders are recognised by the game's exe. Every install is listed;
  `store_of` tells Steam from GOG by the folder itself (`goggame-*` files, `steamapps`),
  and a game listed twice gets the store in its title (`DetectedGame.label`). Games that
  aren't installed are hidden. Each game is a collapsible header with the game's icon,
  title and store logo (`resources/icons/store-*.svg`, drawn in currentColor), and it
  opens to the stock archives in its Data folder. Right-click a title for its menu.
- **Games added by hand:** **+ Add Game…** (`ADD_GAME` / `ADD_GAME_AS` / `REMOVE_GAME`)
  asks for a folder; `identify_folder` tells the game by its exe or a marker archive,
  else a menu asks (`show_game_picker`). They are opened with `open_folder` (install
  or Data folder). Any game can be removed (`REMOVE_GAME`); it stays out until it is
  added again or **Auto Detect** (`AUTO_DETECT`, `Model.auto_detect`) finds it.
  Adding, removing or detecting sets `DIRTY_GAME_LIST`, which builds the explorer
  again (`rebuild_game_list`).
- **The game list is saved:** detection (`detect_all`) runs only on the first start
  (no settings.toml: `UserSettings.exists` false), on Auto Detect, and at every start
  when the user sets `auto_detect = true` (off by default, so a list the user made is
  left alone). It adds the games missing from the list (`merge_games`). Otherwise the list comes from settings.toml
  (`open_saved_games`). An entry whose folder can't be opened is kept in the file but
  not shown, so a game on an unplugged drive comes back with it.
- **User settings** (`src/core/settings.c3`, `UserSettings` in `Model.settings`):
  `settings.toml` beside the exe (`settings::folder`; `settings_dir()` only when the
  exe's path is unknown; updates never replace it, `update.c3`) holds
  `theme` (system / dark / light), `auto_detect` and `[[games]]` (game, store, Data
  folder: `SavedGame`). A small TOML reader that skips what it doesn't know; the whole
  file is rewritten on each change. The launcher's `launcher.ini` (`update.c3`) is
  separate.
- **Main pane:** a virtualized tree and table of paths, sizes and types. The checkboxes
  do two jobs: they pick files for extraction, and they pick files to include in an
  archive build. Double-clicking a texture or model opens the large preview dialog.
- **Right pane:** build options that change with the target format (BSA or BA2, version,
  codec), and the project panel for creating, saving and loading `.bamproj` files.

## 6. Code map

```
src/
├── app.c3            entry point: GUI start-up and the command-line modes
├── gui/              state.c3 (Model, Msg, update), view.c3 (View, render),
│                     components.c3 (custom widgets, dialogs), preview*.c3,
│                     texture_dialog.c3, prefetch.c3, convert.c3 (model export),
│                     preview_all.c3, view_cube.c3, export_textures.c3
├── core/             threading, jobs, cache (LRU), detection, project,
│                     filetree, pattern (filters), settings (settings.toml)
├── formats/          archive.c3 (common Archive), bsa.c3, ba2.c3, builder.c3,
│                     compression.c3, dds.c3, binary.c3
├── textures/         BC codecs, image, resampling, presets, processing, PNG / BMP / TGA writing
├── meshes/           NIF and Starfield models, materials, rasterizer, related files,
│                     OBJ / FBX export
├── platform/         Win32 helpers: console/args, exe icons, shell drag-out
├── update/           release check and install (shared with the launcher)
└── diagnostics/      error reports, logging, crash handler
launcher/             the updater exe: checks GitHub releases, installs, starts the app
resources/ui/         XML layouts      resources/icons/  SVG and app icons
test/                 unit tests (c3c test)
```

## 7. C3 style rules

- **Struct methods:** prefer `thing.action()` (`fn void Thing.action(&self)`) over free
  functions like `action(Thing*)`.
- **Memory:** make ownership clear. Pass an `Allocator` to anything that returns
  memory, free with `defer`, and use `@pool` / `tmem` for scratch work. Use
  `alloc::alloc_array(allocator, T, n)` for arrays.
- **Safety:** use optionals and faults, check bounds, and never assume archive data is
  valid. Corrupt input must produce an error report, not a crash.
- **C3 0.8.6 details:** use `::` for type properties (`int::max`), cast explicitly, and
  watch string escapes (`"\\"`).
- **Comments** say why, not what. Keep the existing short module header comments.

## 8. Working rules for agents

- Run `c3c test` and `c3c build --trust=full` before calling a change done, and add tests
  in `test/` for format or logic changes.
- Check UI changes in the running app. Screenshots must show only the app window, never
  the whole screen.
- Don't download or add packages or libraries without asking the user first.
- Commit or push only when the user asks.
- When you add a game, format or feature, update `CHANGELOG.md`, update `README.md` in
  modder-friendly words, and update this file if the architecture changed.
