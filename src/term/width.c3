<* Number of cells a character occupies. *>
module bt::term;
import libc;

const CInt LC_CTYPE @private = 0;
extern fn ZString setlocale(CInt category, ZString locale) @private;
extern fn CInt wcwidth(CInt codepoint) @private;

bool width_table_loaded @private;

<*
 Selects the character tables of the C library. Programs in the terminal use the same ones, so
 both agree about widths. Without them every character counts as one cell.
*>
fn void load_width_table()
{
	if (!width_table_loaded) width_table_loaded = setlocale(LC_CTYPE, "C.UTF-8") != null;
}

<*
 Widths plus one of all characters, 0 where not known yet. Filled in blocks on first use: calling
 wcwidth() for every character would take most of the time that is spent on text, and filling
 everything at the start would delay it. Memory that is never used costs nothing here.
*>
char[0x110000] widths @private;
const uint WIDTH_BLOCK @private = 256;

<* Returns 0 for combining characters, 1 or 2 otherwise. *>
fn int char_width(uint codepoint) @inline
{
	if (codepoint < 0x300 || codepoint >= widths.len) return 1;
	int width = widths[codepoint];
	if (!width) return load_widths(codepoint);
	return width - 1;
}

fn int load_widths(uint codepoint) @private @noinline
{
	uint start = codepoint & ~(WIDTH_BLOCK - 1);
	for (uint c = start; c < start + WIDTH_BLOCK; c++)
	{
		int width = width_table_loaded ? wcwidth((CInt)c) : 1;
		// Unassigned characters, possibly newer than the table, have a width of -1.
		widths[c] = (char)(width < 0 ? 2 : width + 1);
	}
	return widths[codepoint] - 1;
}
