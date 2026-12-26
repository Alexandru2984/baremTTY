module bt::tests::demo @test;
import std::core::test;
import bt::app, bt::demo, bt::gfx, bt::input, bt::platform;

fn void edges_resize_and_the_inside_does_not()
{
	test::eq(app::resize_edge_at(0, 0, 100, 80)!!, ResizeEdge.TOP_LEFT);
	test::eq(app::resize_edge_at(99, 0, 100, 80)!!, ResizeEdge.TOP_RIGHT);
	test::eq(app::resize_edge_at(0, 79, 100, 80)!!, ResizeEdge.BOTTOM_LEFT);
	test::eq(app::resize_edge_at(99, 79, 100, 80)!!, ResizeEdge.BOTTOM_RIGHT);
	test::eq(app::resize_edge_at(50, 3, 100, 80)!!, ResizeEdge.TOP);
	test::eq(app::resize_edge_at(3, 40, 100, 80)!!, ResizeEdge.LEFT);
	test::@error(app::resize_edge_at(50, 40, 100, 80), app::NOTHING_HIT);
}

fn void swatches_are_hit_exactly()
{
	test::eq(demo::swatch_at(24, 272)!!, 0);
	test::eq(demo::swatch_at(55.9, 303.9)!!, 0);
	test::@error(demo::swatch_at(56, 280), app::NOTHING_HIT);
	test::eq(demo::swatch_at(64, 280)!!, 1);
	test::@error(demo::swatch_at(24, 271), app::NOTHING_HIT);
	test::@error(demo::swatch_at(24, 304), app::NOTHING_HIT);
	test::@error(demo::swatch_at(5000, 280), app::NOTHING_HIT);
}

fn void text_panel_always_has_room()
{
	Rect wide = demo::text_panel(960, 600);
	test::eq(wide.x, 520);
	test::eq(wide.x + wide.width, 936);
	test::eq(wide.y + wide.height, 576);
	Rect narrow = demo::text_panel(520, 400);
	test::eq(narrow.x, 24);
	test::eq(narrow.height, 120);
	for (int width = 1; width < 1000; width += 37)
	{
		for (int height = 1; height < 700; height += 41)
		{
			Rect panel = demo::text_panel(width, height);
			Rect bar = demo::scroll_bar(panel);
			assert(panel.width > 0 && panel.height > 0 && bar.height > 0);
		}
	}
}

fn void paste_shortcuts()
{
	KeyEvent event = { .keysym = 'v', .modifiers = { .ctrl = true } };
	test::eq(demo::is_paste(&event), true);
	event = { .keysym = 'V', .modifiers = { .ctrl = true, .shift = true } };
	test::eq(demo::is_paste(&event), true);
	event = { .keysym = input::KEY_INSERT, .modifiers = { .shift = true } };
	test::eq(demo::is_paste(&event), true);
	event = { .keysym = 'v' };
	test::eq(demo::is_paste(&event), false);
	event = { .keysym = input::KEY_INSERT };
	test::eq(demo::is_paste(&event), false);
}
