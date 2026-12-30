<* Setup shared by the terminal and the demonstration. *>
module bt::app;
import std::core::log;
import bt::config, bt::cpu, bt::gfx, bt::text, bt::demo;

const String VERSION = "0.7.0-dev";

<* Runs the application and returns its exit status. *>
fn int? run(Options* options, Problems* problems)
{
	Config* config = &options.config;
	uint features = cpu::detect();
	CpuPath path = config.force_cpu_path ? config.cpu_path : gfx::best_path(features);
	KernelSet? kernels = gfx::kernels_for(path, features);
	if (catch err = kernels)
	{
		log::error("this machine cannot run the %s kernels", path.label);
		return err~;
	}
	log::debug("cpu: avx=%s avx2=%s ymm_state=%s, using the %s kernels", features & cpu::FEATURE_AVX != 0,
		features & cpu::FEATURE_AVX2 != 0, features & cpu::FEATURE_YMM_STATE != 0, kernels.name);

	defer text::shut_down();
	if (options.demo || options.frame_test)
	{
		demo::run(options, kernels)!;
		return 0;
	}
	return run_terminal(options, kernels, problems);
}

<*
 The font file named on the command line, or an installed font.
 @param family : "Fontconfig decides if this family is not installed"
*>
fn FontFile? choose_font(String path, String family = "monospace", FontStyle style = REGULAR)
{
	if (path.len) return { path.zstr_tcopy(), 0 };
	if (try named = text::find_font(tmem, family, style)) return named;
	FontFile? found = text::find_monospace(tmem, style);
	if (catch err = found)
	{
		log::error("Fontconfig found no monospace font; name one with --font=PATH");
		return err~;
	}
	return found;
}
