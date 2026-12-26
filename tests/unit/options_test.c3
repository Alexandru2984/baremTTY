module bt::tests::options @test;
import std::core::test;
import bt::app, bt::config, bt::gfx;

fn void defaults_and_all_options()
{
	String message;
	Options none = app::parse_options({}, &message)!!;
	test::eq(none.frame_test, 0);

	Options all = app::parse_options({ "--renderer=software", "--font=/a=b.ttf", "--diagnostics", "--frame-test=12" }, &message)!!;
	Problems problems;
	problems.text.init(tmem);
	all.no_config = true;
	all.load_config(&problems);
	test::eq(all.config.diagnostics, true);
	test::eq(all.config.force_cpu_path, false);
	test::eq(all.font_path, "/a=b.ttf");
	test::eq(all.frame_test, 12);

	Options terminal = app::parse_options({ "--demo", "-e", "less", "--help" }, &message)!!;
	test::eq(terminal.demo, true);
	test::eq(terminal.help, false); // belongs to the command
	test::eq(terminal.command.len, 2L);
	test::eq(terminal.command[1], "--help");

	Options forced = app::parse_options({ "--cpu-path=sse2", "--no-config" }, &message)!!;
	forced.load_config(&problems);
	test::eq(forced.config.force_cpu_path, true);
	test::eq(forced.config.cpu_path, CpuPath.SSE2);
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
