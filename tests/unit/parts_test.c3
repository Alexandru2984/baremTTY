<* How panes divide a tab. *>
module bt::tests::parts @private;
import std::core::test, std::math::random;
import bt::app @public, bt::gfx;

PartRules rules = { .line = 1, .width = 50, .height = 20 };

<* Checks that the panes fill the area without a gap, and that everything knows its place. *>
fn int check(Part* part)
{
	if (part.pane)
	{
		test::eq(part.pane.part, part);
		return 1;
	}
	Rect whole = part.area;
	Rect first = part.halves[0].area;
	Rect second = part.halves[1].area;
	Rect line = part.line();
	foreach (half : part.halves) test::eq(half.parent, part);
	if (part.stacked)
	{
		assert(first.y == whole.y && line.y == first.y + first.height && second.y == line.y + line.height && line.height == rules.line);
		assert(first.width == whole.width && second.width == whole.width && second.y + second.height == whole.y + whole.height);
	}
	else
	{
		assert(first.x == whole.x && line.x == first.x + first.width && second.x == line.x + line.width && line.width == rules.line);
		assert(first.height == whole.height && second.height == whole.height && second.x + second.width == whole.x + whole.width);
	}
	return check(part.halves[0]) + check(part.halves[1]);
}

<* Moves the line of a part from where it is now, as a key does. *>
fn void step(Part* part, int pixels)
{
	Rect line = part.line();
	part.move_line((double)((part.stacked ? line.y : line.x) + pixels), &rules);
}

module bt::tests::parts @test;
import std::core::test, std::math::random;
import bt::app @public, bt::gfx;

<*
 a | b
   |---
   | c
*>
struct Three
{
	Pane a;
	Pane b;
	Pane c;
	Part* root;
}

fn void Three.init(&self)
{
	self.root = app::new_part(&self.a);
	self.root.arrange({ 0, 30, 401, 201 }, &rules);
	self.a.part.divide(&self.b, false);
	self.b.part.divide(&self.c, true);
	self.root.arrange({ 0, 30, 401, 201 }, &rules);
}

fn void halves_are_equal()
{
	Three t;
	t.init();
	defer t.root.free();
	test::eq(check(t.root), 3);
	assert(t.a.part.area == (Rect) { 0, 30, 200, 201 });
	assert(t.b.part.area == (Rect) { 201, 30, 200, 100 });
	assert(t.c.part.area == (Rect) { 201, 131, 200, 100 });
}

fn void positions_belong_to_panes()
{
	Three t;
	t.init();
	defer t.root.free();
	test::eq(t.root.pane_at(10, 40), &t.a);
	test::eq(t.root.pane_at(201, 129), &t.b);
	test::eq(t.root.pane_at(300, 131), &t.c);
	// Outside there is always a nearest one.
	test::eq(t.root.pane_at(-5, 1000), &t.a);
	test::eq(t.root.pane_at(1000, 1000), &t.c);
	test::eq(t.root.line_at(200.5, 60, 0), t.root);
	test::eq(t.root.line_at(197, 60, 3), t.root);
	test::eq(t.root.line_at(196.9, 60, 3), null);
	test::eq(t.root.line_at(203.9, 60, 3), t.root);
	test::eq(t.root.line_at(204, 60, 3), null);
	test::eq(t.root.line_at(300, 130, 0), t.b.part.parent);
	test::eq(t.root.line_at(100, 130, 0), null);
}

fn void neighbors_are_at_the_middle_of_a_side()
{
	Three t;
	t.init();
	defer t.root.free();
	test::eq(t.a.part.neighbor(LEFT), null);
	test::eq(t.a.part.neighbor(UP), null);
	// The middle is at the line, which counts as the first half.
	test::eq(t.a.part.neighbor(RIGHT), &t.b);
	test::eq(t.b.part.neighbor(LEFT), &t.a);
	test::eq(t.c.part.neighbor(LEFT), &t.a);
	test::eq(t.b.part.neighbor(DOWN), &t.c);
	test::eq(t.c.part.neighbor(UP), &t.b);
	test::eq(t.b.part.neighbor(UP), null);
	test::eq(t.c.part.neighbor(DOWN), null);
	test::eq(t.c.part.neighbor(RIGHT), null);
	// Below of all three, seen from there the left half is above.
	Pane d;
	t.b.part.parent.move_line(60, &rules);
	t.root.arrange({ 0, 30, 401, 201 }, &rules);
	test::eq(t.a.part.neighbor(RIGHT), &t.c);
	t.c.part.divide(&d, true);
	t.root.arrange({ 0, 30, 401, 201 }, &rules);
	test::eq(t.b.part.neighbor(DOWN), &t.c);
	test::eq(d.part.neighbor(UP), &t.c);
	test::eq(d.part.neighbor(LEFT), &t.a);
}

fn void the_room_of_a_closed_pane_goes_to_its_neighbor()
{
	Three t;
	t.init();
	defer t.root.free();
	// The other half is divided itself.
	test::eq(t.a.part.remove(), &t.b);
	t.root.arrange({ 0, 0, 100, 101 }, &rules);
	test::eq(check(t.root), 2);
	test::eq(t.root.stacked, true);
	test::eq(t.b.part.area.width, 100);
	test::eq(t.c.part.remove(), &t.b);
	test::eq(t.root.pane, &t.b);
	test::eq(t.b.part, t.root);
}

fn void lines_stop_where_a_pane_would_be_too_small()
{
	Three t;
	t.init();
	defer t.root.free();
	t.root.move_line(0, &rules);
	t.root.arrange({ 0, 30, 401, 201 }, &rules);
	test::eq(t.a.part.area.width, 50);
	t.root.move_line(5000, &rules);
	t.root.arrange({ 0, 30, 401, 201 }, &rules);
	test::eq(t.b.part.area.width, 50);
	t.root.move_line(130, &rules);
	t.root.arrange({ 0, 30, 401, 201 }, &rules);
	test::eq(t.root.line().x, 130);
	test::eq(t.b.part.line_around(false), t.root);
	test::eq(t.b.part.line_around(true), t.b.part.parent);
	test::eq(t.a.part.line_around(true), null);
	// The share is kept in a window that is too small for a while.
	t.root.arrange({ 0, 0, 40, 10 }, &rules);
	test::eq(check(t.root), 3);
	t.root.move_line(20, &rules);
	t.root.arrange({ 0, 30, 401, 201 }, &rules);
	test::eq(t.root.line().x, 130);
	// Not even the line has room.
	t.root.arrange({ 0, 0, 0, 0 }, &rules);
	assert(t.b.part.area.width == 0 && t.c.part.area.height == 0);
}

fn void steps_of_a_line_add_up_without_a_frame()
{
	Three t;
	t.init();
	defer t.root.free();
	int start = t.root.line().x;
	for (int i = 1; i <= 5; i++)
	{
		step(t.root, 10);
		test::eq(t.root.line().x, start + 10 * i);
	}
	for (int i = 0; i < 5; i++) step(t.root, -10);
	test::eq(t.root.line().x, start);
	// Panes inside of the halves follow.
	Part* inner = t.b.part.parent;
	int top = inner.line().y;
	for (int i = 0; i < 2; i++) step(inner, 7);
	test::eq(inner.line().y, top + 14);
}

fn void balanced_panes_have_the_same_size()
{
	Three t;
	Pane d;
	t.root = app::new_part(&t.a);
	defer t.root.free();
	t.a.part.divide(&t.b, false);
	t.b.part.divide(&t.c, false);
	t.c.part.divide(&d, true);
	t.root.balance();
	t.root.arrange({ 0, 0, 302, 101 }, &rules);
	foreach (pane : (Pane*[4]) { &t.a, &t.b, &t.c, &d }) test::eq(pane.part.area.width, 100);
	test::eq(d.part.area.height, 50);
}

fn void any_order_of_changes_keeps_the_tree_whole()
{
	Lcg128Random generator;
	random::seed(&generator, 7);
	Pane[] panes = mem::new_array(Pane, 24);
	defer mem::free(panes);
	Part* root = app::new_part(&panes[0]);
	defer root.free();
	int count = 1;
	for (int step = 0; step < 4000; step++)
	{
		Pane* pane = &panes[random::next(&generator, (uint)panes.len)];
		if (pane.part)
		{
			if (count > 1 && random::next(&generator, 2))
			{
				Pane* next = pane.part.remove();
				pane.part = null;
				assert(next != pane && next.part.pane == next);
				count--;
			}
		}
		else
		{
			Pane* other = root.pane_at((double)random::next(&generator, 900), (double)random::next(&generator, 700));
			other.part.divide(pane, random::next(&generator, 2) == 1);
			count++;
		}
		if (random::next(&generator, 4) == 0) root.balance();
		root.arrange({ 3, 40, (int)random::next(&generator, 1200) + 30, (int)random::next(&generator, 900) + 30 }, &rules);
		test::eq(check(root), count);
		foreach (&each : panes)
		{
			if (!each.part) continue;
			foreach (direction : Direction::values)
			{
				Pane* neighbor = each.part.neighbor(direction);
				if (!neighbor) continue;
				assert(neighbor != each);
				Rect from = each.part.area;
				Rect to = neighbor.part.area;
				switch (direction)
				{
					case LEFT:  test::eq(to.x + to.width + rules.line, from.x);
					case RIGHT: test::eq(from.x + from.width + rules.line, to.x);
					case UP:    test::eq(to.y + to.height + rules.line, from.y);
					case DOWN:  test::eq(from.y + from.height + rules.line, to.y);
				}
			}
		}
	}
}
