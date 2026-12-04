module bam_archive_hash_tests;
import bam::formats::bsa, bam::formats::ba2;

// Reference values come from the test suite of the `ba2` Rust crate (the
// library used by SulfurNitride/Rust-BSA-BA2-Handler), taken from real game archives.

<* Morrowind. The crate prints the hash as (low << 32 | high); ours is (high << 32 | low). *>
fn void tes3_hashes() @test
{
	String[10] names = {
		"meshes\\c\\artifact_bloodring_01.nif",
		"meshes\\x\\ex_stronghold_pylon00.nif",
		"meshes\\r\\xsteam_centurions.kf",
		"textures\\tx_rock_cave_mu_01.dds",
		"meshes\\f\\furn_ashl_chime_02.nif",
		"textures\\tx_rope_woven.dds",
		"icons\\a\\tx_templar_skirt.dds",
		"icons\\m\\misc_prongs00.dds",
		"meshes\\i\\in_c_stair_plain_tall_02.nif",
		"meshes\\r\\xkwama worker.nif",
	};
	ulong[10] expected = {
		0x1C3C1149920D5F0C, 0x20250749ACCCD202, 0x6E5C0F3125072EA6, 0x58060C2FA3D8F759, 0x7C3B2F3ABFFC8611,
		0x5865632F0C052C64, 0x46512A0B60EDA673, 0x51715677BBA837D3, 0x2A324956BF89B1C9, 0x6D446E352C3F5A1E,
	};
	foreach (i, name : names)
	{
		ulong h = bsa::tes3_hash(name);
		ulong crate_order = (h & 0xFFFFFFFF) << 32 | h >> 32;
		assert(crate_order == expected[i], "tes3 hash of %s: %x != %x", name, crate_order, expected[i]);
	}
}

fn void tes4_folder_hashes() @test
{
	assert(bsa::tes4_hash("textures\\armor\\amuletsandrings\\elder council", true) == 0x04BC422C742C696C);
	assert(bsa::tes4_hash("sound\\voice\\skyrim.esm\\maleuniquedbguardian", true) == 0x594085AC732B616E);
	assert(bsa::tes4_hash("textures\\architecture\\windhelm", true) == 0xC1D97EBE741E6C6D);
}

fn void tes4_file_hashes() @test
{
	assert(bsa::tes4_hash("darkbrotherhood__0007469a_1.fuz", false) == 0x011F11B0641B5F31);
	assert(bsa::tes4_hash("elder_council_amulet_n.dds", false) == 0xDC531E2F6516DFEE);
	assert(bsa::tes4_hash("testtoddquest_testtoddhappy_00027fa2_1.mp3", false) == 0xDE0301EE74265F31);
	assert(bsa::tes4_hash("mar\xEDa_f.fuz", false) == 0x690E07826D075F66);
}

fn void ba2_hashes() @test
{
	String p = "textures\\creationclub\\bgsfo4001\\animobjects\\pipboy\\pipboy02(black)_d.dds";
	assert(ba2::name_hash("pipboy02(black)_d") == 0x69E1E82C);
	assert(ba2::ext_code(p) == 0x00736464);
	assert(ba2::name_hash("textures\\creationclub\\bgsfo4001\\animobjects\\pipboy") == 0x23157A84);

	assert(ba2::name_hash("ccbgsfo4001-pipboy(black)_en") == 0x1985075C);
	assert(ba2::ext_code("strings\\ccbgsfo4001-pipboy(black)_en.dlstrings") == 0x74736C64, "extension keeps only 4 chars");
	assert(ba2::name_hash("strings") == 0x29F6B58B);

	assert(ba2::name_hash("morganspacesuit_m_first") == 0x212E5DAD);
	assert(ba2::ext_code("meshes\\a.nif") == 0x0066696E);
	assert(ba2::name_hash("meshes\\creationclub\\bgsfo4016\\clothes\\prey") == 0x741DAAC0);
}
