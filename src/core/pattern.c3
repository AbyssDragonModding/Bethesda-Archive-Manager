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

<* Does `term` (with "*" and "?") match the whole of `s`, ignoring case? *>
fn bool glob_whole(String term, String s)
{
	sz t = 0;
	sz i = 0;
	sz star = SZ_NONE;
	sz star_i = 0;
	while (i < s.len)
	{
		if (t < term.len && term[t] == '*')
		{
			star = ++t;
			star_i = i;
			continue;
		}
		if (t < term.len && (term[t] == '?' || lower(term[t]) == lower(s[i])))
		{
			t++;
			i++;
			continue;
		}
		if (star == SZ_NONE) return false;
		t = star;
		i = ++star_i;
	}
	while (t < term.len && term[t] == '*') t++;
	return t == term.len;
}

<*
 The file filter of the tree. Like matches_any, "|" separates alternatives,
 any of which may match. Within one, every word (split on spaces) must
 match: a word is found anywhere in the path, with "*" and "?"; a word
 "tag:TYPE" (or "#TYPE") is the texture's type instead, matched as a whole
 against one of `tags`, so "tag:normal" is Normal and "tag:*normal" also
 Model-Space Normal. `tags`: the names of the file's texture type, empty for
 a file that is no texture (no tag word matches it).
 "armor tag:normal | tag:spec*" finds the normal maps with "armor" in their
 path and every specular map.
*>
fn bool matches_file(String filter, String path, String[] tags)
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
		if (all_words_match(term, path, tags)) return true;
	}
	return !has_terms;
}

fn bool all_words_match(String term, String path, String[] tags) @private
{
	sz start = 0;
	for (sz i = 0; i <= term.len; i++)
	{
		if (i < term.len && term[i] != ' ' && term[i] != '\t') continue;
		String word = term[start:i - start];
		start = i + 1;
		if (!word.len) continue;
		String tag_word;
		if (word.len > 4 && lower(word[0]) == 't' && lower(word[1]) == 'a' && lower(word[2]) == 'g' && word[3] == ':')
		{
			tag_word = word[4..];
		}
		else if (word.len > 1 && word[0] == '#')
		{
			tag_word = word[1..];
		}
		if (tag_word.len)
		{
			bool hit = false;
			foreach (t : tags) if (glob_whole(tag_word, t)) hit = true;
			if (!hit) return false;
		}
		else if (!glob_anywhere(word, path))
		{
			return false;
		}
	}
	return true;
}

<* Whether `filter` has a tag word (so the texture types need working out). *>
fn bool has_tag_words(String filter)
{
	for (sz i = 0; i < filter.len; i++)
	{
		bool word_start = i == 0 || filter[i - 1] == ' ' || filter[i - 1] == '\t' || filter[i - 1] == '|';
		if (!word_start) continue;
		if (filter[i] == '#') return true;
		if (i + 4 <= filter.len && lower(filter[i]) == 't' && lower(filter[i + 1]) == 'a' && lower(filter[i + 2]) == 'g' && filter[i + 3] == ':') return true;
	}
	return false;
}
