module bam_picture_tests;
import std::io;
import bam::textures, bam::formats::dds;

fn uint le16(char[] b, sz at) => (uint)b[at] | (uint)b[at + 1] << 8;
fn uint le32(char[] b, sz at) => le16(b, at) | le16(b, at + 2) << 16;

<* 3 × 2 pixels: red, green, blue / white, black, grey; alpha 255 unless `alpha`. *>
fn Image test_image(bool alpha)
{
	Image img = textures::image_new(3, 2, tmem);
	char[24] px = {
		255, 0, 0, 255,   0, 255, 0, 255,   0, 0, 255, 255,
		255, 255, 255, 255,   0, 0, 0, 255,   128, 128, 128, 255,
	};
	img.px[..] = px[..];
	if (alpha) img.px[7] = 40;   // the green pixel is see-through
	return img;
}

fn void bmp_without_alpha() @test => @pool()
{
	Image img = test_image(false);
	char[] bmp = textures::encode_picture(&img, BMP, tmem)!!;
	assert(bmp[0] == 'B' && bmp[1] == 'M');
	assert(le32(bmp, 2) == bmp.len, "file size");
	uint offset = le32(bmp, 10);
	assert(le32(bmp, 14) == 40 && offset == 54, "BITMAPINFOHEADER");
	assert(le32(bmp, 18) == 3 && le32(bmp, 22) == 2 && le16(bmp, 28) == 24 && le32(bmp, 30) == 0, "3x2, 24-bit, BI_RGB");
	// rows bottom up, padded to 4 bytes (9 → 12): the first row stored is white, black, grey
	assert(bmp.len == 54 + 12 * 2);
	assert(bmp[offset : 9] == (char[]){ 255, 255, 255, 0, 0, 0, 128, 128, 128 });
	// the top row: red, green, blue as BGR
	assert(bmp[offset + 12 : 9] == (char[]){ 0, 0, 255, 0, 255, 0, 255, 0, 0 });
}

fn void bmp_with_alpha() @test => @pool()
{
	Image img = test_image(true);
	char[] bmp = textures::encode_picture(&img, BMP, tmem)!!;
	uint offset = le32(bmp, 10);
	assert(le32(bmp, 14) == 108 && offset == 122, "BITMAPV4HEADER");
	assert(le16(bmp, 28) == 32 && le32(bmp, 30) == 3, "32-bit, BI_BITFIELDS");
	assert(le32(bmp, 54) == 0x00FF0000 && le32(bmp, 66) == 0xFF000000, "red and alpha masks");
	assert(bmp.len == 122 + 3 * 4 * 2);
	// top row second: the green pixel keeps its alpha
	assert(bmp[offset + 12 + 4 : 4] == (char[]){ 0, 255, 0, 40 });
}

fn void tga_with_and_without_alpha() @test => @pool()
{
	Image img = test_image(false);
	char[] tga = textures::encode_picture(&img, TGA, tmem)!!;
	assert(tga[2] == 2, "uncompressed true-colour");
	assert(le16(tga, 12) == 3 && le16(tga, 14) == 2 && tga[16] == 24 && tga[17] == 0x20, "3x2, 24-bit, top-left origin");
	assert(tga.len == 18 + 3 * 3 * 2);
	assert(tga[18 : 6] == (char[]){ 0, 0, 255, 0, 255, 0 }, "BGR, top row first");

	Image see = test_image(true);
	char[] tga2 = textures::encode_picture(&see, TGA, tmem)!!;
	assert(tga2[16] == 32 && tga2[17] == 0x28, "32-bit, 8 alpha bits");
	assert(tga2[18 + 4 : 4] == (char[]){ 0, 255, 0, 40 });
}

fn void png_through_the_same_door() @test => @pool()
{
	Image img = test_image(false);
	char[] png = textures::encode_picture(&img, PNG, tmem)!!;
	assert(png[1:3] == (char[])"PNG");
	assert(PictureFormat.TGA.extension() == "tga" && PictureFormat.BMP.label() == "BMP");
}

fn void exports_decode_the_whole_first_level() @test => @pool()
{
	// a 64 × 32 texture with mipmaps: exported at 64 × 32, not a smaller level
	DdsInfo info = { .width = 64, .height = 32, .mips = 7, .dxgi = dds::DXGI_B8G8R8A8_UNORM };
	char[] file = mem::talloc_array(char, dds::LEGACY_HEADER + (sz)dds::surface_size(&info));
	uint h = dds::build(&info, file);
	file[h..] = 200;
	Image img = textures::decode_for_view(file, uint::max, tmem)!!;
	assert(img.width == 64 && img.height == 32);
	char[] tga = textures::encode_picture(&img, TGA, tmem)!!;
	assert(le16(tga, 12) == 64 && le16(tga, 14) == 32);
}
