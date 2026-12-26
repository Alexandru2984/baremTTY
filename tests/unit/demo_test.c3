module bt::tests::demo @test;
import std::core::test;
import bt::app, bt::platform;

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
	test::eq(app::swatch_at(24, 272)!!, 0);
	test::eq(app::swatch_at(55.9, 303.9)!!, 0);
	test::@error(app::swatch_at(56, 280), app::NOTHING_HIT);
	test::eq(app::swatch_at(64, 280)!!, 1);
	test::@error(app::swatch_at(24, 271), app::NOTHING_HIT);
	test::@error(app::swatch_at(24, 304), app::NOTHING_HIT);
	test::@error(app::swatch_at(5000, 280), app::NOTHING_HIT);
}

fn void typed_text_grows_and_is_erased_by_code_point()
{
	Demo demo;
	defer demo.free();
	test::eq(demo.append_typed("a"), true);
	test::eq(demo.append_typed("ż"), true);
	test::eq(demo.append_typed("\r"), false);
	test::eq(demo.append_typed("\x7f"), false);
	test::eq(demo.append_typed(""), false);
	test::eq(demo.typed(), "aż");
	demo.erase_typed();
	test::eq(demo.typed(), "a");
	demo.erase_typed();
	demo.erase_typed();
	test::eq(demo.typed(), "");

	for (int i = 0; i < 5000; i++) demo.append_typed("€");
	test::eq(demo.typed().len, 15000L);
	demo.erase_typed();
	test::eq(demo.typed().len, 14997L);
}
