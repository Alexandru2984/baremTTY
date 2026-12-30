<*
 How the panes of a tab divide its room: a tree of parts, of which the last ones are panes and all others are
 divided in two. Only about geometry, panes.c3 has everything else.
*>
module bt::app;
import std::math @norecurse;
import bt::gfx;

<* The number of physical pixels that parts need. *>
struct PartRules
{
	<* Between two parts. *>
	int line;
	<* The smallest pane. *>
	int width;
	int height;
}

enum Direction
{
	LEFT,
	RIGHT,
	UP,
	DOWN,
}

fn bool Direction.vertical(self) => self == UP || self == DOWN;
fn bool Direction.forward(self) => self == RIGHT || self == DOWN;

struct Part
{
	Part* parent;
	<* Null for a pane. *>
	Part*[2] halves;
	<* The second half is below the first one, and not at its right side. *>
	bool stacked;
	<* What the first half gets, from 0 to 1. *>
	double share;
	<* Null for a divided part. *>
	Pane* pane;
	<* Set by arrange(). *>
	Rect area;
}

fn Part* new_part(Pane* pane, Part* parent = null)
{
	Part* part = mem::new(Part, { .parent = parent, .pane = pane });
	pane.part = part;
	return part;
}

<* Frees all parts, but not the panes. *>
fn void Part.free(&self)
{
	if (!self.pane) foreach (half : self.halves) half.free();
	mem::free(self);
}

<* Gives half of a pane to a new one. *>
fn void Part.divide(&self, Pane* pane, bool stacked)
{
	self.halves = { new_part(self.pane, self), new_part(pane, self) };
	self.pane = null;
	self.stacked = stacked;
	self.share = 0.5;
}

<*
 Removes a pane, whose room goes to the other half.
 @require self.pane != null && self.parent != null
 @return "The pane next to it"
*>
fn Pane* Part.remove(&self)
{
	Part* parent = self.parent;
	int index = parent.halves[0] == self ? 0 : 1;
	Part* other = parent.halves[1 - index];
	// The parent becomes the other half, so that nothing changes above of it.
	parent.halves = other.halves;
	parent.stacked = other.stacked;
	parent.share = other.share;
	parent.pane = other.pane;
	if (parent.pane)
	{
		parent.pane.part = parent;
	}
	else
	{
		foreach (half : parent.halves) half.parent = parent;
	}
	mem::free(other);
	mem::free(self);
	while (!parent.pane) parent = parent.halves[index];
	return parent.pane;
}

<* The least extent of a part in one direction. *>
fn int Part.least(&self, bool vertical, PartRules* rules)
{
	if (self.pane) return vertical ? rules.height : rules.width;
	int first = self.halves[0].least(vertical, rules);
	int second = self.halves[1].least(vertical, rules);
	return self.stacked == vertical ? first + rules.line + second : math::max(first, second);
}

<* Divides an area. In a window that is too small for all, only the shares count, and parts can become empty. *>
fn void Part.arrange(&self, Rect area, PartRules* rules)
{
	self.area = area;
	if (self.pane) return;
	int room = math::max((self.stacked ? area.height : area.width) - rules.line, 0);
	int least = self.halves[0].least(self.stacked, rules);
	int most = room - self.halves[1].least(self.stacked, rules);
	int length = (int)math::round(self.share * room);
	if (least <= most) length = math::clamp(length, least, most);
	Rect[2] areas = { area, area };
	if (self.stacked)
	{
		areas[0].height = length;
		areas[1].y += length + rules.line;
		areas[1].height = room - length;
	}
	else
	{
		areas[0].width = length;
		areas[1].x += length + rules.line;
		areas[1].width = room - length;
	}
	foreach (i, half : self.halves) half.arrange(areas[i], rules);
}

<* The line between the halves of a divided part. *>
fn Rect Part.line(&self)
{
	Rect first = self.halves[0].area;
	Rect second = self.halves[1].area;
	if (self.stacked) return { first.x, first.y + first.height, first.width, second.y - first.y - first.height };
	return { first.x + first.width, first.y, second.x - first.x - first.width, first.height };
}

<* The pane at a position, or the nearest one. *>
fn Pane* Part.pane_at(&self, double x, double y)
{
	Part* part = self;
	while (!part.pane)
	{
		Rect second = part.halves[1].area;
		bool beyond = part.stacked ? y >= second.y : x >= second.x;
		part = part.halves[beyond ? 1 : 0];
	}
	return part.pane;
}

<* The part whose line is at a position, or at most so many pixels away from it. *>
fn Part* Part.line_at(&self, double x, double y, int reach)
{
	Part* part = self;
	while (!part.pane)
	{
		Rect line = part.line();
		double position = part.stacked ? y - line.y : x - line.x;
		int end = (part.stacked ? line.height : line.width) + reach;
		if (position + reach >= 0 && position < end) return part;
		part = part.halves[position > 0 ? 1 : 0];
	}
	return null;
}

<* The pane next to the middle of a side, or null at the edge of the window. *>
fn Pane* Part.neighbor(&self, Direction direction)
{
	Part* part = self;
	// Up to the part that is divided in this direction, with this one in the half where it goes on.
	while (part.parent && (part.parent.stacked != direction.vertical() || part.parent.halves[direction.forward() ? 1 : 0] == part)) part = part.parent;
	if (!part.parent) return null;
	part = part.parent.halves[direction.forward() ? 1 : 0];
	double x = self.area.x + self.area.width / 2.0;
	double y = self.area.y + self.area.height / 2.0;
	while (!part.pane)
	{
		if (part.stacked == direction.vertical())
		{
			part = part.halves[direction.forward() ? 0 : 1];
			continue;
		}
		Rect second = part.halves[1].area;
		bool beyond = part.stacked ? y >= second.y : x >= second.x;
		part = part.halves[beyond ? 1 : 0];
	}
	return part.pane;
}

<* Moves the line of a divided part, as far as the halves allow it. The position is that of its first pixel. *>
fn void Part.move_line(&self, double position, PartRules* rules)
{
	int start = self.stacked ? self.area.y : self.area.x;
	int room = (self.stacked ? self.area.height : self.area.width) - rules.line;
	int least = self.halves[0].least(self.stacked, rules);
	int most = room - self.halves[1].least(self.stacked, rules);
	if (least > most) return;
	self.share = math::clamp(position - start, (double)least, (double)most) / room;
	// At once, because the next step may come before the next frame.
	self.arrange(self.area, rules);
}

<* The next part around this one whose line moves in this direction. *>
fn Part* Part.line_around(&self, bool vertical)
{
	Part* part = self.parent;
	while (part && part.stacked != vertical) part = part.parent;
	return part;
}

<* How many panes are next to each other in one direction. *>
fn int Part.lanes(&self, bool vertical)
{
	if (self.pane) return 1;
	int first = self.halves[0].lanes(vertical);
	int second = self.halves[1].lanes(vertical);
	return self.stacked == vertical ? first + second : math::max(first, second);
}

<* Gives all panes the same size, as far as that is possible. *>
fn void Part.balance(&self)
{
	if (self.pane) return;
	double first = self.halves[0].lanes(self.stacked);
	self.share = first / (first + self.halves[1].lanes(self.stacked));
	foreach (half : self.halves) half.balance();
}
