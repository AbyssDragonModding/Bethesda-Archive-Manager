module bam_tree_sort_tests;
import std::collections::list;
import bam::core::filetree;

List{String} sort_paths;

fn Item sort_item(void* context, sz i) => { sort_paths[i], 1, 1, true };

fn bool name_after(String a, String b)
{
	sz len = a.len < b.len ? a.len : b.len;
	for (sz i = 0; i < len; i++)
	{
		char x = a[i].to_lower();
		char y = b[i].to_lower();
		if (x != y) return x > y;
	}
	return a.len > b.len;
}

<* Children of every folder: each node once, under its own parent, folders first, then names case-insensitively. *>
fn void tree_orders_every_folder() @test => @pool()
{
	sort_paths.init(tmem);
	// files of a folder in reverse order, folders and files mixed, and a folder seen again later
	for (int f = 29; f >= 0; f--)
	{
		for (int i = 99; i >= 0; i--) sort_paths.push(string::tformat("data\\Dir%02d\\File%03d.dds", f, i));
		sort_paths.push(string::tformat("data\\Dir%02d\\sub\\deep.nif", f));
	}
	sort_paths.push("data\\aaa.txt");
	sort_paths.push("data\\Dir07\\late.dds");

	FileTree t;
	t.init();
	defer t.free();
	t.build(sort_paths.len(), &sort_item, null);

	bool[] seen = mem::talloc_array(bool, t.len());
	seen[..] = false;
	for (int id = 0; id < t.len(); id++)
	{
		int[] kids = t.children_of(id);
		foreach (k, c : kids)
		{
			assert(t.node(c).parent == id, "child %d is not under %d", c, id);
			assert(!seen[c], "node %d listed twice", c);
			seen[c] = true;
			if (k == 0) continue;
			int p = kids[k - 1];
			bool pf = t.is_folder(p);
			bool cf = t.is_folder(c);
			assert(pf || !cf, "a folder after a file in %d", id);
			if (pf == cf) assert(!name_after(t.node(p).name, t.node(c).name), "%s before %s", t.node(p).name, t.node(c).name);
		}
	}
	for (int id = 1; id < t.len(); id++) assert(seen[id], "node %d has no place", id);

	int[] top = t.children_of(t.children_of(0)[0]);
	assert(t.node(top[0]).name == "Dir00" && t.node(top[^1]).name == "aaa.txt");
	int[] dir07 = t.children_of(top[7]);
	assert(dir07.len == 102 && t.node(dir07[0]).name == "sub" && t.node(dir07[1]).name == "File000.dds");
	assert(t.node(dir07[^1]).name == "late.dds");
	assert(t.node(0).files == sort_paths.len());
}
