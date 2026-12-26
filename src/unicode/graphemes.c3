<*
 Properties of characters and division of text into grapheme clusters, what a reader takes for one
 character, by the rules for extended clusters in UAX #29. See docs/unicode.md for the policy
 about widths.
*>
module bt::unicode;

<* Grapheme_Cluster_Break, refined by the two other properties its rules refer to. *>
enum BreakClass : char
{
	OTHER,
	CONTROL,
	CR,
	LF,
	EXTEND,
	<* Extend with InCB=Extend. *>
	EXTEND_CONJUNCT,
	<* Extend with InCB=Linker. *>
	LINKER,
	ZWJ,
	REGIONAL,
	PREPEND,
	SPACING,
	HANGUL_L,
	HANGUL_V,
	HANGUL_T,
	HANGUL_LV,
	HANGUL_LVT,
	<* Extended_Pictographic *>
	PICTOGRAPHIC,
	<* InCB=Consonant *>
	CONSONANT,
}

const uint VARIATION_TEXT = 0xFE0E;
const uint VARIATION_EMOJI = 0xFE0F;


<* The entry of the table for a code point. Numbers beyond Unicode are treated like U+10FFFF. *>
fn char properties(uint codepoint) @inline
{
	if (codepoint > 0x10FFFF) codepoint = 0x10FFFF;
	return BLOCKS[(uint)BLOCK_INDEX[codepoint >> 8] << 8 | (codepoint & 0xFF)];
}

fn BreakClass class_of(char properties) @inline => BreakClass::from_ordinal(properties & 0x1F);

<* Number of cells: 0, 1 or 2. `ambiguous` is the width of characters that are wide in East Asian fonts only. *>
fn int width_of(char properties, int ambiguous = 1) @inline
{
	// The table has 3 for ambiguous ones. They mix with others in many languages, so a branch would
	// often be predicted wrong. Instead this looks up one of four widths of two bits each.
	return (0b10_01_00 | ambiguous << 6) >> ((properties >> 5 & 3) * 2) & 3;
}

fn int width(uint codepoint) => width_of(properties(codepoint));

<* Whether U+FE0E and U+FE0F select between a text and an emoji form of the character. *>
fn bool has_variations(uint codepoint) @inline => properties(codepoint) & 0x80 != 0;

<* A set of classes, one bit for each. *>
macro uint set_of(...) @const @private
{
	uint $set;
	$for var $i = 0; $i < $vaarg.len; $i++:
		BreakClass $class = $vaarg[$i];
		$set |= 1u << $class.ordinal;
	$endfor
	return $set;
}

const uint JOIN_ALL @private = set_of(EXTEND, EXTEND_CONJUNCT, LINKER, ZWJ, SPACING);

<*
 For every class in the order of the enum, which ones can follow it without a break. Whether they do
 depends on what was before, see has_no_break(). There is always a break between all others.
*>
const uint[BreakClass::len] MAY_JOIN @private = {
	JOIN_ALL, // OTHER
	0, // CONTROL
	set_of(LF), // CR
	0, // LF
	JOIN_ALL, // EXTEND
	JOIN_ALL | set_of(CONSONANT), // EXTEND_CONJUNCT
	JOIN_ALL | set_of(CONSONANT), // LINKER
	JOIN_ALL | set_of(CONSONANT, PICTOGRAPHIC), // ZWJ
	JOIN_ALL | set_of(REGIONAL), // REGIONAL
	~set_of(CONTROL, CR, LF), // PREPEND
	JOIN_ALL, // SPACING
	JOIN_ALL | set_of(HANGUL_L, HANGUL_V, HANGUL_LV, HANGUL_LVT), // HANGUL_L
	JOIN_ALL | set_of(HANGUL_V, HANGUL_T), // HANGUL_V
	JOIN_ALL | set_of(HANGUL_T), // HANGUL_T
	JOIN_ALL | set_of(HANGUL_V, HANGUL_T), // HANGUL_LV
	JOIN_ALL | set_of(HANGUL_T), // HANGUL_LVT
	JOIN_ALL, // PICTOGRAPHIC
	JOIN_ALL, // CONSONANT
};

<* Finds the boundaries in a text that arrives character by character. *>
struct Segmenter
{
	BreakClass previous;
	<* The cluster ends with a pictographic character and Extend characters, maybe a ZWJ. *>
	bool pictographic;
	<* The cluster ends with a consonant and characters that continue a conjunct. *>
	bool consonant;
	<* There was a linker since that consonant. *>
	bool linked;
	<* The cluster ends with a regional indicator that has no partner yet. *>
	bool regional;
}

<* Starts a cluster with a character, whatever was before. *>
fn void Segmenter.start(&self, BreakClass next) @inline
{
	*self = {
		.previous = next,
		.pictographic = next == PICTOGRAPHIC,
		.consonant = next == CONSONANT,
		.regional = next == REGIONAL,
	};
}

<*
 Takes the next character. Returns true if it belongs to the cluster before it, and false if it
 starts a new one.
*>
fn bool Segmenter.joins(&self, BreakClass next) @inline
{
	// The table decides for nearly all text.
	if (!(MAY_JOIN[self.previous.ordinal] >> next.ordinal & 1) || !self.has_no_break(next))
	{
		self.start(next);
		return false;
	}
	switch (next)
	{
		case LINKER:
			self.linked = self.consonant;
		case EXTEND_CONJUNCT:
		case ZWJ:
			break;
		case CONSONANT:
			self.consonant = true;
			self.linked = false;
		default:
			self.consonant = false;
			self.linked = false;
	}
	// Only one ZWJ, directly before the next character.
	self.pictographic = next == PICTOGRAPHIC || (self.pictographic && self.previous != ZWJ && (is_extend(next) || next == ZWJ));
	// The first of a pair can also join a Prepend character. The second one completes the pair.
	self.regional = next == REGIONAL && !self.regional;
	self.previous = next;
	return true;
}

fn bool is_extend(BreakClass c) @inline @private => c == EXTEND || c == EXTEND_CONJUNCT || c == LINKER;

fn bool Segmenter.has_no_break(&self, BreakClass next)
{
	BreakClass previous = self.previous;
	switch (previous)
	{
		case CR:
			return next == LF; // GB3
		case LF:
		case CONTROL:
			return false; // GB4
		default:
			break;
	}
	switch (next)
	{
		case CR:
		case LF:
		case CONTROL:
			return false; // GB5
		case EXTEND:
		case EXTEND_CONJUNCT:
		case LINKER:
		case ZWJ: // GB9
		case SPACING: // GB9a
			return true;
		case HANGUL_L:
		case HANGUL_LV:
		case HANGUL_LVT:
			if (previous == HANGUL_L) return true; // GB6
		case HANGUL_V:
			if (previous == HANGUL_L || previous == HANGUL_LV || previous == HANGUL_V) return true; // GB6, GB7
		case HANGUL_T:
			if (previous == HANGUL_LV || previous == HANGUL_V || previous == HANGUL_LVT || previous == HANGUL_T) return true; // GB7, GB8
		case CONSONANT:
			if (self.consonant && self.linked) return true; // GB9c
		case PICTOGRAPHIC:
			if (self.pictographic && previous == ZWJ) return true; // GB11
		case REGIONAL:
			if (self.regional) return true; // GB12, GB13
		default:
			break;
	}
	return previous == PREPEND; // GB9b
}
