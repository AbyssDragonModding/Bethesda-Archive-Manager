<*
 What a texture is for, and what each game wants for it.

 The kind of map comes from the file name (Bethesda suffixes: _n normal
 (_msn model-space normals are not: BC5 would lose Z), _p parallax, _g glow, Starfield's _normal / _rough / _metal / _ao …) and
 from the folder (interface textures are UI), or from a tag set by hand in
 a project (TexTag) when the name does not tell. Whether it has alpha is read
 from its pixels. Each kind maps to a Rule: format, sRGB or linear data,
 mipmaps on or off. The presets follow the game's renderer; every rule
 can be changed in the texture dialog.
*>
module bam::textures;
import bam::formats::dds, bam::formats;

enum TexGame : char
{
	SKYRIM_SE,
	FALLOUT4,
	STARFIELD,
	SKYRIM_LE,
	FALLOUT_NV,
	FALLOUT3,
	OBLIVION,
	MORROWIND,
}

fn String TexGame.label(self)
{
	switch (self)
	{
		case SKYRIM_SE: return "Skyrim Special Edition";
		case FALLOUT4: return "Fallout 4";
		case STARFIELD: return "Starfield";
		case SKYRIM_LE: return "Skyrim (2011)";
		case FALLOUT_NV: return "Fallout: New Vegas";
		case FALLOUT3: return "Fallout 3";
		case OBLIVION: return "Oblivion";
		case MORROWIND: return "Morrowind";
	}
}

<* DirectX 11+ renderers: BC7 and DX10 headers work. *>
fn bool TexGame.is_modern(self) => self <= STARFIELD;

<* The game a build target is most likely for. *>
fn TexGame game_for_target(Target t)
{
	switch (t)
	{
		case MORROWIND: return MORROWIND;
		case OBLIVION: return OBLIVION;
		case FALLOUT3_SKYRIM_LE: return SKYRIM_LE;
		case SKYRIM_SE: return SKYRIM_SE;
		case FO4_GENERAL:
		case FO4_TEXTURES:
		case FO4NG_GENERAL:
		case FO4NG_TEXTURES: return FALLOUT4;
		case STARFIELD_GENERAL:
		case STARFIELD_TEXTURES: return STARFIELD;
	}
}

enum TexFormat : char
{
	KEEP,
	BC1,
	BC3,
	BC4,
	BC5,
	BC5_SIGNED,
	BC7,
	BGRA8,
}

fn String TexFormat.label(self)
{
	switch (self)
	{
		case KEEP: return "Keep source format";
		case BC1: return "BC1 (DXT1)";
		case BC3: return "BC3 (DXT5)";
		case BC4: return "BC4 (one channel)";
		case BC5: return "BC5 (two channels)";
		case BC5_SIGNED: return "BC5 signed (SNORM)";
		case BC7: return "BC7";
		case BGRA8: return "BGRA8 (uncompressed)";
	}
}

fn char TexFormat.dxgi(self, bool srgb)
{
	switch (self)
	{
		case BC1: return srgb ? dds::DXGI_BC1_UNORM_SRGB : dds::DXGI_BC1_UNORM;
		case BC3: return srgb ? dds::DXGI_BC3_UNORM_SRGB : dds::DXGI_BC3_UNORM;
		case BC4: return dds::DXGI_BC4_UNORM;
		case BC5: return dds::DXGI_BC5_UNORM;
		case BC5_SIGNED: return dds::DXGI_BC5_SNORM;
		case BC7: return srgb ? dds::DXGI_BC7_UNORM_SRGB : dds::DXGI_BC7_UNORM;
		case BGRA8: return srgb ? dds::DXGI_B8G8R8A8_UNORM_SRGB : dds::DXGI_B8G8R8A8_UNORM;
		case KEEP: return 0;
	}
}

<* The kinds of texture that get their own rule (rows of the texture dialog). *>
enum MapKind : char
{
	DIFFUSE,
	DIFFUSE_ALPHA,
	NORMAL,
	NORMAL_ALPHA,
	PBR,          // roughness, metallic, height / parallax, ambient occlusion, opacity: one channel
	UI,
	OTHER,        // glow, specular, environment masks, skin …
	OTHER_ALPHA,
}

fn String MapKind.label(self)
{
	switch (self)
	{
		case DIFFUSE: return "Diffuse";
		case DIFFUSE_ALPHA: return "Diffuse with alpha";
		case NORMAL: return "Normal map";
		case NORMAL_ALPHA: return "Normal map with alpha (specular)";
		case PBR: return "Rough / Metal / Height / AO / Opacity";
		case UI: return "UI icons and HUD";
		case OTHER: return "Other maps";
		case OTHER_ALPHA: return "Other maps with alpha";
	}
}

struct Rule
{
	TexFormat format;
	bool srgb;
	bool mips;
}

struct TextureSettings
{
	TexGame game;
	char downscale;          // 0 keep size, 1 = 50%, 2 = 25%, 3 = 12.5%
	Filter downscale_filter; // the downscale itself (with downscale > 0)
	Filter filter;           // the mipmaps
	bool separate_alpha;     // filter alpha on its own (textures with alpha)
	bool downscale_ui;       // UI / HUD are kept at full size unless this is on
	bool write_srgb;         // sRGB maps (not UI) get the _SRGB DXGI format (DX10 header)
	bool keep_compatible;    // as CAO: block-compressed textures the game reads are kept unless downscaled (game_reads)
	Rule[MapKind::len] rules;
	AiUpscale ai;            // AI upscaling on the GPU (ai.c3); off unless picked, and then no downscale
}

<* The defaults for a game. *>
fn TextureSettings defaults_for(TexGame game)
{
	TextureSettings s = { .game = game, .downscale_filter = MITCHELL, .filter = MITCHELL, .separate_alpha = true };
	// Starfield's colour maps are flagged sRGB; the older engines read them as UNORM
	s.write_srgb = game == STARFIELD;
	// Cathedral Assets Optimizer converts only what the game can't use well: re-encoding costs quality
	s.keep_compatible = true;
	if (game.is_modern())
	{
		s.rules[MapKind.DIFFUSE.ordinal] = { BC1, true, true };
		s.rules[MapKind.DIFFUSE_ALPHA.ordinal] = { BC7, true, true };
		// Starfield's normal maps are signed
		s.rules[MapKind.NORMAL.ordinal] = { game == STARFIELD ? BC5_SIGNED : BC5, false, true };
		s.rules[MapKind.NORMAL_ALPHA.ordinal] = { BC7, false, true };
		s.rules[MapKind.PBR.ordinal] = { BC4, false, true };
		s.rules[MapKind.UI.ordinal] = { BC7, true, false };
		s.rules[MapKind.OTHER.ordinal] = { BC1, true, true };
		s.rules[MapKind.OTHER_ALPHA.ordinal] = { BC7, true, true };
	}
	else
	{
		s.rules[MapKind.DIFFUSE.ordinal] = { BC1, true, true };
		s.rules[MapKind.DIFFUSE_ALPHA.ordinal] = { BC3, true, true };
		s.rules[MapKind.NORMAL.ordinal] = { BC5, false, true };
		s.rules[MapKind.NORMAL_ALPHA.ordinal] = { BC3, false, true };
		s.rules[MapKind.PBR.ordinal] = { BC1, false, true };
		// DirectX 9 has no BC7
		s.rules[MapKind.UI.ordinal] = { BC3, true, false };
		s.rules[MapKind.OTHER.ordinal] = { BC1, true, true };
		s.rules[MapKind.OTHER_ALPHA.ordinal] = { BC3, true, true };
	}
	return s;
}

<*
 The block-compressed formats the game reads as they are (CAO's format
 whitelist): BC1 to BC3 everywhere, and BC4, BC5, BC7 in DirectX 11 games.
 Uncompressed textures are not on it: they are compressed by their rule.
*>
fn bool game_reads(TexGame game, char dxgi)
{
	switch (base_format(dxgi))
	{
		case dds::DXGI_BC1_UNORM:
		case dds::DXGI_BC2_UNORM:
		case dds::DXGI_BC3_UNORM:
			return true;
		case dds::DXGI_BC4_UNORM:
		case dds::DXGI_BC4_SNORM:
		case dds::DXGI_BC5_UNORM:
		case dds::DXGI_BC5_SNORM:
		case dds::DXGI_BC7_UNORM:
			return game.is_modern();
		default:
			return false;
	}
}

fn bool is_any(String s, String[] list)
{
	foreach (x : list) if (s == x) return true;
	return false;
}

const String[*] UI_FOLDERS = { "interface", "ui", "hud", "menus", "icons" };

<*
 What a texture is, as the tree shows it: found from the file name, or set
 by hand in a project when the name says nothing (or says it wrong). Each
 tag is processed by the rule of its MapKind.
*>
enum TexTag : char
{
	AUTO,           // not tagged: what the name says
	DIFFUSE,
	ALBEDO,
	NORMAL,
	MODEL_NORMAL,
	METALLIC,
	ROUGHNESS,
	AMBIENT_OCCLUSION,
	HEIGHT,
	SPECULAR,
	GLOSSINESS,
	GLOW,
	ENVIRONMENT_MASK,
	CUBEMAP,
	SUBSURFACE,
	BACKLIGHT,
	TRANSMISSIVE,
	OPACITY,
	FLOW,
	UI,
	OTHER,
}

fn String TexTag.label(self)
{
	switch (self)
	{
		case AUTO: return "Detect from Name";
		case DIFFUSE: return "Diffuse";
		case ALBEDO: return "Albedo";
		case NORMAL: return "Normal";
		case MODEL_NORMAL: return "Model-Space Normal";
		case METALLIC: return "Metallic";
		case ROUGHNESS: return "Roughness";
		case AMBIENT_OCCLUSION: return "Ambient Occlusion";
		case HEIGHT: return "Height / Parallax";
		case SPECULAR: return "Specular";
		case GLOSSINESS: return "Glossiness";
		case GLOW: return "Glow / Emissive";
		case ENVIRONMENT_MASK: return "Environment Mask";
		case CUBEMAP: return "Environment Cubemap";
		case SUBSURFACE: return "Skin / Subsurface";
		case BACKLIGHT: return "Backlight";
		case TRANSMISSIVE: return "Transmissive";
		case OPACITY: return "Opacity";
		case FLOW: return "Flow Map";
		case UI: return "UI / HUD";
		case OTHER: return "Other";
	}
}

<* The name the tag is saved under in a project ("normal"). *>
fn String TexTag.key(self)
{
	switch (self)
	{
		case AUTO: return "auto";
		case DIFFUSE: return "diffuse";
		case ALBEDO: return "albedo";
		case NORMAL: return "normal";
		case MODEL_NORMAL: return "model_normal";
		case METALLIC: return "metallic";
		case ROUGHNESS: return "roughness";
		case AMBIENT_OCCLUSION: return "ambient_occlusion";
		case HEIGHT: return "height";
		case SPECULAR: return "specular";
		case GLOSSINESS: return "glossiness";
		case GLOW: return "glow";
		case ENVIRONMENT_MASK: return "environment_mask";
		case CUBEMAP: return "cubemap";
		case SUBSURFACE: return "subsurface";
		case BACKLIGHT: return "backlight";
		case TRANSMISSIVE: return "transmissive";
		case OPACITY: return "opacity";
		case FLOW: return "flow";
		case UI: return "ui";
		case OTHER: return "other";
	}
}

fn TexTag? tag_from_key(String key)
{
	foreach (t : TexTag::values) if (t.key() == key) return t;
	return NOT_FOUND~;
}

<* The rule a tag is processed by (before alpha is known). *>
fn MapKind TexTag.kind(self)
{
	switch (self)
	{
		case AUTO:
		case DIFFUSE:
		case ALBEDO:
			return DIFFUSE;
		case NORMAL:
			return NORMAL;
		// one channel
		case METALLIC:
		case ROUGHNESS:
		case AMBIENT_OCCLUSION:
		case HEIGHT:
		case GLOSSINESS:
		case OPACITY:
			return PBR;
		case UI:
			return UI;
		// model-space normals need all three channels: BC5 would lose Z
		case MODEL_NORMAL:
		case SPECULAR:
		case GLOW:
		case ENVIRONMENT_MASK:
		case CUBEMAP:
		case SUBSURFACE:
		case BACKLIGHT:
		case TRANSMISSIVE:
		case FLOW:
		case OTHER:
			return OTHER;
	}
}

<* The tag of a file name suffix ("n" of "iron_n.dds"), AUTO when it means nothing known. *>
fn TexTag tag_of_suffix(String suffix)
{
	switch (suffix)
	{
		case "d": case "diff": case "diffuse":
			return DIFFUSE;
		case "albedo": case "color": case "colour": case "basecolor": case "base":
			return ALBEDO;
		// tangent-space only: model-space normal maps (_msn) need all three channels
		case "n": case "normal": case "normals": case "nrm": case "norm": case "nor":
			return NORMAL;
		case "msn":
			return MODEL_NORMAL;
		case "metal": case "metallic": case "metalness":
			return METALLIC;
		case "rough": case "roughness":
			return ROUGHNESS;
		case "ao": case "occlusion":
			return AMBIENT_OCCLUSION;
		case "p": case "height": case "parallax": case "disp": case "displacement":
			return HEIGHT;
		case "s": case "spec": case "specular":
			return SPECULAR;
		case "gloss": case "glossiness":
			return GLOSSINESS;
		case "g": case "glow": case "emissive": case "emit":
			return GLOW;
		case "m": case "em": case "mask":
			return ENVIRONMENT_MASK;
		case "e": case "env":
			return CUBEMAP;
		case "sk": case "skin": case "sss": case "subsurface":
			return SUBSURFACE;
		case "b": case "bl": case "backlight":
			return BACKLIGHT;
		case "transmissive":
			return TRANSMISSIVE;
		case "opacity":
			return OPACITY;
		case "f": case "flow":
			return FLOW;
		case "id":
			return OTHER;
		default:
			return AUTO;
	}
}

<* What an archive path says the texture is: AUTO when neither its folder nor its suffix tell. *>
fn TexTag tag_from_name(String path)
{
	String p = path;
	// folders: UI
	while (try sz i = p.index_of_char('\\'))
	{
		String folder = p[:i];
		@pool()
		{
			if (is_any(folder.to_lower_tcopy(), &UI_FOLDERS)) return UI;
		};
		p = p[i + 1..];
	}
	String stem = p;
	if (try sz dot = stem.rindex_of_char('.')) stem = stem[:dot];
	sz? us = stem.rindex_of_char('_');
	if (catch us) return AUTO;
	@pool()
	{
		return tag_of_suffix(stem[us + 1..].to_lower_tcopy());
	};
}

<* The tag a texture is processed by: the one set by hand, else the one of its name. *>
fn TexTag effective_tag(String path, TexTag set) => set != AUTO ? set : tag_from_name(path);

<* The kind of map an archive path is, before looking at alpha. *>
fn MapKind classify(String path) => tag_from_name(path).kind();

<* The rule's kind once alpha is known. *>
fn MapKind with_alpha(MapKind kind, bool alpha)
{
	if (!alpha) return kind;
	switch (kind)
	{
		case DIFFUSE: return DIFFUSE_ALPHA;
		case NORMAL: return NORMAL_ALPHA;
		case OTHER: return OTHER_ALPHA;
		default: return kind;
	}
}
