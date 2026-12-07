<*
 The view cube of the large preview: a small cube in the stage's top right
 corner, turned as the model is. A click on a face looks at the model from
 that side; on an edge or a corner, from between them (26 views, as in 3D
 programs). The part under the pointer lights up. Its geometry and picking
 are bam::meshes (view_cube.c3); this paints it with Raven's painter.
*>
module bam::gui;
import std::math;
import raven;
import bam::meshes;

const float CUBE_SIDE = 112;          // the widget, logical units
const float CUBE_LABEL_SIZE = 11;

<* Puts the cube over the stage (a model's large preview). *>
fn void show_view_cube() @private
{
	if (big.has_cube) return;
	Widget box = child(big.card, "stage_box", Widget);
	big.cube = raven::custom_create();
	big.cube.set_size(CUBE_SIDE, CUBE_SIDE);
	big.cube.set_hit_testable(true);
	big.cube.set_cursor(Cursor.HAND);
	big.cube.set_tooltip("Pick a side: a face, an edge or a corner of the cube shows the model from there.");
	big.cube.set_paint_callback(&paint_view_cube, null);
	big.cube.set_event_callback(&view_cube_event, null);
	box.add_child(big.cube);
	big.cube.slot_set_halign(HAlign.RIGHT);
	big.cube.slot_set_valign(VAlign.TOP);
	big.cube.slot_set_padding(0, 8, 8, 0);
	big.has_cube = true;
}

<* The card goes with the popup: only forget the cube. *>
fn void hide_view_cube() @private
{
	big.has_cube = false;
	big.cube_hovering = false;
}

fn void invalidate_view_cube() @private
{
	if (big.has_cube) big.cube.invalidate();
}

<* Cube units per logical unit, so that every corner fits the widget. *>
fn float cube_scale(float width, float height) @private => math::min(width, height) * 0.5f / 1.85f;

fn CInt view_cube_event(Id widget, Event* event, void* user_data) @private
{
	if (!big.open || !big.model) return raven::FALSE;
	float s = cube_scale(CUBE_SIDE, CUBE_SIDE);
	float x = (event.local_x - CUBE_SIDE / 2) / s;
	float y = (CUBE_SIDE / 2 - event.local_y) / s;
	int[3] dir;
	switch (event.type)
	{
		case EventType.MOUSE_MOVE:
			bool hit = meshes::cube_pick(big.view.rot, x, y, &dir);
			if (hit != big.cube_hovering || (hit && dir != big.cube_hover))
			{
				big.cube_hovering = hit;
				big.cube_hover = dir;
				big.cube.invalidate();
			}
			return raven::TRUE;
		case EventType.MOUSE_LEAVE:
			if (big.cube_hovering)
			{
				big.cube_hovering = false;
				big.cube.invalidate();
			}
			return raven::FALSE;
		case EventType.MOUSE_DOWN:
			if (event.button != MouseButton.LEFT) return raven::FALSE;
			if (!meshes::cube_pick(big.view.rot, x, y, &dir)) return raven::FALSE;
			// looked at from there, centred, at the same zoom
			big.view = meshes::looking_from(dir, big.view.zoom);
			big.cube_hover = dir;
			request_big_render();
			big.image.focus();
			return raven::TRUE;
		case EventType.MOUSE_UP:
			return raven::TRUE;
		default:
			return raven::FALSE;
	}
}

fn void paint_view_cube(Id widget, Painter* p, float width, float height, void* user_data) @private
{
	if (!big.open || !big.model) return;
	float s = cube_scale(width, height);
	float cx = width / 2;
	float cy = height / 2;
	float[9] rot = big.view.rot;
	Font font = raven::theme_get_font();
	foreach (face : CubeFace::values)
	{
		float facing = face.facing(rot);
		if (facing <= 1e-4f) continue;
		int[3] n = face.normal();
		int[3][2] ax = face.axes();
		// the face: lighter the more it turns to the viewer
		float shade = 0.62f + 0.30f * facing;
		cube_quad(p, rot, n, ax, -1, 1, -1, 1, cx, cy, s, shade, shade, shade + 0.03f, 1);
		// the part under the pointer, where it touches this face
		if (big.cube_hovering && dot_int(big.cube_hover, n) == 1)
		{
			float[2] ur = band_range(dot_int(big.cube_hover, ax[0]));
			float[2] vr = band_range(dot_int(big.cube_hover, ax[1]));
			cube_quad(p, rot, n, ax, ur[0], ur[1], vr[0], vr[1], cx, cy, s, 0.26f, 0.55f, 0.95f, 1);
		}
		// its outline
		float[2][4] c;
		float[2][4] corner = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } };
		for (int k = 0; k < 4; k++) c[k] = cube_screen(rot, n, ax, corner[k][0], corner[k][1], cx, cy, s);
		for (int k = 0; k < 4; k++) p.line(c[k][0], c[k][1], c[(k + 1) % 4][0], c[(k + 1) % 4][1], 1, 0.18f, 0.19f, 0.22f, 0.9f);
		// its name, while it faces the viewer enough to read
		if (facing > 0.35f)
		{
			float[2] mid = cube_screen(rot, n, ax, 0, 0, cx, cy, s);
			ZString label = face.label().zstr_tcopy();
			float tw;
			float th;
			font.measure_text(CUBE_LABEL_SIZE, label, &tw, &th);
			float alpha = math::min(1.0f, (facing - 0.35f) / 0.3f);
			p.text(font, CUBE_LABEL_SIZE, mid[0] - tw / 2, mid[1] - th / 2, label, 0.1f, 0.1f, 0.12f, alpha);
		}
	}
}

fn int dot_int(int[3] a, int[3] b) @private => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];

<* The face coordinates a band covers: 0 the middle, 1 or -1 an outer band. *>
fn float[2] band_range(int side) @private
{
	if (side > 0) return { meshes::CUBE_BAND, 1 };
	if (side < 0) return { -1, -meshes::CUBE_BAND };
	return { -meshes::CUBE_BAND, meshes::CUBE_BAND };
}

<* Where the face point (u, v) is drawn, in the widget's logical units. *>
fn float[2] cube_screen(float[9] rot, int[3] n, int[3][2] ax, float u, float v, float cx, float cy, float s) @private
{
	float[3] q;
	for (int k = 0; k < 3; k++) q[k] = (float)n[k] + u * (float)ax[0][k] + v * (float)ax[1][k];
	float[3] e = meshes::cube_project(rot, q);
	return { cx + e[0] * s, cy - e[1] * s };
}

fn void cube_quad(Painter* p, float[9] rot, int[3] n, int[3][2] ax, float u0, float u1, float v0, float v1, float cx, float cy, float s, float r, float g, float b, float a) @private
{
	float[2] p0 = cube_screen(rot, n, ax, u0, v0, cx, cy, s);
	float[2] p1 = cube_screen(rot, n, ax, u1, v0, cx, cy, s);
	float[2] p2 = cube_screen(rot, n, ax, u1, v1, cx, cy, s);
	float[2] p3 = cube_screen(rot, n, ax, u0, v1, cx, cy, s);
	p.triangle(p0[0], p0[1], p1[0], p1[1], p2[0], p2[1], r, g, b, a);
	p.triangle(p0[0], p0[1], p2[0], p2[1], p3[0], p3[1], r, g, b, a);
	// the two triangles' smoothed edges leave a faint seam on their shared side: covered
	p.line(p0[0], p0[1], p2[0], p2[1], 1.2f, r, g, b, a);
}
