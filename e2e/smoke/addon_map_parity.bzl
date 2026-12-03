"""Compare the addon JS/map pair with the released SWC CLI."""

def _pairs(target):
    files = target[DefaultInfo].files.to_list()
    prefix = (target.label.package + "/" if target.label.package else "") + target.label.name + "/"
    by_name = {f.short_path[len(prefix):]: f for f in files if f.short_path.startswith(prefix)}
    if not files or len(files) != len(by_name):
        fail("expected unique SWC output basenames")
    js_names = sorted([name for name in by_name if name.endswith(".js")])
    if len(js_names) * 2 != len(files) or any([name + ".map" not in by_name for name in js_names]):
        fail("expected adjacent JS/map output pairs")
    return by_name, js_names

def _addon_map_parity_impl(ctx):
    addon, names = _pairs(ctx.attr.addon)
    reference, reference_names = _pairs(ctx.attr.reference)
    if names != reference_names:
        fail("SWC addon and CLI output pairs do not match")
    stamp = ctx.actions.declare_file(ctx.label.name + ".ok")
    inputs = []
    arguments = []
    for name in names:
        for suffix in ["", ".map"]:
            worker_file = addon[name + suffix]
            cli_file = reference[name + suffix]
            inputs.extend([worker_file, cli_file])
            arguments.extend([worker_file.path, cli_file.path])
    arguments.append(stamp.path)
    ctx.actions.run_shell(
        inputs = inputs,
        outputs = [stamp],
        arguments = arguments,
        command = 'set -eu; while test "$#" -gt 1; do cmp "$1" "$2"; shift 2; done; printf "ok\\n" > "$1"',
    )
    return [DefaultInfo(files = depset([stamp]))]

addon_map_parity = rule(
    implementation = _addon_map_parity_impl,
    attrs = {
        "addon": attr.label(mandatory = True),
        "reference": attr.label(mandatory = True),
    },
)
