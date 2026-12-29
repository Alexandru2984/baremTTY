<* Where the tabs and buttons of the title bar are. *>
module bt::tests::tabs @private;
import bt::config, bt::app @public, bt::platform;

fn void init(View* view, int width, bool decorated, int tabs)
{
	Config config = config::defaults();
	config.font_size = 16;
	Problems problems;
	view.load_fonts("tests/data/fonts/grid.ttf", &config, &problems)!!;
	view.show_tabs(tabs);
	FrameInfo info = { .scale = platform::whole_scale(1), .decorated = decorated, .width = width, .height = 400 };
	view.layout(&info)!!;
}

module bt::tests::tabs @test;
import std::core::test;
import bt::app @public, bt::platform;

fn void a_single_tab_has_the_whole_bar()
{
	View view;
	init(&view, 800, false, 1);
	defer view.free();
	test::eq(view.title_height, 34);
	assert(app::title_place_at(&view, 10, 10) == (TitlePlace) { .button = NEW_TAB });
	assert(app::title_place_at(&view, 300, 10) == (TitlePlace) {});
	assert(app::title_place_at(&view, 690, 10) == (TitlePlace) { .button = MINIMIZE });
	assert(app::title_place_at(&view, 790, 10) == (TitlePlace) { .button = CLOSE });
	assert(app::title_place_at(&view, 790, 40) == (TitlePlace) {});
}

fn void several_tabs_need_a_bar_everywhere()
{
	View view;
	init(&view, 800, true, 1);
	defer view.free();
	int rows = view.whole.rows;
	test::eq(view.title_height, 0);
	assert(app::title_place_at(&view, 10, 10) == (TitlePlace) {});
	test::eq(view.show_tabs(2), true);
	test::eq(view.title_height, 34);
	test::eq(view.whole.rows, rows - 3);
	test::eq(view.show_tabs(3), false);
	// The window has its buttons in the title bar of the compositor.
	assert(app::title_place_at(&view, 790, 10) == (TitlePlace) {});
	test::eq(view.show_tabs(1), true);
	test::eq(view.whole.rows, rows);
}

fn void tabs_become_narrower()
{
	View view;
	init(&view, 1000, false, 2);
	defer view.free();
	assert(app::title_place_at(&view, 0, 0) == (TitlePlace) { .tab = 1 });
	assert(app::title_place_at(&view, 200, 0) == (TitlePlace) { .tab = 1, .cross = true });
	assert(app::title_place_at(&view, 220, 0) == (TitlePlace) { .tab = 2 });
	assert(app::title_place_at(&view, 445, 0) == (TitlePlace) { .button = NEW_TAB });
	// 800 pixels for all of them, too few for crosses.
	view.show_tabs(app::MAX_TABS);
	for (int i = 0; i < app::MAX_TABS; i++) assert(app::title_place_at(&view, (double)(i * 25 + 24), 0) == (TitlePlace) { .tab = i + 1 });
	assert(app::title_place_at(&view, 801, 0) == (TitlePlace) { .button = NEW_TAB });
	assert(app::title_place_at(&view, 850, 0) == (TitlePlace) {});
	// A tiny window must not end in a division or an endless loop.
	FrameInfo info = { .scale = platform::whole_scale(1), .width = 50, .height = 20 };
	view.layout(&info)!!;
	app::title_place_at(&view, 10, 10);
}
