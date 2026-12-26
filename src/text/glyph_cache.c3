<*
 Rendered glyphs of a font. The number of entries and their memory are bounded. When there is no
 room, entries that were used just once or not since the last search make place first.
*>
module bt::text;
import std::math;

const int MAX_CACHED_GLYPHS = 4096;
const sz MAX_CACHED_BYTES = 16 * 1024 * 1024;
const int FIRST_ENTRIES @private = 128;

<* An image of a character, of a cluster or of a ligature. *>
struct Glyph
{
	<* Offset from the pen position on the baseline to the top left pixel. *>
	int left;
	int top;
	int width;
	int height;
	<* How much of each pixel is covered. Empty for a colored glyph and for one without any ink. *>
	char[] coverage;
	<* Colored: 0xAARRGGBB, premultiplied. *>
	uint[] pixels;
	<* The font has no ligature for this run, so its characters have to be drawn one by one. *>
	bool plain;
}

fn sz Glyph.bytes(&self) => self.coverage.len + self.pixels.len * uint::size;

fn void Glyph.free(&self)
{
	if (self.coverage.len) mem::free(self.coverage.ptr);
	if (self.pixels.len) mem::free(self.pixels.ptr);
	*self = {};
}

enum GlyphKind : char @private
{
	CHARACTER,
	CLUSTER,
	RUN,
}

struct GlyphKey @private
{
	GlyphKind kind;
	char style;
	char cells;
	uint codepoint;
	<* Only for clusters and runs. *>
	uint[] text;
}

struct GlyphEntry @private
{
	GlyphKey key;
	Glyph glyph;
	uint hash;
	<* The next entry of the chain or of the free ones, plus one. *>
	uint next;
	bool in_use;
	bool recent;
}

struct GlyphCache
{
	GlyphEntry[] entries;
	uint[] buckets;
	uint free;
	int used;
	sz bytes;
	int hand;
	// For --diagnostics.
	long hits;
	long misses;
	long evictions;
}

fn uint GlyphKey.hash(&self)
{
	uint hash = 2166136261;
	hash = (hash ^ (uint)self.kind.ordinal) * 16777619;
	hash = (hash ^ self.style) * 16777619;
	hash = (hash ^ self.cells) * 16777619;
	hash = (hash ^ self.codepoint) * 16777619;
	foreach (c : self.text) hash = (hash ^ c) * 16777619;
	return hash ^ (hash >> 15);
}

fn bool GlyphKey.matches(&self, GlyphKey* other)
{
	if (self.kind != other.kind || self.style != other.style || self.cells != other.cells || self.codepoint != other.codepoint) return false;
	if (self.text.len != other.text.len) return false;
	foreach (i, c : self.text) if (c != other.text[i]) return false;
	return true;
}

<* The pointer is valid until the next call of add(). *>
fn Glyph* GlyphCache.find(&self, GlyphKey* key, uint hash)
{
	if (self.buckets.len)
	{
		for (uint i = self.buckets[hash & (uint)(self.buckets.len - 1)]; i; i = self.entries[i - 1].next)
		{
			GlyphEntry* entry = &self.entries[i - 1];
			if (entry.hash != hash || !entry.key.matches(key)) continue;
			entry.recent = true;
			self.hits++;
			return &entry.glyph;
		}
	}
	self.misses++;
	return null;
}

<* Takes over the memory of the glyph and copies the text of the key. *>
fn Glyph* GlyphCache.add(&self, GlyphKey* key, uint hash, Glyph glyph)
{
	while (self.used && self.bytes + glyph.bytes() > MAX_CACHED_BYTES) self.evict();
	if (!self.free)
	{
		if (self.entries.len < MAX_CACHED_GLYPHS)
		{
			self.grow();
		}
		else
		{
			self.evict();
		}
	}
	uint number = self.free - 1;
	GlyphEntry* entry = &self.entries[number];
	self.free = entry.next;
	uint* bucket = &self.buckets[hash & (uint)(self.buckets.len - 1)];
	*entry = { .key = *key, .glyph = glyph, .hash = hash, .next = *bucket, .in_use = true };
	if (key.text.len)
	{
		entry.key.text = mem::alloc_array(uint, key.text.len);
		entry.key.text[..] = key.text[..];
	}
	*bucket = number + 1;
	self.used++;
	self.bytes += glyph.bytes();
	return &entry.glyph;
}

fn void GlyphCache.grow(&self)
{
	sz old = self.entries.len;
	sz size = old ? 2 * old : FIRST_ENTRIES;
	GlyphEntry[] entries = mem::new_array(GlyphEntry, size);
	entries[:old] = self.entries[..];
	if (old) mem::free(self.entries.ptr);
	self.entries = entries;
	if (self.buckets.len) mem::free(self.buckets.ptr);
	self.buckets = mem::new_array(uint, size);
	self.free = 0;
	for (sz i = size - 1; i >= 0; i--)
	{
		GlyphEntry* entry = &entries[i];
		uint* head = entry.in_use ? &self.buckets[entry.hash & (uint)(size - 1)] : &self.free;
		entry.next = *head;
		*head = (uint)i + 1;
	}
}

<* @require self.used > 0 *>
fn void GlyphCache.evict(&self)
{
	while (true)
	{
		int number = self.hand;
		self.hand = (number + 1) % (int)self.entries.len;
		GlyphEntry* entry = &self.entries[number];
		if (!entry.in_use) continue;
		if (entry.recent)
		{
			entry.recent = false;
			continue;
		}
		uint* link = &self.buckets[entry.hash & (uint)(self.buckets.len - 1)];
		while (*link != (uint)number + 1) link = &self.entries[*link - 1].next;
		*link = entry.next;
		self.bytes -= entry.glyph.bytes();
		self.used--;
		self.evictions++;
		entry.release();
		entry.next = self.free;
		self.free = (uint)number + 1;
		return;
	}
}

fn void GlyphEntry.release(&self)
{
	self.glyph.free();
	if (self.key.text.len) mem::free(self.key.text.ptr);
	*self = {};
}

<* Drops everything but keeps the counters. *>
fn void GlyphCache.clear(&self)
{
	foreach (&entry : self.entries) if (entry.in_use) entry.release();
	if (self.entries.len) mem::free(self.entries.ptr);
	if (self.buckets.len) mem::free(self.buckets.ptr);
	*self = { .hits = self.hits, .misses = self.misses, .evictions = self.evictions };
}
