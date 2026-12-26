<* Setup shared by the terminal and the demonstration. *>
module bt::app;
import std::core::log;
import bt::cpu, bt::gfx, bt::text, bt::demo;

const String VERSION = "0.2.0";

fn void? run(Options options)
{
	uint features = cpu::detect();
	CpuPath path = options.force_cpu_path ? options.cpu_path : gfx::best_path(features);
	KernelSet? kernels = gfx::kernels_for(path, features);
	if (catch err = kernels)
	{
		log::error("this machine cannot run the %s kernels", path.label);
		return err~;
	}
	log::debug("cpu: avx=%s avx2=%s ymm_state=%s, using the %s kernels", features & cpu::FEATURE_AVX != 0,
		features & cpu::FEATURE_AVX2 != 0, features & cpu::FEATURE_YMM_STATE != 0, kernels.name);

	defer text::shut_down();
	if (options.demo || options.frame_test) return demo::run(options, kernels);
	return run_terminal(options, kernels);
}

<* The font named on the command line, or the monospace font of the system in this style. *>
fn FontFile? choose_font(String path, FontStyle style = REGULAR)
{
	if (path.len) return { path.zstr_tcopy(), 0 };
	FontFile? found = text::find_monospace(tmem, style);
	if (catch err = found)
	{
		log::error("Fontconfig found no monospace font; name one with --font=PATH");
		return err~;
	}
	return found;
}
