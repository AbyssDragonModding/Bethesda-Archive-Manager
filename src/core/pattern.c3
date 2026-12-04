<*
 Name filters typed by the user: several patterns separated by "|", any of
 which may match ("*textures | *meshes"). A pattern is found anywhere in
 the name, ignoring case; "*" stands for any run of characters and "?" for
 one. So "textures", "*textures" and "*textures*" all find
 "Skyrim - Textures0.bsa", and "skyrim*0" finds "Skyrim - Meshes0.bsa".
*>
module bam::core::pattern;

<* True when `name` matches one of the patterns of `filter` (an empty filter matches everything). *>
fn bool matches_any(String filter, String name)
{
	bool has_terms = false;
	sz start = 0;
	for (sz i = 0; i <= filter.len; i++)
	{
		if (i < filter.len && filter[i] != '|') continue;
		String term = filter[start:i - start].trim();
		start = i + 1;
		if (!term.len) continue;
		has_terms = true;
		if (glob_anywhere(term, name)) return true;
	}
	return !has_terms;
}

const sz SZ_NONE @private = (sz)-1;

fn char lower(char c) @private => c >= 'A' && c <= 'Z' ? c + 32 : c;

<* `term` with "*" and "?", found anywhere in `name`, ignoring case. *>
fn bool glob_anywhere(String term, String name)
{
	for (sz from = 0; from <= name.len; from++)
	{
		if (glob_prefix(term, name[from..])) return true;
	}
	return false;
}

<* Does `term` match a prefix of `s`? (Backtracks on the last "*" only: linear enough for names.) *>
fn bool glob_prefix(String term, String s) @private
{
	sz t = 0;
	sz i = 0;
	sz star = SZ_NONE;   // position in term after the last "*"
	sz star_i = 0;      // position in s where that "*" resumes
	while (true)
	{
		if (t == term.len) return true;  // the rest of s is free (found anywhere)
		if (term[t] == '*')
		{
			star = ++t;
			star_i = i;
			continue;
		}
		if (i < s.len && (term[t] == '?' || lower(term[t]) == lower(s[i])))
		{
			t++;
			i++;
			continue;
		}
		if (star == SZ_NONE || star_i >= s.len) return false;
		t = star;
		i = ++star_i;
	}
}
