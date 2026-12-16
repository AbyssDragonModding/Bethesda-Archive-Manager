# AGENTS.md: Bethesda Archive Manager (BAM)

Guidance for AI coding agents working on this repository. It comes from the original
design document and is updated to match what is built today. When the two differ,
the code wins; fix this file when you change something it describes.

## 1. Project overview

- **What it is:** a fast, modern desktop app for inspecting, extracting and creating
  Bethesda game archives across generations, from BSA to BA2 and from Morrowind to Starfield.
- **Language:** C3 0.8.6 (`c3c`).
- **GUI:** Raven, vendored in `lib/raven.c3l`. The C3 bindings are in `lib/raven.c3l/src/raven.c3`.
- **Platforms:** Windows x64, Linux x64 and macOS (one universal build for Apple silicon
  and Intel). Win32-only code sits behind `@feat(WIN32)` or `$if env::WIN32:`, with a
  working Linux/macOS version beside it (`@feat(!WIN32)`, `env::DARWIN` where macOS
  differs). Keep new platform code behind the same guards, and type-check the other systems
  from Windows with `-C` (section 2). Windows is checked in the running app; Linux in Docker
  (`ubuntu:26.04`: tests, the release build and package, and the app under Xvfb with
  `mesa-vulkan-drivers`, since Raven draws with Vulkan and needs a display even for
  `--check-ui`); macOS only by type-checks and the release workflow.
- **Raven per system** (`lib/raven.c3l/linked-libs/<target>`): `raven.dll` (Windows),
  `libraven.so.0` (Linux, X11 only: Wayland desktops run it through XWayland; it needs
  **glibc 2.43+**, so the Linux build runs on new distributions only), and one universal
  `libraven.0.dylib` (macOS, in `macos-x64`). The shipped Raven libraries predate some of the
  bindings: none exports `Rdrag_begin_external` / `Rdrag_external_supported`, so dragging
  files out of the window is Windows-only (the shell's drag, `platform::drag_files`).
  A binding the library lacks links on Windows only if unused; on Linux it fails to link. The vendored `manifest.json` was changed: the
  Unix libraries are named `raven` (c3c adds the `lib`), and `macos-aarch64` is listed.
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
- The release targets also run `copy-release-files` (`copy-release-files-linux` on Linux),
  so `build/release` runs complete like the release zip: `models/` (the AI upscaling
  weights and their licence), `README.md`, `LICENSE` and `LICENSE-raven`. It writes no
  `version.txt`, so the launcher treats the folder as a developer build and never updates it.
- The targets above are Windows-only (Win32 libraries, the `.res` icon, `xcopy`). Linux and
  macOS have their own, named (c3c has no per-system settings):

  ```sh
  c3c build Bethesda-Archive-Manager-Linux --trust=full           # Linux, into build/
  c3c build Bethesda-Archive-Manager-Linux-Release --trust=full   # -O3, into build/release/
  c3c build Bethesda-Archive-Manager-macOS --trust=full           # this Mac's CPU
  c3c build Bethesda-Archive-Manager-macOS-Release --trust=full --target macos-x64
  ```

  Each builds its launcher too and copies Raven's library next to the exes
  (`copy-raven-linux` / `copy-raven-macos`, with `cp`). The exes find it there by rpath:
  `$ORIGIN` on Linux (given in `resources/linux/rpath.rsp`, a response file, so no shell
  expands the `$`), `@executable_path` on macOS. On Linux, `c3c test` may need
  `LD_LIBRARY_PATH=lib/raven.c3l/linked-libs/linux-x64`. On an Apple silicon Mac, copy the
  dylibs of `linked-libs/macos-x64` into `linked-libs/macos-aarch64` (not in git) before
  `c3c test`, as `copy-raven-macos` does for builds.
- **Checking the other systems from Windows:** `c3c build Bethesda-Archive-Manager --target
  linux-x64 -C --trust=full` (and `macos-aarch64`, and `Bethesda-Archive-Manager-Tests`)
  type-checks the Linux / macOS code without linking. Linking needs that system.
- If linking fails with "permission denied", the app is still running. Close it first,
  for example with `Stop-Process -Name Bethesda-Archive-Manager`.
- The exe icon comes from `resources/icons/app-icon.res`. Rebuild it with
  `scripts/make_icon.py` after changing `app-icon.png`.
- The app also has a command-line mode (`bam --extract …`, `--worker-extract`), described
  at the top of `src/app.c3`.
- Releases are built by `.github/workflows/release.yml`: a job per system (Windows; Linux
  in an `ubuntu:26.04` container for glibc 2.43; macOS building arm64 and x64 and joining
  them with `lipo` into `Bethesda Archive Manager.app`, Info.plist from
  `resources/macos/Info.plist`), then a `publish` job that makes the release from a tag with
  every zip that built (Windows required). Run it by hand with `workflow_dispatch` to get
  the zips as artifacts without a release. Add each user-visible change to `CHANGELOG.md`.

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
- **Virtualization:** the main file list (`src/gui/file_list.c3`) is one Raven `Custom`
  drawn by hand, not a `TreeView` (whose rows hold one line): a file's name over its
  path, its texture type's pill on the right, folders in rows of the same height. It keeps the nodes of
  the open folders in order (`FileList.rows`, `tops`) and paints only the rows on
  screen, so archives with hundreds of thousands of files scroll without lag. Don't add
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
  faults, SEH exceptions (Windows) and SIGSEGV / SIGBUS / SIGFPE / SIGILL / SIGABRT (Linux, macOS), and writes the stack trace, app state and thread context to crash
  log files. The release build is -O3 but keeps panic messages and backtraces, so
  crash reports stay useful.

## 4. Supported formats

| Format | Games | Notes |
|---|---|---|
| BSA v103 (TES3) | Morrowind | uncompressed |
| BSA v103/104 | Oblivion, Fallout 3, New Vegas, Skyrim LE | zlib; a compressed entry stores a 4-byte raw size first, and empty files have size 0 and no stream |
| BSA v105 | Skyrim SE/AE | LZ4 frame |
| BA2 GNRL / DX10 | Fallout 4, Fallout 76, Starfield | zlib; Starfield v3 also LZ4 block |

- Opening a compressed BSA reads the 4-byte raw size at the start of every file's data,
  a page per file across the whole archive. `parse_tes4` collects those offsets from the
  records first and hands them to `formats::readahead` (`src/formats/readahead.c3`,
  `PrefetchVirtualMemory` on Windows, `madvise(MADV_WILLNEED)` on Linux and macOS), so a
  cold archive's pages arrive in parallel instead of
  one page fault at a time (Textures0–8: about 2.9 s down to 0.17 s cold). Keep new
  scattered reads at open time behind the same read-ahead.
- The codecs are in `src/formats/compression.c3`. LZMA, from the original design, is not
  implemented. Console-only formats are not supported.
- **Textures** (`src/textures/`): DDS reading and writing, BC1–BC7 encode and decode, and
  resampling. There are per-game presets for the texture-processing dialog.
  `resample.c3` is one separable resampler with a `Filter` per kernel (Mitchell, the
  default, Catmull-Rom, B-spline, triangle, box, point, Gaussian, Lanczos 2/3, Kaiser);
  `TextureSettings.downscale_filter` drives the downscale (`--resample`), `filter` the
  mipmaps (`--filter`). New filters go at the end of the enum: the dialog selects by ordinal.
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
- **Archive sets like CAO** (`src/formats/split.c3`): a build follows Cathedral Assets
  Optimizer (CAO 7 / bethutil `btu::bsa`). `role_of` sorts each path into STANDARD,
  TEXTURE (own archive: SSE, BA2 DX10), INCOMPRESSIBLE (stored) or LEFT_OUT (dimmed at
  staging); `plan_archives` splits textures and caps each archive (`max_archive_size`:
  2000 MiB BSA, 4000 MiB BA2) by on-disk size, in path order; `archive_name` / `plan_path`
  give CAO's names (`Mod.bsa`, `Mod - Textures.bsa`, `Mod - Main.ba2`, numbered `Mod1…`).
  `jobs::start_build` writes the set one archive after another and deletes it whole on
  failure. `BuildOptions.split_textures` and `auto_flags` (per-archive retain strings /
  embed names / retain file names from contents, `Builder.auto_flags`) are on for new
  projects and off for manifests without those keys. Not copied from CAO: dummy plugins,
  largest-first filling, compressed-size limits, FNV's no-compression profile.
  `TextureSettings.keep_compatible` (on by default) keeps textures `game_reads` accepts,
  CAO's format whitelist, unless downscaled or missing mipmaps.
- **Projects** (`src/core/project.c3`): `.bamproj` build manifests that hold
  work-in-progress archives. `StagedFile.path` is the archive path (lower case);
  `StagedFile.disk` keeps the file's name as it is on disk, and the manifest is written
  with that case. Manifests from 1.2.2 hold lower-case paths: on Linux `Project.load`
  finds them with `platform::NocaseLookup` (lists each folder once). Every read of a
  staged file goes through `Project.location`.
- **AI upscaling** (`src/upscale/`, ported from the TextureUp project): Real-ESRGAN on
  the GPU with Vulkan compute and `VK_KHR_cooperative_matrix` (fp16 16×16×16 tiles;
  buffers by device address in push constants, no descriptor sets). Files:
  `loader.c3` loads the Vulkan loader at run time (`LoadLibrary` / `dlopen` of
  `vulkan-1.dll`, `libvulkan.so.1`, `libvulkan.1.dylib`) into the table `gpu::api`
  (`vk_api.c3`, generated by `scripts/gen_vk_api.py` from `lib/vulkan.c3l`), so the app
  starts without a Vulkan driver; the vendored `lib/vulkan.c3l/manifest.json` was changed
  to link nothing. `gpu.c3` picks a device (Vulkan 1.3, the extension, fp16 coopmat;
  discrete first, compute-only queue family) and `probe()`s it; `network.c3` builds the
  two networks (Fast: SRVGGNetCompact `realesr-general-x4v3`; Quality: RRDBNet
  `RealESRGAN_x4plus`, both 4x) from the SPIR-V in `resources/shaders/*.spv` (embedded);
  `tiling.c3` cuts 512 px tiles with a 16 px overlap (mirrored edges) and halves the tile
  on GPU out-of-memory; `weights.c3` reads the `.tuw` files; `upscale.c3` is the
  service: one GPU thread (normal priority, not the pool, so the pool's 90% CPU cap never
  stalls the GPU queue) owns Vulkan, pool workers post passes to it and wait, at most
  `MAX_IN_FLIGHT` (2) textures hold their big float buffers at a time, and the GPU is
  released after each job. `upscale_image` keeps TextureUp's rules per `TexTag`
  (`textures::ai_method`): RGB through the network in stored sRGB values, grey maps kept
  grey, packed masks (metal, roughness, AO, height, gloss, opacity, env mask) one channel
  at a time, flow maps Lanczos only, normal maps renormalised (Z clamped unless
  model-space); alpha by the network or Lanczos. 2x is the network's 4x halved with a float
  Lanczos3; that and `compose` run in row chunks on the caller and free pool workers
  (`par_rows`, which never waits on a busy pool). Errors are faults (`NO_VULKAN`,
  `NO_DEVICE`, `NO_COOPMAT`, `MODELS_MISSING`, `TOO_LARGE` …); `upscale::status()` /
  `check_async()` (started at app start) give the dialog its greyed-out reason.
  - **Hooks:** `TextureSettings.ai` (`AiUpscale`, `src/textures/ai.c3`) makes
    `textures::process` upscale instead of downscale; builds use it as is, and right click
    › **Upscale with AI…** (`gui/upscale_textures.c3`, `UPSCALE_TEXTURES` /
    `UPSCALE_CONFIRMED`) runs `jobs::start_upscale` (`JobKind.UPSCALE`) into a folder. The
    texture dialog has an AI row and an upscale mode (`show_texture_dialog(…, true)`).
    CLI: `--ai`, `--ai-scale`, `--ai-alpha` with `--convert-texture` / `--build --textures`.
  - **Weights** are not embedded: `models/realesr-general-x4v3.tuw` (2.4 MB) and
    `models/realesrgan-x4plus.tuw` (33 MB) sit beside the exe (`models_dir()` also looks in
    the bundle's `Resources/models` and `../models`), with `models/LICENSE-Real-ESRGAN`
    (BSD-3, must ship with them; the release zips for Windows and Linux copy the folder).
    They are TUW2: TextureUp's `scripts/convert_pth.py` makes TUW1 (f32) from the
    PyTorch `.pth`, and `scripts/convert_tuw.py` turns that into TUW2 (conv weights fp16,
    round to nearest even; biases and PReLU f32), half the size, the same output.
  - **Shaders:** GLSL in `shaders/`, compiled to `resources/shaders/*.spv` with
    `scripts/build_shaders.ps1` (needs `glslc` from the Vulkan SDK); run it after changing
    a shader, the `.spv` files are checked in and embedded.
  - Checked on an RTX 4080 SUPER against TextureUp on Skyrim's `femalebody_1.dds` and
    `_msn.dds` (2048 → 4096, BC1): 83–85 dB PSNR between the two outputs; Fast about 1.3 s
    a texture in one process (TextureUp 0.75 s: BAM's BC1 encoder and mip chain are
    slower), Quality about 6 s (TextureUp 5.4 s). `test/upscale_test.c3` runs without a GPU
    (weights, tiling seams, normals, channels); its GPU test compares with a CPU reference
    and is skipped without a device or the models. Not done: macOS (MoltenVK has no
    cooperative matrices), non-NVIDIA cards are untested.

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
  whose game folders are recognised by the game's exe. On Linux and macOS: the Steam
  libraries of `~/.steam/steam`, `~/.local/share/Steam` (also Flatpak and Snap) and
  `~/Library/Application Support/Steam` (Proton games are in the library itself), the
  install paths in Heroic's and Legendary's `installed.json` and Lutris' game `.yml` files,
  and the GOG / Bethesda.net / Steam folders inside Wine prefixes (`wine_prefixes`:
  `~/.wine`, `$WINEPREFIX`, Lutris', Heroic's, Proton's `compatdata`, CrossOver, Whisky and
  Bottles). Linux file names mind case, so files are looked up with
  `platform::find_nocase` (`src/platform/paths.c3`): the Data folder, the exe, and loose
  textures in `meshes::find_file`. Every install is listed;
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
  `settings.toml` beside the exe (`settings::folder`; `settings_dir()` when the exe's path
  is unknown, when its folder can't be written to (Linux), and always on macOS, where the
  exe is inside the app bundle; updates never replace it, `update.c3`) holds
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
│                     components.c3 (custom widgets, dialogs), file_list.c3
│                     (the main file list), preview*.c3,
│                     texture_dialog.c3, prefetch.c3, convert.c3 (model export),
│                     preview_all.c3, view_cube.c3, export_textures.c3,
│                     upscale_textures.c3 (right click › Upscale with AI)
├── core/             threading, jobs, cache (LRU), detection, project,
│                     filetree, pattern (filters), settings (settings.toml)
├── formats/          archive.c3 (common Archive), bsa.c3, ba2.c3, builder.c3, split.c3 (CAO sets),
│                     compression.c3, dds.c3, binary.c3
├── textures/         BC codecs, image, resampling, presets, processing, PNG / BMP / TGA writing,
│                     ai.c3 (AI upscale settings, method per texture type)
├── upscale/          AI upscaling on the GPU: Vulkan loader, device, networks, tiling, weights,
│                     the GPU service thread (upscale.c3)
├── meshes/           NIF and Starfield models, materials, rasterizer, related files,
│                     OBJ / FBX export
├── platform/         per-system helpers: console/args/own exe path, exe icons (Windows API;
│                     pe_icon.c3 reads them from the .exe elsewhere), shell drag-out,
│                     case-insensitive paths (paths.c3)
├── update/           release check and install (shared with the launcher): asset per
│                     system (asset_name, PLATFORM), macOS bundle prefix (ZIP_PREFIX)
└── diagnostics/      error reports, logging, crash handler
launcher/             the updater exe: checks GitHub releases, installs, starts the app
                      (http.c3: WinHTTP on Windows, the curl command on Linux and macOS)
resources/ui/         XML layouts      resources/icons/  SVG and app icons
resources/shaders/    SPIR-V of shaders/ (GLSL)   models/  AI weights (.tuw) + licence
lib/vulkan.c3l/       Vulkan bindings (types only: the loader is opened at run time)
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
