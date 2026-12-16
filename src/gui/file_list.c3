<*
 The folder / file list of the main pane, drawn by hand (a Raven Custom):
 a file takes two lines, its name over its path in the archive, with the
 texture type's pill on the right; a folder's name sits in a row of the
 same height. Raven's TreeView has rows of one line only.

 Only the rows on screen are painted: `rows` holds the nodes of the open
 folders in order and `tops` where each row starts, so an archive of
 900,000 files scrolls as fast as a small one. The selection lives in
 Model.selection; `sel` is the same by node, for painting.
*>
module bam::gui;
import std::io, std::collections::list, std::math;
import raven;
import bam::formats, bam::core::filetree, bam::textures;

const float ROW_HEIGHT = 40;      // files and folders alike: a list of even rows
const float INDENT = 16;
const float ARROW_W = 16;          // the open / closed arrow of a folder
const float ICON_SIZE = 16;
const float NAME_SIZE = 13;
const float PATH_SIZE = 11;
const float ROW_INSET = 2;         // a row's fill, from the list's sides
const float SCROLLBAR_W = 10;
const float WHEEL_LINE = 48;       // what one wheel line scrolls

struct FileList
{
	Custom widget;
	List{bool} open;        // node → its folder is open
	List{bool} sel;         // node → selected (painting; Model.selection is the truth)
	List{int} rows;         // the nodes on show, in order
	List{float} tops;       // row → its top; one more: the height of them all
	float scroll;
	float width;
	float height;
	int hover;              // the row under the pointer, -1: none
	int anchor;             // node Shift + click selects from (0: none)
	int cursor;             // node the keyboard is on (0: none)
	int pending_single;     // a press on a selected node: only it stays selected on release, unless dragged
	int drop_folder;        // folder highlighted under a drag (0: none)
	bool drop_all;          // the whole list highlighted under a drag (the root)
	bool thumb_held;
	float thumb_grab;       // where in the thumb it was taken
}

FileList flist;

// a press on an item that moves further than this starts a drag to the file manager
const float DRAG_DISTANCE = 6;
bool drag_armed;
float drag_x;
float drag_y;

<* Makes the list in `box` (the Overlay that held the TreeView). *>
fn Custom setup_tree(Widget box)
{
	flist = {};
	flist.open.init(mem);
	flist.sel.init(mem);
	flist.rows.init(mem);
	flist.tops.init(mem);
	flist.hover = -1;
	load_icons();
	Custom c = raven::custom_create();
	c.set_name("tree");
	c.set_focusable(true);
	c.set_paint_callback(&paint_list, null);
	c.set_event_callback(&tree_event, null);
	c.set_drop_callback(&tree_drop, null);
	box.add_child(c);
	flist.widget = c;
	return c;
}

fn void FileList.invalidate(&self) => self.widget.invalidate();

fn float FileList.content_height(&self) => self.tops.len() ? self.tops[^1] : 0;

fn float FileList.max_scroll(&self) => math::max(0.0f, self.content_height() - self.height);

fn void FileList.scroll_to(&self, float y)
{
	self.scroll = math::clamp(y, 0.0f, self.max_scroll());
	self.invalidate();
}

<* The rows of the open folders, from the root down. *>
fn void FileList.relayout(&self, Model* m)
{
	self.rows.clear();
	self.tops.clear();
	float y = 0;
	if (m.tree.len() > 1) self.add_rows(m, 0, &y);
	self.tops.push(y);
	self.scroll = math::clamp(self.scroll, 0.0f, self.max_scroll());
	if (self.hover >= self.rows.len()) self.hover = -1;
	self.invalidate();
}

fn void FileList.add_rows(&self, Model* m, int id, float* y) @private
{
	foreach (c : m.tree.children_of(id))
	{
		self.rows.push(c);
		self.tops.push(*y);
		bool folder = m.tree.is_folder(c);
		*y += ROW_HEIGHT;
		if (folder && self.open[c]) self.add_rows(m, c, y);
	}
}

<* The row at the list's height `y`; -1: below the last. *>
fn int FileList.row_at(&self, float y)
{
	float at = y + self.scroll;
	if (at < 0 || !self.rows.len() || at >= self.content_height()) return -1;
	// the last top at or above `at`
	sz lo = 0;
	sz hi = self.rows.len() - 1;
	while (lo < hi)
	{
		sz mid = (lo + hi + 1) / 2;
		if (self.tops[mid] <= at)
		{
			lo = mid;
		}
		else
		{
			hi = mid - 1;
		}
	}
	return (int)lo;
}

<* The node at the list's height `y`; -1: none (the empty space). *>
fn int FileList.node_at(&self, float y)
{
	int r = self.row_at(y);
	return r < 0 ? -1 : self.rows[r];
}

fn int FileList.row_of(&self, int node)
{
	foreach (r, id : self.rows) if (id == node) return (int)r;
	return -1;
}

<* Scrolls so that row `r` is on show. *>
fn void FileList.reveal(&self, int r)
{
	if (r < 0 || r >= self.rows.len()) return;
	float top = self.tops[r];
	float bottom = self.tops[(sz)r + 1];
	if (top < self.scroll)
	{
		self.scroll_to(top);
	}
	else if (bottom > self.scroll + self.height)
	{
		self.scroll_to(bottom - self.height);
	}
}

fn int depth_of(Model* m, int id) @private
{
	int d = 0;
	for (int up = m.tree.node(id).parent; up > 0; up = m.tree.node(up).parent) d++;
	return d;
}

// ---------------------------------------------------------------- opening folders

fn void expand(Model* m, int id)
{
	if (id <= 0 || id >= flist.open.len() || !m.tree.is_folder(id)) return;
	flist.open[id] = true;
}

fn void set_open(Model* m, int id, bool open)
{
	if (id <= 0 || id >= flist.open.len() || !m.tree.is_folder(id)) return;
	flist.open[id] = open;
	flist.relayout(m);
}

<* Opens a folder and every folder below it (Alt + double click, or * on the keypad as in Explorer). *>
fn void expand_all(Model* m, int id) => @pool()
{
	if (id <= 0 || id >= m.tree.len() || !m.tree.is_folder(id)) return;
	List{int} todo;
	todo.init(tmem);
	todo.push(id);
	while (todo.len())
	{
		int f = todo.pop()!!;
		flist.open[f] = true;
		foreach (c : m.tree.children_of(f)) if (m.tree.is_folder(c)) todo.push(c);
	}
	flist.relayout(m);
}

<* Closes a folder and every folder below it (Alt + double click on an open folder). *>
fn void collapse_all(Model* m, int id) => @pool()
{
	if (id <= 0 || id >= m.tree.len() || !m.tree.is_folder(id)) return;
	List{int} todo;
	todo.init(tmem);
	todo.push(id);
	while (todo.len())
	{
		int f = todo.pop()!!;
		flist.open[f] = false;
		foreach (c : m.tree.children_of(f)) if (m.tree.is_folder(c)) todo.push(c);
	}
	flist.relayout(m);
}

// ---------------------------------------------------------------- open folders across a rebuild

// Deleting or renaming rebuilds the tree: the folders open before are opened again.
List{String} reopen @private;

<* Notes the open folders, `from` (a renamed folder) read as `to`. *>
fn void remember_open_folders(String from = "", String to = "") @private
{
	forget_open_folders();
	if (!reopen.allocator) reopen.init(mem);
	@pool()
	{
		String below = string::tformat("%s\\", from);
		foreach (id, &n : model.tree.nodes)
		{
			if (id == 0 || n.entry >= 0 || id >= flist.open.len() || !flist.open[id]) continue;
			String p = model.tree.path_of((int)id, tmem);
			if (from.len && p == from)
			{
				p = to;
			}
			else if (from.len && p.starts_with(below))
			{
				p = string::tformat("%s%s", to, p[from.len..]);
			}
			reopen.push(p.copy(mem));
		}
	};
}

fn void forget_open_folders() @private
{
	foreach (p : reopen) free(p.ptr);
	reopen.clear();
}

<* After a rebuild: opens the folders noted by remember_open_folders. *>
fn void reopen_folders(Model* m) @private
{
	@pool()
	{
		foreach (id, &n : m.tree.nodes)
		{
			if (id == 0 || n.entry >= 0) continue;
			String p = m.tree.path_of((int)id, tmem);
			foreach (r : reopen)
			{
				if (r != p) continue;
				flist.open[id] = true;
				break;
			}
		}
	};
	forget_open_folders();
}

<* Shows Model.tree afresh: a new archive, a filter, a project changed. *>
fn void render_tree(Model* m)
{
	FileTree* t = &m.tree;
	flist.open.clear();
	flist.sel.clear();
	for (sz k = 0; k < t.len(); k++)
	{
		flist.open.push(false);
		flist.sel.push(false);
	}
	flist.anchor = 0;
	flist.cursor = 0;
	flist.pending_single = 0;
	flist.hover = -1;
	if (reopen.len())
	{
		reopen_folders(m);
	}
	else
	{
		flist.scroll = 0;
		if (m.filtered && t.len() > 1 && t.node(0).files <= 5000)
		{
			// a filter that leaves few files: everything open
			foreach (id, &n : t.nodes) if (id > 0 && n.entry < 0) flist.open[id] = true;
		}
		else if (t.len() > 1)
		{
			// like a file manager: open down a chain of single folders ("meshes" → "armor")
			int id = 0;
			while (true)
			{
				int[] kids = t.children_of(id);
				if (kids.len != 1 || !t.is_folder(kids[0])) break;
				id = kids[0];
				flist.open[id] = true;
			}
		}
	}
	render_tree_selection(m);
	flist.relayout(m);
}

<* Model-chosen selection (Select All / None, a rebuild) shown in the list. *>
fn void render_tree_selection(Model* m)
{
	foreach (&s : flist.sel) *s = false;
	foreach (id : m.selection) if (id > 0 && id < flist.sel.len()) flist.sel[id] = true;
	flist.invalidate();
}

<* Project files that left or joined the build: dimmed or not. *>
fn void render_included(Model* m) => flist.invalidate();

<* The pills of the texture types: painted with the rows. *>
fn void render_tags() => flist.invalidate();

// ---------------------------------------------------------------- selection

<* Tells the model what is selected; `focus` is the node clicked or moved to. *>
fn void selection_changed(int focus)
{
	@pool()
	{
		List{int} nodes;
		nodes.init(tmem);
		foreach (id, s : flist.sel) if (s && id > 0) nodes.push((int)id);
		dispatch({ .kind = SELECTION_CHANGED, .index = focus, .nodes = nodes.array_view() });
	};
	flist.invalidate();
}

fn void select_only(int node)
{
	foreach (&s : flist.sel) *s = false;
	if (node > 0) flist.sel[node] = true;
	flist.anchor = node;
	flist.cursor = node;
}

<* Shift: the rows from the anchor to `node`; `add` (Ctrl) keeps what was selected. *>
fn void select_range(int node, bool add)
{
	int a = flist.row_of(flist.anchor > 0 ? flist.anchor : node);
	int b = flist.row_of(node);
	if (b < 0) return;
	if (a < 0) a = b;
	if (!add) foreach (&s : flist.sel) *s = false;
	for (int r = math::min(a, b); r <= math::max(a, b); r++) flist.sel[flist.rows[r]] = true;
	flist.cursor = node;
}

<* The keyboard moved to row `r`, with Shift or not. *>
fn void move_to_row(int r, bool shift)
{
	if (!flist.rows.len()) return;
	r = math::clamp(r, 0, (int)flist.rows.len() - 1);
	int node = flist.rows[r];
	if (shift)
	{
		select_range(node, false);
	}
	else
	{
		select_only(node);
	}
	flist.reveal(r);
	selection_changed(node);
}

// ---------------------------------------------------------------- painting

fn float[4] theme_color(ColorRole role) @private
{
	float[4] c;
	raven::theme_get_color(role, &c[0], &c[1], &c[2], &c[3]);
	return c;
}

fn void paint_list(Id widget, Painter* p, float width, float height, void* user_data) @private
{
	flist.width = width;
	flist.height = height;
	flist.scroll = math::clamp(flist.scroll, 0.0f, flist.max_scroll());
	Font font = ((Widget)widget).get_font();
	float[4] bg = theme_color(ColorRole.INPUT);
	float[4] border = theme_color(ColorRole.BORDER);
	float[4] text = theme_color(ColorRole.TEXT);
	float[4] selection = theme_color(ColorRole.SELECTION);
	float[4] hovered = theme_color(ColorRole.ROW_HOVERED);
	float[4] accent = theme_color(ColorRole.ACCENT);
	p.rect(0, 0, width, height, 6, bg[0], bg[1], bg[2], bg[3]);
	bool focused = ((Widget)widget).is_focused();
	p.push_clip_rect(1, 1, width - 2, height - 2);
	bool bar = flist.content_height() > height;
	float right = width - (bar ? SCROLLBAR_W + 4 : 4);
	int first = flist.rows.len() ? math::max(flist.row_at(0), 0) : 0;
	for (int r = first; r < flist.rows.len(); r++)
	{
		float top = flist.tops[r] - flist.scroll;
		if (top >= height) break;
		float h = flist.tops[(sz)r + 1] - flist.tops[r];
		int id = flist.rows[r];
		Node* n = model.tree.node(id);
		bool folder = n.entry < 0;
		float rx = ROW_INSET;
		float rw = right - ROW_INSET;
		if (flist.sel[id])
		{
			p.rect(rx, top + 1, rw, h - 2, 6, selection[0], selection[1], selection[2], selection[3]);
			p.rect_outline(rx, top + 1, rw, h - 2, 6, 1, accent[0], accent[1], accent[2], focused ? 0.7f : 0.35f);
		}
		else if (r == flist.hover)
		{
			p.rect(rx, top + 1, rw, h - 2, 6, hovered[0], hovered[1], hovered[2], hovered[3]);
		}
		if (folder && id == flist.drop_folder)
		{
			p.rect_outline(rx, top + 1, rw, h - 2, 6, 2, accent[0], accent[1], accent[2], 1);
		}
		float alpha = folder || n.included ? 1.0f : 0.45f;
		float x = 6 + depth_of(&model, id) * INDENT;
		if (folder && n.child_count)
		{
			// the arrow: ▸ closed, ▾ open
			float cx = x + ARROW_W * 0.5f;
			float cy = top + h * 0.5f;
			if (flist.open[id])
			{
				p.triangle(cx - 4, cy - 2, cx + 4, cy - 2, cx, cy + 3, text[0], text[1], text[2], 0.7f);
			}
			else
			{
				p.triangle(cx - 2, cy - 4, cx - 2, cy + 4, cx + 3, cy, text[0], text[1], text[2], 0.7f);
			}
		}
		x += ARROW_W;
		Texture icon = icons[(folder ? IconKind.FOLDER : icon_for(n.name)).ordinal];
		if (icon != raven::INVALID_ID) p.image(icon, x, top + (h - ICON_SIZE) * 0.5f, ICON_SIZE, ICON_SIZE, 1, 1, 1, alpha);
		x += ICON_SIZE + 8;
		float limit = right - 8;
		if (!folder)
		{
			float pw = paint_pill(p, font, id, right - 6, top + h * 0.5f);
			if (pw > 0) limit = right - 6 - pw - 8;
		}
		if (limit <= x) continue;
		@pool()
		{
			ZString name = n.name.zstr_tcopy();
			float tw;
			float th;
			font.measure_text(NAME_SIZE, name, &tw, &th);
			p.push_clip_rect(x, top, limit - x, h);
			if (folder)
			{
				p.text(font, NAME_SIZE, x, top + (h - th) * 0.5f, name, text[0], text[1], text[2], text[3] * alpha);
			}
			else
			{
				ZString path = model.tree.path_of(id, tmem).zstr_tcopy();
				float pw2;
				float ph;
				font.measure_text(PATH_SIZE, path, &pw2, &ph);
				float y = top + (h - th - ph - 1) * 0.5f;
				p.text(font, NAME_SIZE, x, y, name, text[0], text[1], text[2], text[3] * alpha);
				p.text(font, PATH_SIZE, x, y + th + 1, path, text[0], text[1], text[2], text[3] * alpha * 0.55f);
			}
			p.pop_clip_rect();
		};
	}
	if (bar)
	{
		float[4] track = theme_color(ColorRole.TRACK);
		float[4] handle = theme_color(flist.thumb_held ? ColorRole.HANDLE_HOVERED : ColorRole.HANDLE);
		float tx = width - SCROLLBAR_W - 2;
		float ty;
		float th;
		thumb(&ty, &th);
		p.rect(tx, 2, SCROLLBAR_W, height - 4, SCROLLBAR_W * 0.5f, track[0], track[1], track[2], track[3] * 0.5f);
		p.rect(tx + 1, ty, SCROLLBAR_W - 2, th, (SCROLLBAR_W - 2) * 0.5f, handle[0], handle[1], handle[2], handle[3]);
	}
	p.pop_clip_rect();
	if (flist.drop_all)
	{
		p.rect_outline(1, 1, width - 2, height - 2, 6, 2, accent[0], accent[1], accent[2], 1);
	}
	else
	{
		p.rect_outline(0, 0, width, height, 6, 1, border[0], border[1], border[2], border[3]);
	}
}

<* Where the scrollbar's thumb is. *>
fn void thumb(float* y, float* h) @private
{
	float track = flist.height - 4;
	float total = math::max(flist.content_height(), 1.0f);
	*h = math::max(24.0f, track * flist.height / total);
	float room = track - *h;
	float max = flist.max_scroll();
	*y = 2 + (max > 0 ? room * flist.scroll / max : 0);
}

<* The colour of a type: one per family (colour, normal, one-channel data, light, UI …); grey when the name does not tell. *>
fn float[3] pill_color(TexTag tag) @private
{
	switch (tag)
	{
		case AUTO: return { 0.62f, 0.62f, 0.62f };
		case DIFFUSE:
		case ALBEDO: return { 0.96f, 0.62f, 0.28f };
		case NORMAL:
		case MODEL_NORMAL: return { 0.52f, 0.56f, 1.0f };
		case METALLIC:
		case ROUGHNESS:
		case AMBIENT_OCCLUSION:
		case HEIGHT:
		case GLOSSINESS:
		case OPACITY: return { 0.30f, 0.76f, 0.74f };
		case SPECULAR:
		case ENVIRONMENT_MASK:
		case CUBEMAP: return { 0.90f, 0.80f, 0.30f };
		case GLOW:
		case SUBSURFACE:
		case BACKLIGHT:
		case TRANSMISSIVE: return { 0.95f, 0.45f, 0.70f };
		case UI: return { 0.36f, 0.80f, 0.46f };
		case FLOW:
		case OTHER: return { 0.66f, 0.66f, 0.78f };
	}
}

const float PILL_TEXT_SIZE = 11;
const float PILL_PAD = 8;           // text to the pill's sides

<*
 The texture type of node `id` as a pill ending at `right`, centred on `cy`:
 the type's name in its colour, a dot in front when it was tagged by hand,
 "Diffuse?" in grey when the name does not tell. Nothing for files that are
 not textures. Returns its width (0: none).
*>
fn float paint_pill(Painter* p, Font font, int id, float right, float cy) @private
{
	Node* n = model.tree.node(id);
	if (n.entry < 0) return 0;
	TexTag tag;
	bool tagged;
	if (!model.texture_tag(n.entry, &tag, &tagged)) return 0;
	@pool()
	{
		ZString text = tag == AUTO ? "Diffuse?" : tag.label().zstr_tcopy();
		float tw;
		float th;
		font.measure_text(PILL_TEXT_SIZE, text, &tw, &th);
		float ph = th + 6;
		float dot = tagged ? 9 : 0;
		float pw = tw + PILL_PAD * 2 + dot;
		float x = right - pw;
		float y = cy - ph * 0.5f;
		if (x < 0) return 0;
		float[3] c = pill_color(tag);
		// dark theme: a dim fill and light text; light theme: a pale fill and dark text
		float fill = model.dark ? 0.22f : 0.16f;
		float[3] ink;
		for (int k = 0; k < 3; k++) ink[k] = model.dark ? c[k] + (1 - c[k]) * 0.35f : c[k] * 0.55f;
		float alpha = n.included ? 1.0f : 0.45f;
		p.rect(x, y, pw, ph, ph * 0.5f, c[0], c[1], c[2], fill * alpha);
		p.rect_outline(x, y, pw, ph, ph * 0.5f, 1, c[0], c[1], c[2], 0.75f * alpha);
		if (tagged) p.circle(x + PILL_PAD + 2.5f, y + ph * 0.5f, 2.5f, ink[0], ink[1], ink[2], alpha);
		p.text(font, PILL_TEXT_SIZE, x + PILL_PAD + dot, y + (ph - th) * 0.5f, text, ink[0], ink[1], ink[2], alpha);
		return pw;
	};
}

// ---------------------------------------------------------------- input

fn bool on_scrollbar(float x) @private => flist.content_height() > flist.height && x >= flist.width - SCROLLBAR_W - 4;

<* Whether `x` is on the arrow of the folder at row `r`. *>
fn bool on_arrow(int r, float x) @private
{
	int id = flist.rows[r];
	if (!model.tree.is_folder(id)) return false;
	float ax = 6 + depth_of(&model, id) * INDENT;
	return x >= ax - 2 && x < ax + ARROW_W + 2;
}

fn void activate(int id) @private
{
	if (id <= 0) return;
	if (model.tree.is_folder(id))
	{
		set_open(&model, id, !flist.open[id]);
		return;
	}
	dispatch({ .kind = ITEM_ACTIVATED, .index = id });
}

fn CInt tree_event(Id widget, Event* event, void* user_data)
{
	switch (event.type)
	{
		case EventType.MOUSE_WHEEL:
			flist.scroll_to(flist.scroll - event.wheel_y * WHEEL_LINE);
			return raven::TRUE;
		case EventType.MOUSE_LEAVE:
			if (flist.hover >= 0)
			{
				flist.hover = -1;
				flist.invalidate();
			}
		case EventType.MOUSE_DOWN:
			((Widget)widget).focus();
			if (on_scrollbar(event.local_x))
			{
				float ty;
				float th;
				thumb(&ty, &th);
				if (event.local_y >= ty && event.local_y < ty + th)
				{
					flist.thumb_held = true;
					flist.thumb_grab = event.local_y - ty;
				}
				else
				{
					flist.scroll_to(flist.scroll + (event.local_y < ty ? -flist.height : flist.height));
				}
				return raven::TRUE;
			}
			int r = flist.row_at(event.local_y);
			int id = r < 0 ? -1 : flist.rows[r];
			if (event.button == MouseButton.RIGHT)
			{
				if (id > 0 && !flist.sel[id])
				{
					select_only(id);
					selection_changed(id);
				}
				tree_context(id, event.x, event.y);
				return raven::TRUE;
			}
			if (event.button != MouseButton.LEFT) return raven::TRUE;
			if (id <= 0)
			{
				if (!event.modifiers.has(Modifier.CTRL) && !event.modifiers.has(Modifier.SHIFT))
				{
					select_only(0);
					selection_changed(0);
				}
				return raven::TRUE;
			}
			if (event.clicks == 2)
			{
				// Alt + double click on a folder: open (or close) it with all its subfolders
				if (event.modifiers.has(Modifier.ALT) && model.tree.is_folder(id))
				{
					if (flist.open[id])
					{
						collapse_all(&model, id);
					}
					else
					{
						expand_all(&model, id);
					}
				}
				else if (!on_arrow(r, event.local_x))
				{
					activate(id);
				}
				return raven::TRUE;
			}
			if (on_arrow(r, event.local_x))
			{
				set_open(&model, id, !flist.open[id]);
				return raven::TRUE;
			}
			bool ctrl = event.modifiers.has(Modifier.CTRL) || event.modifiers.has(Modifier.SUPER);
			bool shift = event.modifiers.has(Modifier.SHIFT);
			flist.pending_single = 0;
			if (shift)
			{
				select_range(id, ctrl);
			}
			else if (ctrl)
			{
				flist.sel[id] = !flist.sel[id];
				flist.anchor = id;
				flist.cursor = id;
			}
			else if (flist.sel[id])
			{
				flist.pending_single = id;   // several selected: they may be dragged together
				flist.cursor = id;
			}
			else
			{
				select_only(id);
			}
			selection_changed(id);
			drag_armed = !ctrl && !shift && flist.sel[id];
			drag_x = event.local_x;
			drag_y = event.local_y;
			return raven::TRUE;
		case EventType.MOUSE_UP:
			if (flist.thumb_held)
			{
				flist.thumb_held = false;
				flist.invalidate();
			}
			if (drag_armed && flist.pending_single > 0)
			{
				int id = flist.pending_single;
				select_only(id);
				selection_changed(id);
			}
			flist.pending_single = 0;
			drag_armed = false;
			return raven::TRUE;
		case EventType.MOUSE_MOVE:
			if (flist.thumb_held)
			{
				float ty;
				float th;
				thumb(&ty, &th);
				float room = flist.height - 4 - th;
				if (room > 0) flist.scroll_to((event.local_y - flist.thumb_grab - 2) / room * flist.max_scroll());
				return raven::TRUE;
			}
			int r = on_scrollbar(event.local_x) ? -1 : flist.row_at(event.local_y);
			if (r != flist.hover)
			{
				flist.hover = r;
				flist.invalidate();
			}
			if (drag_armed && math::abs(event.local_x - drag_x) + math::abs(event.local_y - drag_y) > DRAG_DISTANCE)
			{
				drag_armed = false;
				flist.pending_single = 0;
				raven::task_post(&drag_out, null);
			}
		case EventType.FOCUS_GAINED:
		case EventType.FOCUS_LOST:
			flist.invalidate();
		case EventType.KEY_DOWN:
			return list_key(event) ? raven::TRUE : raven::FALSE;
		default:
			break;
	}
	return raven::FALSE;
}

fn bool list_key(Event* event) @private
{
	bool shift = event.modifiers.has(Modifier.SHIFT);
	int r = flist.cursor > 0 ? flist.row_of(flist.cursor) : -1;
	int page = math::max(1, (int)(flist.height / ROW_HEIGHT) - 1);
	switch (event.key)
	{
		case Key.UP: move_to_row(r < 0 ? 0 : r - 1, shift);
		case Key.DOWN: move_to_row(r < 0 ? 0 : r + 1, shift);
		case Key.PAGE_UP: move_to_row(r < 0 ? 0 : r - page, shift);
		case Key.PAGE_DOWN: move_to_row(r < 0 ? 0 : r + page, shift);
		case Key.HOME: move_to_row(0, shift);
		case Key.END: move_to_row((int)flist.rows.len() - 1, shift);
		case Key.RIGHT:
			if (r < 0) return true;
			int id = flist.rows[r];
			if (!model.tree.is_folder(id)) return true;
			if (!flist.open[id])
			{
				set_open(&model, id, true);
			}
			else if ((sz)r + 1 < flist.rows.len() && model.tree.node(flist.rows[(sz)r + 1]).parent == id)
			{
				move_to_row(r + 1, false);
			}
		case Key.LEFT:
			if (r < 0) return true;
			int id = flist.rows[r];
			if (model.tree.is_folder(id) && flist.open[id])
			{
				set_open(&model, id, false);
			}
			else
			{
				int up = model.tree.node(id).parent;
				if (up > 0) move_to_row(flist.row_of(up), false);
			}
		case Key.ENTER:
		case Key.KP_ENTER:
			if (r >= 0) activate(flist.rows[r]);
		case Key.SPACE:
			dispatch({ .kind = TOGGLE_INCLUDE });
		case Key.DELETE:
			if (model.mode != PROJECT) return false;
			delete_selected_files();
		case Key.F2:
			if (model.mode != PROJECT) return false;
			show_rename_dialog(model.focus > 0 ? model.focus : (model.selection.len() ? model.selection[0] : -1));
		case Key.A:
			if (!event.modifiers.has(Modifier.CTRL)) return false;
			dispatch({ .kind = SELECT_ALL });
		case Key.KP_MULTIPLY:
			// * on the keypad (as in Explorer): everything below the selected folder
			int id = model.focus > 0 ? model.focus : (model.selection.len() ? model.selection[0] : -1);
			if (id > 0 && !model.tree.is_folder(id)) id = model.tree.folder_of(id);
			expand_all(&model, id);
		default:
			return false;
	}
	return true;
}

// ---------------------------------------------------------------- drops

<* Highlights the folder `folder` under a drag (0 and `all`: the whole list, the root). *>
fn void set_drop_highlight(int folder, bool all)
{
	if (flist.drop_folder == folder && flist.drop_all == all) return;
	flist.drop_folder = folder;
	flist.drop_all = all;
	flist.invalidate();
}
