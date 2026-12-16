<*
 The texture dialog (resources/ui/texture_dialog.xml): opens when a build
 includes .dds files. It shows the settings of the last build (or the
 defaults of the target's game), lets every value be changed, and answers
 with a BUILD_CONFIRMED message: process the textures, or pack them as they are.

 Right click › Upscale with AI opens it too (`upscale`): the AI row is on
 and can't be turned off, the build buttons give way to Upscale, and it
 answers with UPSCALE_CONFIRMED. The AI row is off, with the reason, when
 this PC can't run the networks (bam::upscale::status).
*>
module bam::gui;
import std::io, std::collections::list;
import raven;
import bam::textures, bam::diagnostics, bam::upscale;

const char[] TEXTURE_DIALOG_XML = $embed("../../resources/ui/texture_dialog.xml");

<* Names of the per-kind widgets, by MapKind ordinal. *>
const String[*] TEX_KIND_LABELS = { "kind0", "kind1", "kind2", "kind3", "kind4", "kind5", "kind6", "kind7" };
const String[*] TEX_FORMATS = { "fmt0", "fmt1", "fmt2", "fmt3", "fmt4", "fmt5", "fmt6", "fmt7" };
const String[*] TEX_SPACES = { "space0", "space1", "space2", "space3", "space4", "space5", "space6", "space7" };
const String[*] TEX_MIPS = { "mips0", "mips1", "mips2", "mips3", "mips4", "mips5", "mips6", "mips7" };

const String[*] TEXTURE_DIALOG_NAMES = {
	"summary", "game", "downscale", "downscale_filter", "filter", "separate_alpha", "downscale_ui", "keep_compatible", "write_srgb",
	"kind0", "fmt0", "space0", "mips0", "kind7", "fmt7", "space7", "mips7",
	"title", "apply", "skip", "cancel", "ai_on", "ai_status", "ai_model", "ai_scale", "ai_alpha",
};

bool filling_texture_dialog;   // values set by the code fire OnChanged too: ignored
bool texture_dialog_upscale;   // opened by Upscale with AI, not by a build

fn Widget named(Widget root, String name)
{
	@pool()
	{
		Widget w = root.find(name.zstr_tcopy());
		if (w == raven::INVALID_ID) diagnostics::log_info(string::tformat("ui: texture dialog without %s", name));
		return w;
	};
}

<* Opens the dialog with `s`; `summary` says what the build (or the selection to upscale) holds. *>
fn void show_texture_dialog(TextureSettings* s, String summary, bool upscale = false)
{
	if (!view.window) return;
	Widget? card = load_template(TEXTURE_DIALOG_XML);
	if (catch card) return;
	texture_dialog_upscale = upscale;
	@pool()
	{
		child(card, "summary", Label).set_text(summary.zstr_tcopy());
		if (upscale)
		{
			child(card, "title", Label).set_text("Upscale textures with AI");
			named(card, "skip").set_visibility(COLLAPSED);
			child(card, "apply", Button).set_text("Upscale…");
			named(card, "apply").set_tooltip("Pick a folder, then upscale the selected textures into it as DDS files, in their folders (ready to use as loose files or to pack). The originals are not changed.");
			named(card, "cancel").set_tooltip("Don't upscale anything.");
		}
		ComboBox game = child(card, "game", ComboBox);
		foreach (g : TexGame::values) game.add_item(g.label().zstr_tcopy());
		ComboBox down = child(card, "downscale_filter", ComboBox);
		ComboBox filter = child(card, "filter", ComboBox);
		foreach (f : Filter::values)
		{
			down.add_item(f.label().zstr_tcopy());
			filter.add_item(f.label().zstr_tcopy());
		}
		foreach (k : MapKind::values)
		{
			((Label)named(card, TEX_KIND_LABELS[k.ordinal])).set_text(k.label().zstr_tcopy());
			ComboBox fmt = (ComboBox)named(card, TEX_FORMATS[k.ordinal]);
			foreach (f : TexFormat::values) fmt.add_item(f.label().zstr_tcopy());
		}
	};
	fill_texture_dialog(card, s);
	raven::dialog_open(view.window, card, &on_texture_dialog_closed, null);
}

fn void fill_texture_dialog(Widget card, TextureSettings* s)
{
	filling_texture_dialog = true;
	defer filling_texture_dialog = false;
	child(card, "game", ComboBox).set_selected((CInt)s.game.ordinal);
	child(card, "downscale", ComboBox).set_selected((CInt)s.downscale);
	child(card, "downscale_filter", ComboBox).set_selected((CInt)s.downscale_filter.ordinal);
	child(card, "filter", ComboBox).set_selected((CInt)s.filter.ordinal);
	child(card, "separate_alpha", Checkbox).set_checked(s.separate_alpha);
	child(card, "downscale_ui", Checkbox).set_checked(s.downscale_ui);
	child(card, "keep_compatible", Checkbox).set_checked(s.keep_compatible);
	child(card, "write_srgb", Checkbox).set_checked(s.write_srgb);
	foreach (k : MapKind::values)
	{
		Rule* r = &s.rules[k.ordinal];
		((ComboBox)named(card, TEX_FORMATS[k.ordinal])).set_selected((CInt)r.format.ordinal);
		((ComboBox)named(card, TEX_SPACES[k.ordinal])).set_selected(r.srgb ? 0 : 1);
		((Checkbox)named(card, TEX_MIPS[k.ordinal])).set_checked(r.mips);
	}
	upscale::Status st = upscale::status();
	bool ai = st.usable() && (s.ai.on || texture_dialog_upscale);
	child(card, "ai_on", Checkbox).set_checked(ai);
	child(card, "ai_model", ComboBox).set_selected((CInt)s.ai.model.ordinal);
	child(card, "ai_scale", ComboBox).set_selected(s.ai.factor() == 4 ? 1 : 0);
	child(card, "ai_alpha", ComboBox).set_selected((CInt)s.ai.alpha.ordinal);
	@pool()
	{
		child(card, "ai_status", Label).set_text(st.describe().zstr_tcopy());
	};
	sync_downscale_filter(card);
}

<*
 The downscale's filter only matters while something is downscaled; the
 AI row only while it is on, and an AI upscale is not also downscaled.
*>
fn void sync_downscale_filter(Widget card)
{
	upscale::Status st = upscale::status();
	bool usable = st.usable();
	Checkbox on = child(card, "ai_on", Checkbox);
	if (!usable && on.is_checked()) on.set_checked(false);
	bool ai = on.is_checked();
	// Upscale with AI can't be turned off in its own dialog; a PC that can't upscale can't turn it on
	on.set_enabled(usable && !texture_dialog_upscale);
	foreach (n : (String[]){ "ai_model", "ai_scale", "ai_alpha" }) named(card, n).set_enabled(ai);
	named(card, "apply").set_enabled(!texture_dialog_upscale || ai);
	named(card, "downscale").set_enabled(!ai);
	named(card, "downscale_filter").set_enabled(!ai && selected(card, "downscale", 4) != 0);
}

macro int selected(Widget card, String name, int count)
{
	CInt i = ((ComboBox)named(card, name)).get_selected();
	return i < 0 || i >= count ? 0 : (int)i;
}

fn TextureSettings read_texture_dialog(Widget card)
{
	TextureSettings s;
	s.game = TexGame::values[selected(card, "game", TexGame::len)];
	s.downscale = (char)selected(card, "downscale", 4);
	s.downscale_filter = Filter::values[selected(card, "downscale_filter", Filter::len)];
	s.filter = Filter::values[selected(card, "filter", Filter::len)];
	s.separate_alpha = child(card, "separate_alpha", Checkbox).is_checked();
	s.downscale_ui = child(card, "downscale_ui", Checkbox).is_checked();
	s.keep_compatible = child(card, "keep_compatible", Checkbox).is_checked();
	s.write_srgb = child(card, "write_srgb", Checkbox).is_checked();
	s.ai.on = child(card, "ai_on", Checkbox).is_checked();
	s.ai.model = AiModel::values[selected(card, "ai_model", AiModel::len)];
	s.ai.scale = selected(card, "ai_scale", 2) == 1 ? 4 : 2;
	s.ai.alpha = AiAlpha::values[selected(card, "ai_alpha", AiAlpha::len)];
	if (s.ai.on) s.downscale = 0;
	foreach (k : MapKind::values)
	{
		Rule* r = &s.rules[k.ordinal];
		r.format = TexFormat::values[selected(card, TEX_FORMATS[k.ordinal], TexFormat::len)];
		r.srgb = selected(card, TEX_SPACES[k.ordinal], 2) == 0;
		r.mips = ((Checkbox)named(card, TEX_MIPS[k.ordinal])).is_checked();
	}
	return s;
}

<* The dialog a widget is in (the clicked button's ancestors). *>
fn Widget dialog_of(Widget w)
{
	Widget card = w;
	while (card != raven::INVALID_ID && card.find("fmt0") == raven::INVALID_ID) card = card.get_parent();
	return card;
}

<* Actions of the texture dialog. *>
fn bool on_texture_action(Id sender, String action)
{
	switch (action)
	{
		case "tex.game":
		case "tex.reset":
			if (filling_texture_dialog) return true;
			Widget card = dialog_of((Widget)sender);
			if (card == raven::INVALID_ID) return true;
			// the game's rows and switches; the size and the filters stay as chosen
			TextureSettings now = read_texture_dialog(card);
			TextureSettings s = textures::defaults_for(now.game);
			s.downscale = now.downscale;
			s.downscale_filter = now.downscale_filter;
			s.filter = now.filter;
			s.ai = now.ai;
			fill_texture_dialog(card, &s);
		case "tex.downscale":
		case "tex.ai":
			if (filling_texture_dialog) return true;
			Widget card = dialog_of((Widget)sender);
			if (card != raven::INVALID_ID) sync_downscale_filter(card);
		case "tex.apply":
			raven::dialog_close(sender, 1);
		case "tex.skip":
			raven::dialog_close(sender, 2);
		case "tex.cancel":
			raven::dialog_close(sender, 0);
		default:
			return false;
	}
	return true;
}

fn void on_texture_dialog_closed(Id content, CInt result, void* user_data)
{
	if (result != 1 && result != 2) return;
	TextureSettings s = read_texture_dialog((Widget)content);
	if (texture_dialog_upscale)
	{
		if (result == 1) dispatch({ .kind = UPSCALE_CONFIRMED, .tex = s });
		return;
	}
	dispatch({ .kind = BUILD_CONFIRMED, .value = result == 1 ? 1 : 0, .tex = s });
}
