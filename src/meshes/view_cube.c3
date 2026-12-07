<*
 The view cube of the large preview: a small cube turned as the model is,
 whose faces, edges and corners pick the side the model is seen from (26
 directions, as in 3D programs). This holds its geometry, what a point on
 it picks, and the view that looks from a picked direction; the GUI paints
 it (gui/view_cube.c3).

 The cube spans -1 … 1 on each axis, in the model's frame: Z up, the front
 +Y (turntable's first view looks at it), the model's right +X. A face is
 cut in three bands each way: the middle band picks the face alone, the
 outer ones add the neighbouring face (an edge), two outer ones a corner.
*>
module bam::meshes;
import std::math;

const float CUBE_BAND = 0.6f;   // face coordinates beyond this pick an edge or corner

enum CubeFace : char
{
	FRONT,    // +Y
	BACK,     // -Y
	RIGHT,    // +X
	LEFT,     // -X
	TOP,      // +Z
	BOTTOM,   // -Z
}

fn String CubeFace.label(self)
{
	switch (self)
	{
		case FRONT: return "Front";
		case BACK: return "Back";
		case RIGHT: return "Right";
		case LEFT: return "Left";
		case TOP: return "Top";
		case BOTTOM: return "Bottom";
	}
}

<* The face's outward normal. *>
fn int[3] CubeFace.normal(self)
{
	switch (self)
	{
		case FRONT: return { 0, 1, 0 };
		case BACK: return { 0, -1, 0 };
		case RIGHT: return { 1, 0, 0 };
		case LEFT: return { -1, 0, 0 };
		case TOP: return { 0, 0, 1 };
		case BOTTOM: return { 0, 0, -1 };
	}
}

<* The face's two in-plane axes (u, v): its point (u, v) is normal + u·U + v·V. *>
fn int[3][2] CubeFace.axes(self)
{
	switch (self)
	{
		case FRONT:
		case BACK: return { { 1, 0, 0 }, { 0, 0, 1 } };
		case RIGHT:
		case LEFT: return { { 0, 1, 0 }, { 0, 0, 1 } };
		case TOP:
		case BOTTOM: return { { 1, 0, 0 }, { 0, 1, 0 } };
	}
}

<* A point of the model's frame as seen in `view`: right, up (screen) and towards the viewer. *>
fn float[3] cube_project(float[9] rot, float[3] p)
{
	return {
		rot[0] * p[0] + rot[1] * p[1] + rot[2] * p[2],
		rot[3] * p[0] + rot[4] * p[1] + rot[5] * p[2],
		rot[6] * p[0] + rot[7] * p[1] + rot[8] * p[2],
	};
}

fn float[3] to_float3(int[3] v) @inline => { (float)v[0], (float)v[1], (float)v[2] };

<* How much a face turns towards the viewer (> 0: seen). *>
fn float CubeFace.facing(self, float[9] rot) => cube_project(rot, to_float3(self.normal()))[2];

<*
 What the point (`x` right, `y` up, in cube units from the cube's centre on
 the screen) picks: a direction of the model's frame whose components are
 -1, 0 or 1 (a face, edge or corner), or false when it misses the cube.
*>
fn bool cube_pick(float[9] rot, float x, float y, int[3]* dir)
{
	foreach (face : CubeFace::values)
	{
		if (face.facing(rot) <= 1e-4f) continue;
		int[3] n = face.normal();
		int[3][2] ax = face.axes();
		float[3] c = cube_project(rot, to_float3(n));
		float[3] a = cube_project(rot, to_float3(ax[0]));
		float[3] b = cube_project(rot, to_float3(ax[1]));
		// x, y = c + u·a + v·b, on the screen
		float det = a[0] * b[1] - a[1] * b[0];
		if (math::abs(det) < 1e-6f) continue;
		float px = x - c[0];
		float py = y - c[1];
		float u = (px * b[1] - py * b[0]) / det;
		float v = (a[0] * py - a[1] * px) / det;
		if (u < -1 || u > 1 || v < -1 || v > 1) continue;
		int su = u > CUBE_BAND ? 1 : (u < -CUBE_BAND ? -1 : 0);
		int sv = v > CUBE_BAND ? 1 : (v < -CUBE_BAND ? -1 : 0);
		for (int k = 0; k < 3; k++) (*dir)[k] = n[k] + su * ax[0][k] + sv * ax[1][k];
		return true;
	}
	return false;
}

<*
 The view that looks at the model from `dir` (from the model towards the
 viewer; need not be unit), keeping `zoom`. Top and bottom keep the front
 at the bottom of the screen, the others keep Z up.
*>
fn View looking_from(int[3] dir, float zoom = 1)
{
	float[3] near = to_float3(dir);
	normalize3(near[..]);
	float[3] up = { 0, 0, 1 };
	if (math::abs(near[2]) > 0.999f) up = { 0, near[2] > 0 ? -1.0f : 1.0f, 0 };
	// right = up × near, then up again square to both
	float[3] right = {
		up[1] * near[2] - up[2] * near[1],
		up[2] * near[0] - up[0] * near[2],
		up[0] * near[1] - up[1] * near[0],
	};
	normalize3(right[..]);
	float[3] up2 = {
		near[1] * right[2] - near[2] * right[1],
		near[2] * right[0] - near[0] * right[2],
		near[0] * right[1] - near[1] * right[0],
	};
	return {
		.rot = { right[0], right[1], right[2], up2[0], up2[1], up2[2], near[0], near[1], near[2] },
		.zoom = zoom,
	};
}
