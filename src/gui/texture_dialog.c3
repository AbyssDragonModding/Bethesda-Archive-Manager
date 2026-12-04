<*
 The texture dialog (resources/ui/texture_dialog.xml): opens when a build
 includes .dds files. It shows the settings of the last build (or the
 defaults of the target's game), lets every value be changed, and answers
 with a BUILD_CONFIRMED message: process the textures, or pack them as they are.
*>
module bam::gui;
import std::io, std::collections::list;
import raven;
import bam::textures, bam::diagnostics;

const char[] TEXTURE_DIALOG_XML = $embed("../../resources/ui/texture_dialog.xml");

<* Names of the per-kind widgets, by MapKind ordinal. *>
const String[*] TEX_KIND_LABELS = { "kind0", "kind1", "kind2", "kind3", "kind4", "kind5", "kind6", "kind7" };
const String[*] TEX_FORMATS = { "fmt0", "fmt1", "fmt2", "fmt3", "fmt4", "fmt5", "fmt6", "fmt7" };
const String[*] TEX_SPACES = { "space0", "space1", "space2", "space3", "space4", "space5", "space6", "space7" };
const String[*] TEX_MIPS = { "mips0", "mips1", "mips2", "mips3", "mips4", "mips5", "mips6", "mips7" };

const String[*] TEXTURE_DIALOG_NAMES = {
	"summary", "game", "downscale", "filter", "separate_alpha", "downscale_ui", "write_srgb",
	"kind0", "fmt0", "space0", "mips0", "kind7", "fmt7", "space7", "mips7",
};

bool filling_texture_dialog;   // values set by the code fire OnChanged too: ignored

fn Widget named(Widget root, String name)
{
	@pool()
	{
		Widget w = root.find(name.zstr_tcopy());
		if (w == raven::INVALID_ID) diagnostics::log_info(string::tformat("ui: texture dialog without %s", name));
		return w;
	};
}

<* Opens the dialog with `s`; `summary` says what the build holds. *>
fn void show_texture_dialog(TextureSettings* s, String summary)
{
	if (!view.window) return;
	Widget? card = load_template(TEXTURE_DIALOG_XML);
	if (catch card) return;
	@pool()
	{
		child(card, "summary", Label).set_text(summary.zstr_tcopy());
		ComboBox game = child(card, "game", ComboBox);
		foreach (g : TexGame::values) game.add_item(g.label().zstr_tcopy());
		ComboBox filter = child(card, "filter", ComboBox);
		foreach (f : Filter::values) filter.add_item(f.label().zstr_tcopy());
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
	child(card, "filter", ComboBox).set_selected((CInt)s.filter.ordinal);
	child(card, "separate_alpha", Checkbox).set_checked(s.separate_alpha);
	child(card, "downscale_ui", Checkbox).set_checked(s.downscale_ui);
	child(card, "write_srgb", Checkbox).set_checked(s.write_srgb);
	foreach (k : MapKind::values)
	{
		Rule* r = &s.rules[k.ordinal];
		((ComboBox)named(card, TEX_FORMATS[k.ordinal])).set_selected((CInt)r.format.ordinal);
		((ComboBox)named(card, TEX_SPACES[k.ordinal])).set_selected(r.srgb ? 0 : 1);
		((Checkbox)named(card, TEX_MIPS[k.ordinal])).set_checked(r.mips);
	}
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
	s.filter = Filter::values[selected(card, "filter", Filter::len)];
	s.separate_alpha = child(card, "separate_alpha", Checkbox).is_checked();
	s.downscale_ui = child(card, "downscale_ui", Checkbox).is_checked();
	s.write_srgb = child(card, "write_srgb", Checkbox).is_checked();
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
			// the game's rows and switches; the size and the filter stay as chosen
			TextureSettings now = read_texture_dialog(card);
			TextureSettings s = textures::defaults_for(now.game);
			s.downscale = now.downscale;
			s.filter = now.filter;
			fill_texture_dialog(card, &s);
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
	dispatch({ .kind = BUILD_CONFIRMED, .value = result == 1 ? 1 : 0, .tex = s });
}
