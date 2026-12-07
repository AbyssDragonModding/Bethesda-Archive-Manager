<*
 Pictures for other programs (right click › Export › Textures): an image as
 PNG (png.c3), BMP or TGA. Alpha is kept when some pixel uses it (it often
 holds a gloss or specular mask, not transparency); otherwise RGB.

 BMP: 24-bit, or 32-bit with a BITMAPV4HEADER whose masks name the alpha
 channel (BI_BITFIELDS), so Photoshop, GIMP and paint.net read it. Rows are
 stored bottom up, padded to 4 bytes.
 TGA: uncompressed true-colour (type 2), BGR(A), rows top down (descriptor
 bit 5), 8 alpha bits when there is alpha.
*>
module bam::textures;
import std::collections::list;

enum PictureFormat : char
{
	PNG,
	BMP,
	TGA,
}

const String[PictureFormat::len] PICTURE_EXTENSIONS = { "png", "bmp", "tga" };
const String[PictureFormat::len] PICTURE_LABELS = { "PNG", "BMP", "TGA" };

fn String PictureFormat.extension(self) => PICTURE_EXTENSIONS[self.ordinal];
fn String PictureFormat.label(self) => PICTURE_LABELS[self.ordinal];

<* `img` as a file of `format` (allocated with `allocator`). *>
fn char[]? encode_picture(Image* img, PictureFormat format, Allocator allocator)
{
	switch (format)
	{
		case PNG: return encode_png(img, allocator);
		case BMP: return encode_bmp(img, allocator);
		case TGA: return encode_tga(img, allocator);
	}
}

fn void put_le16(List{char}* out, uint v) @private
{
	out.push((char)v);
	out.push((char)(v >> 8));
}

fn void put_le32(List{char}* out, uint v) @private
{
	out.push((char)v);
	out.push((char)(v >> 8));
	out.push((char)(v >> 16));
	out.push((char)(v >> 24));
}

fn char[] encode_bmp(Image* img, Allocator allocator)
{
	bool alpha = img.has_alpha();
	uint ch = alpha ? 4 : 3;
	uint stride = (img.width * ch + 3) & ~3u;
	uint header = alpha ? 108 : 40;
	uint offset = 14 + header;
	uint size = offset + stride * img.height;
	List{char} out;
	out.init(allocator, size);
	out.push_all({ 'B', 'M' });
	put_le32(&out, size);
	put_le32(&out, 0);
	put_le32(&out, offset);
	put_le32(&out, header);
	put_le32(&out, img.width);
	put_le32(&out, img.height);          // positive: bottom-up rows
	put_le16(&out, 1);                   // planes
	put_le16(&out, ch * 8);
	put_le32(&out, alpha ? 3 : 0);       // BI_BITFIELDS / BI_RGB
	put_le32(&out, stride * img.height);
	put_le32(&out, 2835);                // 72 dpi
	put_le32(&out, 2835);
	put_le32(&out, 0);
	put_le32(&out, 0);
	if (alpha)
	{
		put_le32(&out, 0x00FF0000);      // red, green, blue, alpha masks
		put_le32(&out, 0x0000FF00);
		put_le32(&out, 0x000000FF);
		put_le32(&out, 0xFF000000);
		put_le32(&out, 0x73524742);      // LCS_sRGB ("sRGB")
		for (int i = 0; i < 12; i++) put_le32(&out, 0);   // endpoints and gamma, unused for sRGB
	}
	for (uint y = img.height; y > 0; y--)
	{
		sz row = (sz)(y - 1) * img.width * 4;
		for (uint x = 0; x < img.width; x++)
		{
			char* p = &img.px[row + (sz)x * 4];
			out.push(p[2]);
			out.push(p[1]);
			out.push(p[0]);
			if (alpha) out.push(p[3]);
		}
		for (uint pad = img.width * ch; pad < stride; pad++) out.push(0);
	}
	return out.array_view();
}

fn char[] encode_tga(Image* img, Allocator allocator)
{
	bool alpha = img.has_alpha();
	uint ch = alpha ? 4 : 3;
	List{char} out;
	out.init(allocator, 18 + (sz)img.width * img.height * ch);
	out.push(0);                         // no image id
	out.push(0);                         // no colour map
	out.push(2);                         // uncompressed true-colour
	for (int i = 0; i < 5; i++) out.push(0);   // colour map spec
	put_le16(&out, 0);                   // x, y origin
	put_le16(&out, 0);
	put_le16(&out, img.width);
	put_le16(&out, img.height);
	out.push((char)(ch * 8));
	out.push((char)(0x20 | (alpha ? 8 : 0)));  // top-left origin, alpha bits
	for (sz i = 0; i < img.px.len; i += 4)
	{
		out.push(img.px[i + 2]);
		out.push(img.px[i + 1]);
		out.push(img.px[i]);
		if (alpha) out.push(img.px[i + 3]);
	}
	return out.array_view();
}
