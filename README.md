# Bethesda Archive Manager (BAM)

Bethesda games keep their meshes, textures, sounds and scripts packed inside **archive files** (`.bsa` and `.ba2`). BAM lets you look inside those archives, copy files out of them, and pack your own mod into a new archive, for every Bethesda game from Morrowind to Starfield, in one fast app.
<img width="1742" height="1004" alt="image" src="resources/images/app_gui.png" />

## Getting started

BAM runs on Windows, Linux and macOS. Each [release](https://github.com/AbyssDragonModding/Bethesda-Archive-Manager/releases/latest) has one download for each:

| Your computer | Download |
|---|---|
| Windows (64-bit) | `Bethesda-Archive-Manager-…-windows-x64.zip` |
| Linux (64-bit) | `Bethesda-Archive-Manager-…-linux-x64.zip` |
| Mac (Apple silicon or Intel) | `Bethesda-Archive-Manager-…-macos.zip` |

**Windows**

1. Unpack the zip into a folder of its own (one you can write to, so not `Program Files`).
2. Run `Bethesda-Archive-Manager-Launcher.exe`. Pin it to the taskbar or make a shortcut to it if you like.

**Linux**

1. Unpack the zip into a folder of its own in your home folder, for example `~/Apps/BAM`.
2. Run `Bethesda-Archive-Manager-Launcher` (double-click it, or start it from a terminal).

BAM needs a recent Linux: one with glibc 2.43 or newer, such as Ubuntu 26.04 or a rolling distribution like Arch. It works on X11 and on Wayland desktops (through XWayland). The launcher uses `curl` to download updates; almost every Linux has it.

**Mac**

1. Unpack the zip and drag **Bethesda Archive Manager** into your **Applications** folder.
2. The first time, right-click it › **Open**, then click **Open** again. macOS asks this once for apps that don't come from the App Store.

That's it. Your installed games show up on the left by themselves, each with its archives. There is nothing to set up.

### Your games

BAM finds games installed from **Steam** and from **GOG** (GOG Galaxy or the offline installers). A small logo next to each game's name shows where it was found.

On Linux and macOS it finds the games Steam runs with Proton, games installed with **Heroic** or **Lutris**, and games installed in a Wine prefix (`~/.wine`), a CrossOver or Whisky bottle or a Bottles bottle. Folder names don't have to match in upper or lower case. If you own a game in both stores, both copies are listed, labelled **(Steam)** and **(GOG)**.

Game missing? Click **+ Add Game…** above the list and choose the game's folder: the one the game is installed in, or its **Data** folder (**Data Files** for Morrowind). BAM works out which game it is. If it can't tell, it asks you to pick the game from a list. Games you add have a folder logo.

Don't want a game in the list? Right-click its name › **Remove from the List**. This works for games BAM found too. Removing a game only takes it off the list. Its files aren't touched. It stays out of the list until you add it again with **+ Add Game…** or click **Auto Detect**.

BAM looks for your games the first time it starts. After that it opens the list you've made. Installed a new game? Click **Auto Detect** above the list to look again. It adds the games missing from the list, including ones you removed.

BAM keeps your game list and your theme in `settings.toml`, next to `Bethesda-Archive-Manager.exe` (on a Mac, in `~/Library/Application Support/BethesdaArchiveManager`). Updates leave it alone. It's a plain text file you can open in Notepad. Close BAM before editing it. To have BAM look for new games every time it starts, change `auto_detect = false` to `auto_detect = true`.

### Updates

The launcher keeps BAM up to date by itself. Each time you start it, it asks GitHub whether there's a newer release. If there is, it downloads it, checks it against the checksum GitHub publishes, installs it and starts it, showing its progress as it goes. If anything goes wrong, the version you had is put back and started.

When you're offline, or GitHub can't be reached, the launcher just starts the version you have. To turn the check off, untick **Check for updates at startup**. To change that setting when no update is waiting, hold **Shift** while starting the launcher: the window then stays open until you click **Start**. The setting is kept in `launcher.ini` next to the launcher.

You can still run `Bethesda-Archive-Manager.exe` (`Bethesda-Archive-Manager` on Linux) directly. It just won't check for updates. On a Mac, opening **Bethesda Archive Manager** starts the launcher.

## What BAM can do

- **Look inside any archive** and browse it like a folder in Explorer, with a preview of every texture and a lit, textured 3D preview of every model, alone or several together.
- **Copy files out** (extract) with one click, or by dragging them to your desktop. Extracting a model can bring its textures and materials along with it, and models can be exported to OBJ or FBX for Blender and other 3D programs.
- **Make your own archives** for your mods, for any game, and save the setup as a project to rebuild in one click.
- **Optimise textures while building**: pick the right format for the game, or shrink them to 50%, 25% or 12.5% for lighter versions of a mod.
- **Upscale textures with AI** to twice or four times their size, sharp instead of blurry. It runs entirely on your own NVIDIA RTX graphics card: no uploads, no account, no credits, and it works offline.
- **Pack mods the way Cathedral Assets Optimizer does**: textures in their own archive, very big mods split into several archives, and files the game must read loose left out.
- **Never touches your originals.** Your game's archives and your mod's files stay exactly as they were.

## Supported games

| Game | Open and extract | Create |
|---|---|---|
| Morrowind | ✔ | ✔ |
| Oblivion | ✔ | ✔ |
| Fallout 3 and Fallout: New Vegas | ✔ | ✔ |
| Skyrim (Legendary Edition) | ✔ | ✔ |
| Skyrim Special Edition / Anniversary Edition | ✔ | ✔ |
| Fallout 4 (including the next-gen update) | ✔ | ✔ |
| Fallout 76 | ✔ | ✔ |
| Starfield | ✔ | ✔ |

Both `.bsa` and `.ba2` files work, including texture archives and very large archives (over 4 GB).

## Looking inside an archive

- **Double-click an archive** in the games list on the left to open it. You can also click **Open Archive…**, or drop a `.bsa` / `.ba2` file onto the window.
- **Finding an archive:** a game with many archives has a filter box under its name. Type part of a name to narrow the list. `*` stands for any text, and `|` lets you look for several things at once: `*textures | *meshes` shows only the texture and mesh archives. **Esc** clears it.
- **Opening several at once:** **Shift+click** a second archive to pick the whole range (Textures0 to Textures9, say) or **Ctrl+click** to add one, then double-click. They show up together as one folder tree, and the panel on the right tells you which archive each file comes from.
- **Browsing:** open folders as in Explorer, and select files with **Ctrl+click**, **Shift+click** or **Ctrl+A**. To find a file, type part of its path in **Filter files…** (**Ctrl+F**). It works like the archive filter (`*`, `?`, `|`), and several words must all match: `iron armor` finds files whose path has both. `tag:` (or `#`) looks for a texture type instead, with wildcards too: `tag:normal` shows the normal maps, `tag:*normal` adds model-space normals, and `armor tag:normal` the normal maps of armor.
- **Previews:** click a texture or a model to see it in the panel on the right, and double click the preview to open it large. See [Previews](#previews).
- **Texture types:** each texture has a coloured tag with the type its name gives it (Diffuse, Normal, Specular …). See [Texture types](#texture-types).
- **Double-click a file** to open a copy of it in its usual program. A Starfield model opens in NifSkope with its `.mesh` files beside it, so it loads whole.
- **Closing:** click **✕** next to the archive's name, or press **Ctrl+W**.

Archives open instantly, even ones with hundreds of thousands of files. BAM also reads the archives you're likely to open next in the background.

## Previews

### Textures and models in the side panel

- **Textures** (`.dds`): click one to see it with its size and format. See-through parts show over a checkerboard.
- **Models** (`.nif`): click one to see it lit and textured, and drag over it to turn it. Models of every game from Morrowind to Starfield are shown, with their textures found where the game finds them: loose files in the Data folder first, then its archives. The first model you look at in a folder takes a moment while BAM notes which archive holds which texture. For Starfield, BAM also reads the shapes from their `.mesh` files and the textures from the game's material database.
- **In a project**, models and textures preview the same way. A model's textures and materials are looked for first among the project's own files, under the paths they'll have in the archive (so a texture you added from another folder, or renamed in the project, is the one shown), then in your mod's folder, then in the game the project builds for. Your meshes show textured even when they use the game's own textures.
- A few Oblivion models (some with particle effects) show only the parts BAM can read. Hovering over the model says so.

### The large preview

Double click a preview to open it in a big window of its own. **Esc**, the **✕** or a click outside the window closes it.

- **Models:** drag to turn the model any way, drag with the right or middle button to move it, and use the wheel to zoom in on the point under the pointer. **R** or a double click goes back to the first view.
- **The view cube** in the corner turns with the model. Click one of its faces to see the model from the front, back, sides, top or bottom, or an edge or corner to see it from in between.
- **Textures** zoom and move the same way. The **Alpha** button (or **A**) shows a texture's alpha, hides it (handy when the alpha is a gloss or specular mask), or shows it on its own.
- **Several models together:** select models (or a folder of them), right-click › **Preview All**, and they open as one model, each where it sits in the game. Handy for a set of armour pieces or a weapon with its mods.

Previews are drawn on all your CPU cores, so turning even large models stays smooth.

### What the models show

Models look as close to the game as BAM can make them:

- **See-through parts** (glass, hair, leaves, fences) are cut out or blended as in the game, including the settings in Fallout 4's and Fallout 76's material files and Starfield's materials.
- **Glows, fire and magic effects** are drawn unlit in their colour and fade towards their edges.
- **Vertex colours** (the shading painted into rocks, trees and buildings) tint the model as each game uses them. Starfield models use them where their material says to.
- **Texture maps:** the large preview uses the maps each game uses, read from the model and its material files:
  - **Morrowind and Oblivion:** dark, detail, decal, gloss and glow textures. Oblivion's `_n` normal maps, with their shine in the alpha, and its `_g` glow maps.
  - **Fallout 3 and New Vegas:** glow, parallax (height) and environment maps with their masks, and the shine in the normal map's alpha.
  - **Skyrim and Skyrim Special Edition:** the colour and power of the shine, glow, parallax, and environment (cube) maps with their masks. Also model-space normal maps (`_msn`), back-lit leaves and ears (`_b`), rim and soft lighting, skin and hair tints, and the tint and detail masks of faces.
  - **Fallout 4:** smooth-spec maps (`_s`), glow, environment maps with their masks, greyscale-to-palette colours (`_grad`), back lighting and subsurface glow, all from the `.bgsm` files.
  - **Fallout 76:** its physically based materials, with their reflectance (`_r`) and lighting (`_l`) maps.
  - **Starfield:** colour, normal, opacity, roughness, metalness, ambient occlusion, height and glowing (emissive) maps.

When a model reflects its surroundings without naming a cube map, the game's default one is used if it's found, otherwise a plain studio. Some things aren't drawn yet: Starfield's extra material layers, see-through skin and leaves (translucency), Skyrim's ice and multilayer surfaces, Fallout 4's wrinkle maps, and Morrowind's bump maps.

## Getting files out (extracting)

- **Extract Selected** copies the files and folders you selected. **Extract All** copies everything. You choose the folder, and the files arrive in their usual folders (`meshes\…`, `textures\…`), ready to use.
- **Drag and drop:** drag files or folders from the list straight to Explorer or your desktop. On Linux and Mac this isn't possible yet: use **Extract Selected**.
- **Export textures as pictures:** right-click one or more `.dds` textures (or a folder of them) and choose **Export › PNG…**, **BMP…** or **TGA…**, then pick a folder. Each texture is saved at full size with the same folders it has in the archive, so textures with the same name don't overwrite each other. Transparency (or whatever the texture keeps in its alpha channel, such as a shine mask) is kept.
- **A model with what it uses:** with **Include textures and materials of models** on (under **Extracting**, on by default), **Extract Selected** also brings out the textures of the selected models, their material files (`.bgsm`, `.bgem`, `.mat`) and the textures those name, and Starfield's `.mesh` files. They're looked for in the open archives, then in the other archives of the game's folder, and keep their folders, so the result works as a mod. **Extract All** isn't affected.
- **Export models as OBJ or FBX:** right-click one or more `.nif` files (or a folder of them) and choose **Export › OBJ…** or **Export › FBX…**, then pick a folder. Each model is written with its textures as PNG files in a `textures` folder next to it, already connected to its materials (colour, normal map, and the alpha of see-through parts), so it opens textured in Blender, 3ds Max, Maya and other 3D programs. Each part of the model becomes its own object. FBX files come in at the model's real size; OBJ files keep the game's units, like NifSkope's. Models from every game from Morrowind to Starfield can be exported, from an archive or from a project.
- Extraction uses all your CPU cores in the background. The progress bar at the bottom shows how far along it is, and **Cancel** (or **Esc**) stops it.

**Safe mode for damaged archives.** If extracting an archive makes the app close, turn on **Safe mode for damaged archives** under **Extracting** on the right, then try again. BAM then extracts in separate helper programs, so a broken file can't take the app down: everything else still comes out, and the broken files are counted as failed. It's a little slower and its error messages are less detailed, so leave it off for normal use.

## Making your own archive

You build an archive from a **project**: a list of your mod's files plus the settings for the game.

1. Click **New Project** and type a name for it.
2. Click **Add Folder…** and pick your mod's folder, the one holding `meshes`, `textures` and so on. Or drop files and folders from Explorer onto the file list.
3. Under **Target Version** on the right, choose the game the archive is for.
4. Check the file list and change anything you need (see below).
5. Click **Build Archive…** and choose where to save the archive.

Click **Save Project** to keep everything as a `.bamproj` file. Opening it later with **Open Project…** brings back the same files, changes and settings.

### Organising the files

None of these change your files on disk. They only change what goes into the archive.

| To… | Do this |
|---|---|
| Leave a file out of the build (it stays in the list, dimmed) | Select it and press **Space**. Press **Space** again to put it back. |
| Take files out of the project | Select them and press **Delete**, or right-click › **Delete from Project**. |
| Rename a file or folder inside the archive | Select it and press **F2**, or right-click › **Rename…** |
| Make a new folder | Press **Ctrl+Shift+N**, or right-click an empty spot in the list (or a folder) › **New Folder…**, then drop files onto it. |
| Add more files | Drop them from Explorer onto any folder in the list. |
| Move files into another folder of the archive | Drag them onto that folder in the list. Only their place in the archive changes. |
| Look inside a `.bsa` or `.ba2` in your mod folder | Double-click it. It opens in BAM, where you can browse it and use **Extract Selected**. |
| Set what kind of texture a file is | Right-click › **Tags** (see [Texture types](#texture-types)). |

A folder you make stays in the list while it's empty and is saved with the project. Archives can't hold empty folders, so one still empty when you build is simply left out.

### Archive settings

The right-hand panel holds the settings for the archive. The defaults suit most mods. Hover over any setting to see what it does.

- **Target Version**: the game the archive is for. Each game reads its own kind of archive, so pick the one your mod is for.
- **Compression Level**: higher makes a smaller archive but takes longer to build.
- **Archive Options** (`.bsa` only): **Retain Strings**, **Embed File Names** and **Align Blocks**. Leave them as they are unless you know you need something different. **Choose Options From Contents** (on by default) sets Retain Strings and Embed File Names for you from what each archive holds, as Cathedral Assets Optimizer does.
- **Textures in Their Own Archive** (on by default): see below.

### How your mod is split into archives

BAM packs a mod the way Cathedral Assets Optimizer (CAO) does:

- **Name the archive after your plugin.** For `MyMod.esp`, save it as `MyMod.bsa` (Fallout 4 and Starfield: `MyMod - Main.ba2`). The game loads an archive only when its name matches a plugin.
- **Textures go in their own archive** for Skyrim SE, Fallout 4 and Starfield:

  | Game | Everything else | Textures |
  |---|---|---|
  | Skyrim SE / AE | `MyMod.bsa` | `MyMod - Textures.bsa` |
  | Fallout 4, Fallout 76, Starfield | `MyMod - Main.ba2` | `MyMod - Textures.ba2` |
  | Older games | `MyMod.bsa` | (in the same archive) |

  Turn off **Textures in Their Own Archive** to put everything in the one archive you name.
- **Very big mods are split.** An archive stops at 2000 MB (`.bsa`) or 4000 MB (`.ba2`), and the rest goes in numbered archives: `MyMod1.bsa`, `MyMod1 - Textures.bsa`, `MyMod1 - Main.ba2` … Make an empty plugin with the same name (`MyMod1.esp`) for each, so the game loads it.
- **Sounds, voices, lip files, scripts, strings and menus are stored uncompressed**, the way the game expects them.
- **Some files are left out**, shown dimmed in the list: plugins, other archives, readmes and anything else at the top of your mod folder, `.json` and `.mp3` files, and the `SKSE`, `F4SE`, `MCM` and `fomod` folders. These have to stay as loose files. Select one and press **Space** if you really want it packed.

## Textures

### Optimising textures while building

If your project contains textures, **Build Archive…** first asks what to do with them. Only the copies that go into the archive are changed. Your own files never are.

- **Game**: choose the game, and the right settings are filled in for you. You can still change any of them.
- **Downscale**: shrink the textures to 50%, 25% or 12.5% of their size, for better performance or a "lite" version of a mod. Non-square textures keep their proportions:

  | Texture | 50% | 25% | 12.5% |
  |---|---|---|---|
  | 4096 × 4096 | 2048 × 2048 | 1024 × 1024 | 512 × 512 |
  | 4096 × 2048 | 2048 × 1024 | 1024 × 512 | 512 × 256 |

- **Downscale filter**: how the pixels are blended when a texture is made smaller. The default, **Bicubic Mitchell**, suits almost everything. **Catmull-Rom**, **Lanczos** and **Kaiser** keep more fine detail but can add faint halos at sharp edges; **Box**, **Bilinear**, **Gaussian** and **B-spline** are softer; **Point** keeps hard pixel edges, for pixel art. **Mipmap filter** offers the same choices for the smaller copies the game uses far away.

- **Keep textures the game already reads as they are** (on by default, as in Cathedral Assets Optimizer): a texture already compressed in a format the game reads, with all its mipmaps, goes in unchanged and loses no quality. Only uncompressed textures, ones the game can't use, ones missing mipmaps, and downscaled ones are converted to the formats below. Turn it off to convert every texture.
- **Format by kind of texture**: each texture is saved in the compression format that suits it. BAM detects transparency by itself.

  | Kind of texture | Newer games (Skyrim SE, Fallout 4, Starfield) | Older games |
  |---|---|---|
  | Diffuse (colour) | BC1 | BC1 |
  | Diffuse with transparency | BC7 | BC3 |
  | Normal maps (`_n`, `_normal`) | BC5 | BC5 |
  | Roughness, metallic, height, ambient occlusion | BC4 | BC1 |
  | UI icons and HUD | BC7, full size | BC3, full size |
  | Other maps (glow, specular, …) | BC1, or BC7 with transparency | BC1, or BC3 with transparency |

  UI textures are kept full size so they stay sharp, unless you turn on **Also downscale UI icons and HUD textures**.

- **Build Without Changes** packs your textures exactly as they are.

When the build finishes, the status bar tells you how many textures were converted, left as they were, or skipped. A few rare kinds of texture can't be converted, so they're packed unchanged rather than lost.

### Upscaling textures with AI

BAM can make textures two or four times bigger with an AI model (Real-ESRGAN) that adds believable detail instead of blur.

**It all happens on your own computer.** The AI runs on your graphics card, and the models come with BAM. Your textures are never uploaded anywhere. There's no account, no online service and no credits to buy, and it works without an internet connection.

- **From an archive or a project:** select textures (or a folder), right-click › **Upscale with AI…**, set the options and pick a folder. The bigger textures are written there as new `.dds` files with mipmaps, in their usual folders (`textures\…`), so the folder works as a mod. The originals aren't changed.
- **While building:** tick **Upscale with AI** in the texture options **Build Archive…** shows, and the textures go into the archive upscaled.
- **AI model:** **Fast** takes about a second for a 2K texture and suits most textures; **Quality** is slower (several seconds a texture) and a little cleaner on photos and painted textures.
- **Scale:** **2x** (a 2K texture becomes 4K) or **4x** (2K becomes 8K). Textures can't go past 16384 pixels.
- **Transparency:** **AI** upscales the alpha channel too; **Smooth (Lanczos)** just enlarges it, which is faster and keeps hard cut-out edges clean.
- **Each kind of texture is treated the way it needs:** normal maps stay valid normal maps, grey maps stay grey, maps that store a different value in each channel (roughness, metal, height, masks…) have each channel upscaled on its own so they don't bleed into each other, and flow maps are only enlarged.
- The textures are then compressed in the formats set below the AI options, as when optimising.

**What you need:** an NVIDIA RTX graphics card (RTX 20 series or newer) with a recent driver, on Windows or Linux. Some other recent graphics cards may work too, if their driver has the feature the AI needs. When yours can't run it, or on a Mac, the option is greyed out and the dialog says why. The models are in the `models` folder next to BAM; keep it there.

### Texture types

BAM works out what kind each texture is from its name. `iron_n.dds` is a normal map, `iron_rough.dds` a roughness map, and anything in an `interface` folder is a UI texture. In a project or an open archive, each texture shows its type as a coloured tag at the right of its row:

- **Orange**: colour (Diffuse, Albedo)
- **Blue**: normal maps
- **Teal**: roughness, metallic, ambient occlusion, height, glossiness, opacity
- **Yellow**: specular, environment masks and cubemaps
- **Pink**: glow, skin, backlight, transmissive
- **Green**: UI and HUD
- **Grey "Diffuse?"**: the name doesn't say, so it's treated as a colour texture

In an archive the tags only show what the names say. In a project, if a type is wrong, or shows the grey **Diffuse?**, select the textures, right-click › **Tags**, and choose the right one. A type you set has a dot at the start of its tag, wins over the name, and is saved with the project. **Detect from Name** goes back to the name.

## Compared with other tools

[B.A.E. (Bethesda Archive Extractor)](https://www.nexusmods.com/fallout4/mods/78) and [BAMgr](https://www.nexusmods.com/starfield/mods/14468) are both good tools. This is how BAM differs from them:

| | BAM | B.A.E. | BAMgr |
|---|---|---|---|
| Extract `.bsa` (Morrowind to Skyrim SE) | ✔ | ✔ | — |
| Extract `.ba2` (Fallout 4, Fallout 76, Starfield) | ✔ | ✔ | ✔ |
| Create archives | ✔ `.bsa` and `.ba2` | — | `.ba2` only |
| One app for every game | ✔ | ✔ | Separate editions per game |
| Finds your installed games (Steam and GOG) | ✔ | — | — |
| Texture and model previews | ✔ | — | — |
| Extract a model with its textures and materials | ✔ | — | — |
| Export models to OBJ / FBX with their textures | ✔ | — | — |
| Texture conversion and downscaling when building | ✔ | — | — |
| AI texture upscaling, on your own graphics card | ✔ | — | — |
| Splits mods into archives like Cathedral Assets Optimizer | ✔ | — | — |
| Saved projects | ✔ | — | — |

In short:
- B.A.E. only extracts.
- BAMgr only handles BA2s, with a separate edition per game.
- BAM covers every format and game in one app, from browsing and previewing through extracting to building finished, optimised archives.

## If something goes wrong

The error window explains what happened in plain words and suggests how to fix it. **Copy Details** copies the full report, ready to paste into a bug report.

**Open Log Folder** (or the **Logs** button at the top) opens the folder with the app's logs and crash reports.

If extracting a particular archive keeps closing the app, turn on **Safe mode for damaged archives** (see [Getting files out](#getting-files-out-extracting)).

## Keyboard shortcuts

| Keys | Action |
|---|---|
| Ctrl+O | Open an archive |
| Ctrl+F | Filter the file list |
| Ctrl+A | Select everything |
| Ctrl+E | Extract the selected files |
| Ctrl+Shift+E | Extract everything |
| Ctrl+W | Close the open archives |
| Ctrl+Shift+N | New folder |
| Ctrl+N | New project |
| Ctrl+S | Save the project |
| Ctrl+B | Build the archive |
| Space | Leave the selected files out of the build, or put them back (project) |
| Delete | Remove the selected files and folders from the project |
| F2 | Rename the selected file or folder (project) |
| Esc | Clear a filter box, cancel the current operation, or close the large preview |
| R | Back to the first view (large preview) |
| A | Show, hide or isolate a texture's alpha (large preview) |
| Alt + double click a folder | Open it and every folder inside it (do it again to close them all) |
| `*` on the numeric keypad | Open the selected folder and every folder inside it |

The theme button at the top switches between dark and light, and BAM remembers your choice. Until you use it, or when you switch back to the look your system uses, BAM follows your system's dark or light setting.

## Command line

For scripts and batch jobs, BAM can also run without its window:

```
Bethesda-Archive-Manager.exe --list <archive>                       list the files in an archive
Bethesda-Archive-Manager.exe --extract <archive>... <out-folder>    extract everything (add --workers for safe mode)
Bethesda-Archive-Manager.exe --build <folder> <out-file> <TARGET>   pack a folder into an archive
Bethesda-Archive-Manager.exe --games                                list the installed games
Bethesda-Archive-Manager.exe --export-model <archive> <part of a path> <out-folder> <obj|fbx>
                                                                    export the models whose path holds that text
Bethesda-Archive-Manager.exe --convert-texture <in.dds> <out.dds> <GAME>   process one texture as a build would
```

`TARGET` is one of `MORROWIND`, `OBLIVION`, `FALLOUT3_SKYRIM_LE`, `SKYRIM_SE`, `FO4_GENERAL`, `FO4_TEXTURES`, `FO4NG_GENERAL`, `FO4NG_TEXTURES`, `STARFIELD_GENERAL` or `STARFIELD_TEXTURES`. `--build` splits a mod into archives as the app does; add `--one-archive` after the target for a single archive. Add `--textures <GAME>` to `--build` to process the textures first. With it you can also add:

- `--ai fast|quality`, `--ai-scale 2|4` and `--ai-alpha ai|lanczos` to upscale the textures with AI;
- `--resample NAME` to pick the downscale filter (for example `--resample LANCZOS3`) and `--filter NAME` for the mipmaps;
- `--convert-all` to convert every texture, even ones the game already reads.

On Linux and Mac the program is called `Bethesda-Archive-Manager` instead of `Bethesda-Archive-Manager.exe`. Run `Bethesda-Archive-Manager.exe --help` for every option.
