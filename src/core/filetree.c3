<*
 The folder / file hierarchy of an archive or a project, built from flat
 paths ("meshes\armor\iron.nif"). Pure data: the view turns it into
 TreeView items.

 Node 0 is the (invisible) root. A node is a folder when `entry` < 0,
 otherwise a file whose `entry` indexes the archive entries (or the staged
 files of a project). Children are ordered like a file manager: folders
 first, then names, case-insensitive. Folder sizes and counts are totals
 of everything below them.
*>
module bam::core::filetree;
import std::collections::list, std::collections::map, std::sort;

struct Node
{
	String name;        // last path component (a slice of the item's path)
	int parent;         // -1 for the root
	int first_child;    // index into FileTree.children
	int child_count;
	int entry;          // -1: folder
	long size;
	long packed;
	int files;          // files at or below this node
	bool included;      // project files: part of the build
}

struct Item
{
	String path;
	long size;
	long packed;
	bool included;
}

alias ItemFn = fn Item(void* context, sz index);

struct FileTree
{
	List{Node} nodes;
	List{int} children;
}

fn void FileTree.init(&self)
{
	self.nodes.init(mem);
	self.children.init(mem);
}

fn void FileTree.free(&self)
{
	self.nodes.free();
	self.children.free();
}

fn sz FileTree.len(&self) => self.nodes.len();
fn Node* FileTree.node(&self, int id) => self.nodes.get_ref(id);
fn bool FileTree.is_folder(&self, int id) => self.nodes[id].entry < 0;

fn int[] FileTree.children_of(&self, int id)
{
	Node* n = self.nodes.get_ref(id);
	return self.children.array_view()[n.first_child:n.child_count];
}

macro bool is_separator(char c) @private => c == '\\' || c == '/';

<*
 Rebuilds the tree from `count` items given by `item_of`; `keep` (may be
 null) chooses which items appear. `empty_folders` ("textures\new") are
 folders that show even without files (they must outlive the tree).
*>
fn void FileTree.build(&self, sz count, ItemFn item_of, void* context, bool[] keep = {}, String[] empty_folders = {})
{
	self.nodes.clear();
	self.children.clear();
	self.nodes.push({ .name = "", .parent = -1, .entry = -1 });
	@pool()
	{
		HashMap{String, int} folders;
		folders.init(tmem, capacity: 1024);
		String last_dir;
		int last_parent;
		for (sz i = 0; i < count; i++)
		{
			if (keep.len && !keep[i]) continue;
			Item it = item_of(context, i);
			String p = it.path;
			int parent = 0;
			sz start = 0;
			// archives keep the files of a folder together: same folder as the last file?
			sz cut = p.len;
			while (cut > 0 && !is_separator(p[cut - 1])) cut--;
			if (cut > 0 && cut - 1 == last_dir.len && p[:cut - 1] == last_dir)
			{
				parent = last_parent;
				start = cut;
			}
			for (sz k = start; k < cut; k++)
			{
				if (!is_separator(p[k])) continue;
				if (k > start)
				{
					String key = p[:k];
					int? found = folders.get(key);
					if (try found)
					{
						parent = found;
					}
					else
					{
						int id = (int)self.nodes.len();
						self.nodes.push({ .name = p[start:k - start], .parent = parent, .entry = -1 });
						folders.set(key, id);
						parent = id;
					}
				}
				start = k + 1;
			}
			if (cut > 0)
			{
				last_dir = p[:cut - 1];
				last_parent = parent;
			}
			self.nodes.push({ .name = p[start..], .parent = parent, .entry = (int)i, .size = it.size,
				.packed = it.packed, .files = 1, .included = it.included });
		}
		foreach (dir : empty_folders)
		{
			int parent = 0;
			sz start = 0;
			for (sz k = 0; k <= dir.len; k++)
			{
				if (k < dir.len && !is_separator(dir[k])) continue;
				if (k > start)
				{
					String key = dir[:k];
					int? found = folders.get(key);
					if (try found)
					{
						parent = found;
					}
					else
					{
						int id = (int)self.nodes.len();
						self.nodes.push({ .name = dir[start:k - start], .parent = parent, .entry = -1 });
						folders.set(key, id);
						parent = id;
					}
				}
				start = k + 1;
			}
		}

		// totals: a child always comes after its parent
		for (sz id = self.nodes.len() - 1; id > 0; id--)
		{
			Node* n = self.nodes.get_ref(id);
			Node* up = self.nodes.get_ref(n.parent);
			up.size += n.size;
			up.packed += n.packed;
			up.files += n.files;
		}

		// children: grouped by parent (a counting pass), then each folder's
		// children sorted on their own, folders first, then by name. One
		// comparison sort of every node took most of the time with a million files.
		sz n = self.nodes.len() - 1;
		foreach (&node : self.nodes) node.child_count = 0;
		for (sz id = 1; id <= n; id++) self.nodes[self.nodes[id].parent].child_count++;
		int start = 0;
		foreach (&node : self.nodes)
		{
			node.first_child = start;
			start += node.child_count;
		}
		int[] order = mem::talloc_array(int, n);
		int[] fill = mem::talloc_array(int, self.nodes.len());
		fill[..] = 0;
		for (sz id = 1; id <= n; id++)
		{
			Node* up = self.nodes.get_ref(self.nodes[id].parent);
			order[up.first_child + fill[self.nodes[id].parent]++] = (int)id;
		}
		sorting = self;
		foreach (&node : self.nodes)
		{
			// mergesort: a folder's files often come already in order, the worst case of quicksort
			if (node.child_count > 1) mergesort(order[node.first_child:node.child_count], &compare_nodes);
		}
		self.children.reserve(n);
		foreach (id : order) self.children.push(id);
	};
}

FileTree* sorting @private;

fn int compare_nodes(int* pa, int* pb) @private
{
	Node* a = sorting.nodes.get_ref(*pa);
	Node* b = sorting.nodes.get_ref(*pb);
	if (a.parent != b.parent) return a.parent < b.parent ? -1 : 1;
	bool fa = a.entry < 0;
	bool fb = b.entry < 0;
	if (fa != fb) return fa ? -1 : 1;
	sz len = a.name.len < b.name.len ? a.name.len : b.name.len;
	for (sz i = 0; i < len; i++)
	{
		char x = a.name[i].to_lower();
		char y = b.name[i].to_lower();
		if (x != y) return x < y ? -1 : 1;
	}
	if (a.name.len != b.name.len) return a.name.len < b.name.len ? -1 : 1;
	return *pa < *pb ? -1 : 1;
}

<* Path of a node, archive style ("meshes\armor"), "" for the root. *>
fn String FileTree.path_of(&self, int id, Allocator allocator)
{
	if (id <= 0) return "";
	int[64] chain;
	int depth = 0;
	for (int k = id; k > 0 && depth < chain.len; k = self.nodes[k].parent) chain[depth++] = k;
	DString s;
	s.init(allocator, 128);
	for (int d = depth - 1; d >= 0; d--)
	{
		s.append(self.nodes[chain[d]].name);
		if (d) s.append_char('\\');
	}
	return s.str_view();
}

<* Adds to `out` the entries of the files at or below each node (each entry once). *>
fn void FileTree.collect(&self, int[] ids, List{sz}* out, List{bool}* seen)
{
	seen.clear();
	for (sz k = 0; k < self.nodes.len(); k++) seen.push(false);
	List{int} stack;
	stack.init(tmem);
	foreach (id : ids)
	{
		stack.push(id);
		while (stack.len())
		{
			int k = stack.pop()!!;
			if (seen.get(k)) continue;
			seen.set(k, true);
			Node* n = self.nodes.get_ref(k);
			if (n.entry >= 0)
			{
				out.push(n.entry);
				continue;
			}
			foreach (c : self.children_of(k)) stack.push(c);
		}
	}
}

<* The folder a drop on `id` goes into: the node itself for a folder, its parent for a file. *>
fn int FileTree.folder_of(&self, int id)
{
	if (id < 0 || id >= self.nodes.len()) return 0;
	return self.nodes[id].entry < 0 ? id : self.nodes[id].parent;
}
