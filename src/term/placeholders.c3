<*
 Images as text: a program like tmux moves cells with the character U+10EEEE around, and each one shows
 the part of an image that belongs to it. The foreground color is the number of the image, and up to
 three combining marks count the row, the column and the highest byte of that number.
*>
module bt::term;
import std::math;

<* What a placeholder shows. *>
struct ImageCell
{
	bool valid;
	<* As in Cell.foreground. *>
	uint color;
	uint image;
	int row;
	int column;
}

fn bool Terminal.is_placeholder(&self, uint codepoint) @inline
{
	// Clusters are above all characters.
	if (codepoint < PLACEHOLDER) return false;
	return codepoint == PLACEHOLDER || (codepoint & CLUSTER && self.clusters.get(codepoint)[0] == PLACEHOLDER);
}

<*
 Reads a placeholder. What it leaves out follows from the cell to the left of it.
 @require self.is_placeholder(cell.codepoint)
*>
fn ImageCell Terminal.image_cell(&self, Cell cell, ImageCell left)
{
	uint[1] single;
	uint[] text = self.text_of(cell, &single);
	int[3] numbers = { -1, -1, -1 };
	foreach (i, mark : text[1 : math::min(text.len - 1, (sz)numbers.len)]) numbers[i] = number_of_mark(mark);
	ImageCell result = { .valid = true, .color = cell.foreground, .row = numbers[0], .column = numbers[1] };
	uint highest = numbers[2] >= 0 ? (uint)numbers[2] : 0;
	if (left.valid && left.color == cell.foreground && (result.row < 0 || result.row == left.row))
	{
		result.row = left.row;
		if (result.column < 0) result.column = left.column + 1;
		if (numbers[2] < 0 && result.column == left.column + 1) highest = left.image >> 24;
	}
	result.row = math::max(result.row, 0);
	result.column = math::max(result.column, 0);
	// An index into the palette is a number too.
	result.image = highest << 24 | (cell.foreground & 0xFFFFFF);
	return result;
}

<* The placement that the placeholders of an image refer to, null if there is none. *>
fn Placement* Terminal.virtual_placement(&self, uint id)
{
	bool alternate = self.in_alternate();
	foreach (&placement : self.images.placements)
	{
		if (placement.virtual && placement.image.id == id && placement.image.alternate == alternate) return placement;
	}
	return null;
}

<* Ranges of the marks that count, in this order: the first one and how many. From rowcolumn-diacritics.txt of the protocol. *>
const uint[2][*] NUMBER_MARKS @private = {
	{ 0x0305, 1 }, { 0x030D, 2 }, { 0x0310, 1 }, { 0x0312, 1 }, { 0x033D, 3 }, { 0x0346, 1 }, { 0x034A, 3 },
	{ 0x0350, 3 }, { 0x0357, 1 }, { 0x035B, 1 }, { 0x0363, 13 }, { 0x0483, 5 }, { 0x0592, 4 }, { 0x0597, 3 },
	{ 0x059C, 6 }, { 0x05A8, 2 }, { 0x05AB, 2 }, { 0x05AF, 1 }, { 0x05C4, 1 }, { 0x0610, 8 }, { 0x0657, 5 },
	{ 0x065D, 2 }, { 0x06D6, 7 }, { 0x06DF, 4 }, { 0x06E4, 1 }, { 0x06E7, 2 }, { 0x06EB, 2 }, { 0x0730, 1 },
	{ 0x0732, 2 }, { 0x0735, 2 }, { 0x073A, 1 }, { 0x073D, 1 }, { 0x073F, 3 }, { 0x0743, 1 }, { 0x0745, 1 },
	{ 0x0747, 1 }, { 0x0749, 2 }, { 0x07EB, 7 }, { 0x07F3, 1 }, { 0x0816, 4 }, { 0x081B, 9 }, { 0x0825, 3 },
	{ 0x0829, 5 }, { 0x0951, 1 }, { 0x0953, 2 }, { 0x0F82, 2 }, { 0x0F86, 2 }, { 0x135D, 3 }, { 0x17DD, 1 },
	{ 0x193A, 1 }, { 0x1A17, 1 }, { 0x1A75, 8 }, { 0x1B6B, 1 }, { 0x1B6D, 7 }, { 0x1CD0, 3 }, { 0x1CDA, 2 },
	{ 0x1CE0, 1 }, { 0x1DC0, 2 }, { 0x1DC3, 7 }, { 0x1DCB, 2 }, { 0x1DD1, 22 }, { 0x1DFE, 1 }, { 0x20D0, 2 },
	{ 0x20D4, 4 }, { 0x20DB, 2 }, { 0x20E1, 1 }, { 0x20E7, 1 }, { 0x20E9, 1 }, { 0x20F0, 1 }, { 0x2CEF, 3 },
	{ 0x2DE0, 32 }, { 0xA66F, 1 }, { 0xA67C, 2 }, { 0xA6F0, 2 }, { 0xA8E0, 18 }, { 0xAAB0, 1 }, { 0xAAB2, 2 },
	{ 0xAAB7, 2 }, { 0xAABE, 2 }, { 0xAAC1, 1 }, { 0xFE20, 7 }, { 0x10A0F, 1 }, { 0x10A38, 1 }, { 0x1D185, 5 },
	{ 0x1D1AA, 4 }, { 0x1D242, 3 },
};

<* The number a mark stands for, -1 for none. *>
fn int number_of_mark(uint codepoint) @private
{
	int number;
	foreach (range : NUMBER_MARKS)
	{
		if (codepoint < range[0]) return -1;
		if (codepoint - range[0] < range[1]) return number + (int)(codepoint - range[0]);
		number += (int)range[1];
	}
	return -1;
}
