"""Byte-compare complete JS-only output sets from addon and CLI targets."""

def _js_files(target, expected):
    files = target[DefaultInfo].files.to_list()
    prefix = (target.label.package + "/" if target.label.package else "") + target.label.name + "/"
    by_name = {f.short_path[len(prefix):]: f for f in files if f.short_path.startswith(prefix)}
    if len(files) != len(expected) or sorted(by_name) != expected:
        fail("expected exactly the declared JS-only outputs for %s: %s" % (target.label, expected))
    return by_name

def _addon_js_parity_impl(ctx):
    names = sorted(ctx.attr.expected_js)
    if not names or len(names) != len({name: True for name in names}) or any([not name.endswith(".js") for name in names]):
        fail("expected_js must list unique JavaScript output names")
    addon = _js_files(ctx.attr.addon, names)
    reference = _js_files(ctx.attr.reference, names)
    stamp = ctx.actions.declare_file(ctx.label.name + ".ok")
    inputs = []
    arguments = []
    for name in names:
        inputs.extend([addon[name], reference[name]])
        arguments.extend([addon[name].path, reference[name].path])
    arguments.append(stamp.path)
    ctx.actions.run_shell(
        inputs = inputs,
        outputs = [stamp],
        arguments = arguments,
        command = 'set -eu; while test "$#" -gt 1; do cmp "$1" "$2"; shift 2; done; printf "ok\\n" > "$1"',
    )
    return [DefaultInfo(files = depset([stamp]))]

addon_js_parity = rule(
    implementation = _addon_js_parity_impl,
    attrs = {
        "addon": attr.label(mandatory = True),
        "reference": attr.label(mandatory = True),
        "expected_js": attr.string_list(mandatory = True),
    },
)
