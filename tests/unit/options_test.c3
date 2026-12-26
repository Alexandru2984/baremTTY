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
	Options terminal = app::parse_options({ "--font-size=20", "--demo", "-e", "less", "--help" }, &message)!!;
	test::eq(terminal.font_size, 20);
	test::eq(terminal.demo, true);
	test::eq(terminal.help, false); // belongs to the command
	test::eq(terminal.command.len, 2L);
	test::eq(terminal.command[1], "--help");
	test::eq(none.font_size, app::DEFAULT_FONT_SIZE);

	Options forced = app::parse_options({ "--cpu-path=sse2" }, &message)!!;
	test::eq(forced.force_cpu_path, true);
	test::eq(forced.cpu_path, CpuPath.SSE2);
}

fn void invalid_arguments_are_explained()
{
	String[*] bad = { "--renderer=opengl", "--renderer", "--renderer=", "--cpu-path", "--cpu-path=", "--cpu-path=mmx", "--font", "--font=", "--diagnostics=1",
	                  "--frame-test=0", "--frame-test=-3", "--frame-test=x", "--frame-test", "--nope", "file",
	                  "-e", "--font-size", "--font-size=5", "--font-size=73", "--font-size=x", "--demo=1" };
	foreach (arg : bad)
	{
		String message;
		test::@error(app::parse_options({ arg }, &message), app::INVALID_ARGUMENTS);
		assert(message.len > 0, "no message for %s", arg);
	}
}
