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

<* Returns 0 for combining characters, 1 or 2 otherwise. *>
fn int char_width(uint codepoint)
{
	if (codepoint < 0x300 || !width_table_loaded) return 1;
	int width = wcwidth((CInt)codepoint);
	// Unassigned characters, possibly newer than the table, have a width of -1.
	return width < 0 ? 1 : width;
}
