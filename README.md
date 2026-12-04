# Bethesda Archive Manager (BAM)

Bethesda games keep their meshes, textures, sounds and scripts packed inside **archive files** (`.bsa` and `.ba2`). BAM lets you look inside those archives, copy files out of them, and pack your own mod into a new archive, for every Bethesda game from Morrowind to Starfield, in one fast app.
<img width="1742" height="1004" alt="image" src="https://github.com/user-attachments/assets/0ae59d2e-2e11-4443-a06d-f2d068d462da" />

## Getting started

1. Put `Bethesda-Archive-Manager.exe` and `raven.dll` in the same folder.
2. Run `Bethesda-Archive-Manager.exe`.

That's it. Your installed games show up on the left by themselves, each with its archives. There is nothing to set up.

## What BAM can do

- **Look inside any archive** and browse it like a folder in Explorer, with a preview of every texture.
- **Copy files out** (extract) with one click, or by dragging them to your desktop.
- **Make your own archives** for your mods, for any game, and save the setup as a project to rebuild in one click.
- **Optimise textures while building**: pick the right format for the game, or shrink them to 50%, 25% or 12.5% for lighter versions of a mod.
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
- **Browsing:** open folders as in Explorer, and select files with **Ctrl+click**, **Shift+click** or **Ctrl+A**. To find a file, type part of its name in **Filter files…** (**Ctrl+F**).
- **Previews:** click a texture (`.dds`) to see it, with its size and format, in the panel on the right.
- **Double-click a file** to open a copy of it in its usual program.
- **Closing:** click **✕** next to the archive's name, or press **Ctrl+W**.

Archives open instantly, even ones with hundreds of thousands of files. BAM also reads the archives you're likely to open next in the background.

## Getting files out (extracting)

- **Extract Selected** copies the files and folders you selected. **Extract All** copies everything. You choose the folder, and the files arrive in their usual folders (`meshes\…`, `textures\…`), ready to use.
- **Drag and drop:** drag files or folders from the list straight to Explorer or your desktop.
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
| Set what kind of texture a file is | Right-click › **Tags** (see [Texture types](#texture-types)). |

A folder you make stays in the list while it's empty and is saved with the project. Archives can't hold empty folders, so one still empty when you build is simply left out.

### Archive settings

The right-hand panel holds the settings for the archive. The defaults suit most mods. Hover over any setting to see what it does.

- **Target Version**: the game the archive is for. Each game reads its own kind of archive, so pick the one your mod is for.
- **Compression Level**: higher makes a smaller archive but takes longer to build.
- **Archive Options** (`.bsa` only): **Retain Strings**, **Embed File Names** and **Align Blocks**. Leave them as they are unless you know you need something different.

## Textures

### Optimising textures while building

If your project contains textures, **Build Archive…** first asks what to do with them. Only the copies that go into the archive are changed. Your own files never are.

- **Game**: choose the game, and the right settings are filled in for you. You can still change any of them.
- **Downscale**: shrink the textures to 50%, 25% or 12.5% of their size, for better performance or a "lite" version of a mod. Non-square textures keep their proportions:

  | Texture | 50% | 25% | 12.5% |
  |---|---|---|---|
  | 4096 × 4096 | 2048 × 2048 | 1024 × 1024 | 512 × 512 |
  | 4096 × 2048 | 2048 × 1024 | 1024 × 512 | 512 × 256 |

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

### Texture types

BAM works out what kind each texture is from its name. `iron_n.dds` is a normal map, `iron_rough.dds` a roughness map, and anything in an `interface` folder is a UI texture. In a project, each texture shows its type as a coloured tag at the right of its row:

- **Orange**: colour (Diffuse, Albedo)
- **Blue**: normal maps
- **Teal**: roughness, metallic, ambient occlusion, height, glossiness, opacity
- **Yellow**: specular, environment masks and cubemaps
- **Pink**: glow, skin, backlight, transmissive
- **Green**: UI and HUD
- **Grey "Diffuse?"**: the name doesn't say, so it's treated as a colour texture

If a type is wrong, or shows the grey **Diffuse?**, select the textures, right-click › **Tags**, and choose the right one. A type you set has a dot at the start of its tag, wins over the name, and is saved with the project. **Detect from Name** goes back to the name.

## Compared with other tools

[B.A.E. (Bethesda Archive Extractor)](https://www.nexusmods.com/fallout4/mods/78) and [BAMgr](https://www.nexusmods.com/starfield/mods/14468) are both good tools. This is how BAM differs from them:

| | BAM | B.A.E. | BAMgr |
|---|---|---|---|
| Extract `.bsa` (Morrowind to Skyrim SE) | ✔ | ✔ | — |
| Extract `.ba2` (Fallout 4, Fallout 76, Starfield) | ✔ | ✔ | ✔ |
| Create archives | ✔ `.bsa` and `.ba2` | — | `.ba2` only |
| One app for every game | ✔ | ✔ | Separate editions per game |
| Finds your installed games | ✔ | — | — |
| Texture previews | ✔ | — | — |
| Texture conversion and downscaling when building | ✔ | — | — |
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
| Esc | Clear a filter box, or cancel the current operation |

The theme button at the top switches between dark and light. Until you use it, BAM follows your Windows setting.

## Command line

For scripts and batch jobs, BAM can also run without its window:

```
Bethesda-Archive-Manager.exe --list <archive>                       list the files in an archive
Bethesda-Archive-Manager.exe --extract <archive>... <out-folder>    extract everything (add --workers for safe mode)
Bethesda-Archive-Manager.exe --build <folder> <out-file> <TARGET>   pack a folder into an archive
Bethesda-Archive-Manager.exe --games                                list the installed games
```

`TARGET` is one of `MORROWIND`, `OBLIVION`, `FALLOUT3_SKYRIM_LE`, `SKYRIM_SE`, `FO4_GENERAL`, `FO4_TEXTURES`, `FO4NG_GENERAL`, `FO4NG_TEXTURES`, `STARFIELD_GENERAL` or `STARFIELD_TEXTURES`. Add `--textures <GAME>` to `--build` to process the textures first. Run `Bethesda-Archive-Manager.exe --help` for every option.
