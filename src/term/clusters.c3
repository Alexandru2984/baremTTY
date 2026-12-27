<*
 Storage for clusters of several code points, like a letter with accents or an emoji sequence. Each
 one is stored once and cells refer to it by number, so ordinary text costs nothing extra.

 Nothing counts the references. When the table is full, the terminal marks the clusters that are
 still on the screen or in the history and drops the others.
*>
module bt::term;
import std::math;

<* Set in Cell.codepoint if the rest is the number of a cluster. *>
const uint CLUSTER = 1u << 31;

<* Longer clusters are cut. The longest emoji sequences have about ten code points. *>
const int MAX_CLUSTER_LENGTH = 32;
<* Together with the maximum length, this limits the table to about 6 MiB. *>
const int MAX_CLUSTERS = 32768;
const int FIRST_CLUSTERS @private = 64;

excuse NO_ROOM_FOR_CLUSTER;

struct ClusterTable
{
	<* A free entry has no text. *>
	ClusterEntry[] entries;
	<* Hash chains, as many as entries, holding the number of the first entry plus one. *>
	uint[] buckets;
	int used;
	<* The first free entry plus one. *>
	uint free;
	Collections collections;
}

<*
 Decides when it is worth looking for entries that are not needed any more. That reads all cells, so
 output that is made for this must not make it happen again and again.
*>
struct Collections
{
	<* Entries that found no room since the last collection. *>
	int refused;
	<* Grid.pushed at that time. *>
	sz pushed;
}

<*
 Whether to collect, when there is no room: the first time, after `patience` attempts in vain, or when a
 quarter of the lines are new, which costs little compared with the output of these lines.
*>
fn bool Collections.due(&self, Grid* grid, int patience)
{
	// The numbers of lines start anew when the size changes.
	sz pushed = grid.pushed - self.pushed;
	bool due = self.refused % patience == 0 || pushed < 0 || pushed > (grid.limit + grid.rows) / 4;
	if (due) *self = { .pushed = grid.pushed };
	self.refused++;
	return due;
}

struct ClusterEntry @private
{
	uint[] text;
	uint hash;
	<* The next entry of the chain or of the free ones, plus one. *>
	uint next;
	bool marked;
}

fn void ClusterTable.free_all(&self)
{
	foreach (&entry : self.entries) if (entry.text.len) mem::free(entry.text.ptr);
	if (self.entries.len) mem::free(self.entries.ptr);
	if (self.buckets.len) mem::free(self.buckets.ptr);
	*self = {};
}

<* FNV-1a over whole code points. *>
fn uint hash_of(uint[] text) @private
{
	uint hash = 2166136261;
	foreach (c : text) hash = (hash ^ c) * 16777619;
	return hash ^ hash >> 15;
}

<*
 Returns the value for Cell.codepoint that stands for a cluster.
 @require text.len > 1 && text.len <= MAX_CLUSTER_LENGTH
*>
fn uint? ClusterTable.intern(&self, uint[] text)
{
	uint hash = hash_of(text);
	if (self.buckets.len)
	{
		for (uint i = self.buckets[hash & (uint)(self.buckets.len - 1)]; i; i = self.entries[i - 1].next)
		{
			ClusterEntry* entry = &self.entries[i - 1];
			if (entry.hash == hash && same_text(entry.text, text)) return CLUSTER | (i - 1);
		}
	}
	if (!self.free)
	{
		if (self.entries.len == MAX_CLUSTERS) return NO_ROOM_FOR_CLUSTER~;
		self.grow();
	}
	uint number = self.free - 1;
	ClusterEntry* entry = &self.entries[number];
	self.free = entry.next;
	uint* bucket = &self.buckets[hash & (uint)(self.buckets.len - 1)];
	*entry = { .text = mem::alloc_array(uint, text.len), .hash = hash, .next = *bucket };
	entry.text[..] = text[..];
	*bucket = number + 1;
	self.used++;
	return CLUSTER | number;
}

fn bool same_text(uint[] a, uint[] b) @private
{
	if (a.len != b.len) return false;
	foreach (i, c : a) if (c != b[i]) return false;
	return true;
}

fn void ClusterTable.grow(&self)
{
	sz old = self.entries.len;
	sz size = old ? 2 * old : FIRST_CLUSTERS;
	ClusterEntry[] entries = mem::new_array(ClusterEntry, size);
	entries[:old] = self.entries[..];
	if (old) mem::free(self.entries.ptr);
	self.entries = entries;
	if (self.buckets.len) mem::free(self.buckets.ptr);
	self.buckets = mem::new_array(uint, size);
	self.link_all();
}

<* Builds the chains and the list of free entries. *>
fn void ClusterTable.link_all(&self)
{
	foreach (&bucket : self.buckets) *bucket = 0;
	self.free = 0;
	self.used = 0;
	for (sz i = self.entries.len - 1; i >= 0; i--)
	{
		ClusterEntry* entry = &self.entries[i];
		uint* head = entry.text.len ? &self.buckets[entry.hash & (uint)(self.buckets.len - 1)] : &self.free;
		entry.next = *head;
		*head = (uint)i + 1;
		if (entry.text.len) self.used++;
	}
}

<* @require codepoint & CLUSTER != 0 *>
fn uint[] ClusterTable.get(&self, uint codepoint) @inline => self.entries[codepoint & ~CLUSTER].text;

fn void ClusterTable.mark(&self, Grid* grid)
{
	for (sz y = -grid.history; y < grid.rows; y++)
	{
		Line* line = grid.line(y);
		foreach (&cell : line.cells[:line.used])
		{
			if (cell.codepoint & CLUSTER) self.entries[cell.codepoint & ~CLUSTER].marked = true;
		}
	}
}

<* Drops everything that was not marked. *>
fn void ClusterTable.sweep(&self)
{
	foreach (&entry : self.entries)
	{
		if (!entry.marked && entry.text.len)
		{
			mem::free(entry.text.ptr);
			entry.text = {};
		}
		entry.marked = false;
	}
	self.link_all();
}

// ---- Use by the terminal ----

<* The code points of a cell. `single` provides the room for the usual case. *>
fn uint[] Terminal.text_of(&self, Cell cell, uint[1]* single) @inline
{
	if (cell.codepoint & CLUSTER) return self.clusters.get(cell.codepoint);
	(*single)[0] = cell.codepoint;
	return cell.codepoint ? (*single)[..] : (*single)[:0];
}

<* The first code point of a cell, 0 if it is empty. *>
fn uint Terminal.base_of(&self, Cell cell) @inline
{
	return cell.codepoint & CLUSTER ? self.clusters.get(cell.codepoint)[0] : cell.codepoint;
}

<*
 After the screen or the history was emptied, much may be free. Without a history it costs little to
 look, but with one these few bytes of output would cause a lot of work.
*>
fn void Terminal.expect_room(&self)
{
	if (self.primary.history) return;
	self.clusters.collections.refused = 0;
	self.links.collections.refused = 0;
}

fn uint? Terminal.intern(&self, uint[] text)
{
	uint? number = self.clusters.intern(text);
	if (try number) return number;
	if (self.clusters.collections.due(&self.primary, MAX_CLUSTERS / 8))
	{
		self.clusters.mark(&self.primary);
		self.clusters.mark(&self.alternate);
		self.clusters.sweep();
		if (self.clusters.used < MAX_CLUSTERS * 7 / 8) self.clusters.collections.refused = 0;
	}
	return self.clusters.intern(text);
}
