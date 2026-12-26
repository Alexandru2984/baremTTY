<*
 Hyperlinks (OSC 8). A cell holds the number of its link in the upper half of Cell.flags, 0 for none.
 The terminal only stores addresses. Opening one is up to the user and the application.
*>
module bt::term;

<* Position of the number of a link in Cell.flags. *>
const uint LINK_SHIFT = 16;
const uint LINK_MASK = 0xFFFF_0000;
<* Different links at the same time. Further ones are not marked as links. *>
const int MAX_LINKS = 4096;
<* The limit of other terminals too. *>
const sz MAX_URI = 2083;
const sz MAX_LINK_ID @private = 250;

struct Link
{
	<* The address, followed by the name that joins separate parts of the same link. *>
	char[] text;
	sz uri_length;
	uint hash;
	<* The next link of the chain or free entry, as a link number. *>
	uint next;
	bool marked;
}

const int LINK_BUCKETS @private = 1024;

struct LinkTable
{
	<* Link number n is entry n - 1. *>
	Link[] entries;
	uint[LINK_BUCKETS] buckets;
	uint free;
	int used;
	long refused;
}

fn void LinkTable.free_all(&self)
{
	foreach (&link : self.entries) if (link.text.len) mem::free(link.text.ptr);
	if (self.entries.len) mem::free(self.entries.ptr);
	*self = {};
}

<* The address of a link, empty if there is none with this number. *>
fn String Terminal.link_uri(&self, uint number)
{
	if (!number || number > self.links.entries.len) return "";
	Link* link = &self.links.entries[number - 1];
	return (String)link.text[:link.uri_length];
}

<* The number of the link at a position of the screen or the history, 0 for none. *>
fn uint Terminal.link_at(&self, int x, sz y) => self.grid.line(y).at(x).flags >> LINK_SHIFT;

<*
 `OSC 8 ; parameters ; address`: text that follows belongs to the link, or to none if the address is
 empty. Only printable ASCII is accepted, as the specification demands. This also rules out
 characters that make an address look like another one.
*>
fn void Terminal.set_link(&self, String arguments)
{
	Cell* pen = &self.cursor.pen;
	pen.flags &= ~LINK_MASK;
	sz? separator = arguments.index_of_char(';');
	if (catch separator) return;
	String parameters = arguments[:separator];
	String uri = arguments[separator + 1..];
	if (!uri.len || uri.len > MAX_URI) return;
	foreach (c : uri) if (c <= ' ' || c >= 0x7F) return;

	String id;
	while (parameters.len)
	{
		String parameter = parameters;
		if (try end = parameters.index_of_char(':'))
		{
			parameter = parameters[:end];
			parameters = parameters[end + 1..];
		}
		else
		{
			parameters = "";
		}
		if (parameter.starts_with("id=")) id = parameter[3..];
	}
	if (id.len > MAX_LINK_ID) id = id[:MAX_LINK_ID];
	pen.flags |= self.intern_link(uri, id) << LINK_SHIFT;
}

fn uint Terminal.intern_link(&self, String uri, String id)
{
	LinkTable* table = &self.links;
	uint hash = 2166136261;
	foreach (c : uri) hash = (hash ^ c) * 16777619;
	foreach (c : id) hash = (hash ^ c) * 16777619;
	uint* bucket = &table.buckets[hash % LINK_BUCKETS];
	for (uint number = *bucket; number; number = table.entries[number - 1].next)
	{
		Link* link = &table.entries[number - 1];
		if (link.hash != hash || link.uri_length != uri.len || link.text.len != uri.len + id.len) continue;
		if ((String)link.text[:uri.len] == uri && (String)link.text[uri.len..] == id) return number;
	}
	if (!table.free)
	{
		if (table.entries.len < MAX_LINKS)
		{
			table.grow();
		}
		else
		{
			// As for clusters: output made for this must not cause a collection each time.
			if (table.refused++ % (MAX_LINKS / 8) != 0) return 0;
			self.collect_links();
			if (!table.free) return 0;
			table.refused = 0;
		}
	}
	uint number = table.free;
	Link* link = &table.entries[number - 1];
	table.free = link.next;
	*link = { .text = mem::alloc_array(char, uri.len + id.len), .uri_length = uri.len, .hash = hash, .next = *bucket };
	link.text[:uri.len] = uri[..];
	link.text[uri.len..] = id[..];
	*bucket = number;
	table.used++;
	return number;
}

fn void LinkTable.grow(&self)
{
	sz old = self.entries.len;
	Link[] entries = mem::new_array(Link, old ? 2 * old : 16);
	entries[:old] = self.entries[..];
	if (old) mem::free(self.entries.ptr);
	self.entries = entries;
	self.link_all();
}

<* Builds the chains and the list of free entries. *>
fn void LinkTable.link_all(&self)
{
	self.buckets = {};
	self.free = 0;
	self.used = 0;
	for (sz i = self.entries.len - 1; i >= 0; i--)
	{
		Link* link = &self.entries[i];
		uint* head = link.text.len ? &self.buckets[link.hash % LINK_BUCKETS] : &self.free;
		link.next = *head;
		*head = (uint)i + 1;
		if (link.text.len) self.used++;
	}
}

<* Drops the links that no cell uses any more. *>
fn void Terminal.collect_links(&self)
{
	Link[] entries = self.links.entries;
	Grid*[2] grids = { &self.primary, &self.alternate };
	foreach (grid : grids)
	{
		for (sz y = -grid.history; y < grid.rows; y++)
		{
			Line* line = grid.line(y);
			foreach (&cell : line.cells[:line.used])
			{
				uint number = cell.flags >> LINK_SHIFT;
				if (number) entries[number - 1].marked = true;
			}
		}
	}
	foreach (&cursor : self.saved)
	{
		uint number = cursor.pen.flags >> LINK_SHIFT;
		if (number) entries[number - 1].marked = true;
	}
	foreach (&link : entries)
	{
		if (!link.marked && link.text.len)
		{
			mem::free(link.text.ptr);
			*link = {};
		}
		link.marked = false;
	}
	self.links.link_all();
}
