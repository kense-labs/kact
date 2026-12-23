// Compatibility shim: KAct now embeds a single unified @kense/ui Zeron Workbench
// (`web_build_console`) serving Dev Workspace (`kact up`), Build Console (`kact ui`),
// and DiffCode (`kact diff`) without duplicating React/Tailwind bundles.
namespace web_dashboard;

import std;
import .web_build_console;

fn render_html(out: u8[>..]&) {
    web_build_console::render_html(out);
}
