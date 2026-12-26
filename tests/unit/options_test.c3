module bt::tests::options @test;
import std::core::test;
import bt::app, bt::gfx;

fn void defaults_and_all_options()
{
	String message;
	Options none = app::parse_options({}, &message)!!;
	test::eq(none.diagnostics, false);
	test::eq(none.frame_test, 0);

	Options all = app::parse_options({ "--renderer=software", "--font=/a=b.ttf", "--diagnostics", "--frame-test=12" }, &message)!!;
	test::eq(all.diagnostics, true);
	test::eq(all.font_path, "/a=b.ttf");
	test::eq(all.frame_test, 12);

	test::eq(app::parse_options({ "--cpu-path=auto" }, &message)!!.force_cpu_path, false);
	Options forced = app::parse_options({ "--cpu-path=sse2" }, &message)!!;
	test::eq(forced.force_cpu_path, true);
	test::eq(forced.cpu_path, CpuPath.SSE2);
}

fn void invalid_arguments_are_explained()
{
	String[*] bad = { "--renderer=opengl", "--renderer", "--renderer=", "--cpu-path", "--cpu-path=", "--cpu-path=mmx", "--font", "--font=", "--diagnostics=1",
	                  "--frame-test=0", "--frame-test=-3", "--frame-test=x", "--frame-test", "--nope", "file" };
	foreach (arg : bad)
	{
		String message;
		test::@error(app::parse_options({ arg }, &message), app::INVALID_ARGUMENTS);
		assert(message.len > 0, "no message for %s", arg);
	}
}
