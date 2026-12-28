<*
 The cells of the lines that have left the screen.

 Most lines are much shorter than the window is wide. So only their written cells are kept, one line behind the
 other in blocks of 64 KiB. Lines come in at one end and go at the other, or at the same one if the screen
 takes them back, and a block is used again or freed as soon as it has no line left.
*>
module bt::term;
import std::math;

<* With its header and that of the allocator such a block has 64 KiB. *>
const int BLOCK_CELLS @private = 4093;
<* A few cells are copied faster one by one than by a call. *>
const int FEW_CELLS @private = 8;

struct Block @private
{
	Block* older;
	Block* newer;
	<* Those that still exist. *>
	int lines;
	<* The first cell that no line has. *>
	int filled;
	int capacity;
	<* Puts the cells at a multiple of 16 bytes. *>
	int unused;
	Cell[*] cells;
}
$assert Block::size == 32;

struct LineStore
{
	Block* oldest;
	Block* newest;
	<* An empty one for the next lines, so that in a long flood nothing is allocated. *>
	Block* spare;
	<* Size of all blocks. *>
	sz bytes;
}

fn void LineStore.free(&self)
{
	while (Block* block = self.oldest)
	{
		self.oldest = block.newer;
		mem::free(block);
	}
	if (self.spare) mem::free(self.spare);
	*self = {};
}

<* Stores the cells of a line that has become the newest one, and lets it point there. *>
fn void LineStore.keep(&self, Line* line) @inline
{
	int count = line.used;
	Block* block = self.newest;
	if (@unlikely(!block || block.capacity - block.filled < count)) block = self.add_block(count);
	Cell* from = line.cells.ptr;
	Cell* to = (Cell*)&block.cells + block.filled;
	if (count <= FEW_CELLS)
	{
		for (int i = 0; i < count; i++) to[i] = from[i];
	}
	else
	{
		mem::copy(to, from, (sz)count * Cell::size);
	}
	block.filled += count;
	block.lines++;
	line.cells = to[:count];
}

<* Forgets the oldest line. *>
fn void LineStore.drop_oldest(&self) @inline
{
	if (--self.oldest.lines) return;
	self.remove_block(self.oldest);
}

<* Forgets the newest line. *>
fn void LineStore.drop_newest(&self, Line* line)
{
	self.newest.filled -= line.used;
	if (--self.newest.lines) return;
	self.remove_block(self.newest);
}

<* Lends an empty block to another store, that would have to allocate one. *>
fn void LineStore.pass_spare(&self, LineStore* other)
{
	if (!self.spare || other.spare) return;
	other.spare = self.spare;
	other.bytes += self.spare.size();
	self.bytes -= self.spare.size();
	self.spare = null;
}

<* Only for tests. *>
fn sz LineStore.count(&self)
{
	sz lines;
	for (Block* block = self.oldest; block; block = block.newer) lines += block.lines;
	return lines;
}

fn sz Block.size(&self) => Block::size + self.capacity * Cell::size;

fn Block* LineStore.add_block(&self, int needed) @noinline
{
	Block* block = self.spare;
	if (block && block.capacity >= needed)
	{
		self.spare = null;
	}
	else
	{
		int capacity = math::max(needed, BLOCK_CELLS);
		block = mem::alloc_with_padding(Block, capacity * Cell::size);
		block.capacity = capacity;
		self.bytes += block.size();
	}
	block.lines = 0;
	block.filled = 0;
	block.newer = null;
	block.older = self.newest;
	if (self.newest) self.newest.newer = block;
	self.newest = block;
	if (!self.oldest) self.oldest = block;
	return block;
}

fn void LineStore.remove_block(&self, Block* block) @noinline
{
	if (block.older) block.older.newer = block.newer;
	if (block.newer) block.newer.older = block.older;
	if (self.oldest == block) self.oldest = block.newer;
	if (self.newest == block) self.newest = block.older;
	if (!self.spare)
	{
		self.spare = block;
		return;
	}
	self.bytes -= block.size();
	mem::free(block);
}
