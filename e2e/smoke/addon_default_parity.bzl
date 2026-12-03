"""Check default-layout map spelling against released SWC's map contents."""

def _addon_default_parity_impl(ctx):
    stamp = ctx.actions.declare_file(ctx.label.name + ".ok")
    files = [ctx.file.worker_js, ctx.file.reference_js, ctx.file.worker_map, ctx.file.reference_map]
    ctx.actions.run_shell(
        inputs = files,
        outputs = [stamp],
        arguments = [f.path for f in files] + [stamp.path],
        command = '''set -eu
cmp "$1" "$2"
case "$(/usr/bin/sed -n 's/.*"sources":\\["\\([^"]*\\)"\\].*/\\1/p' "$3")" in
  default_worker.ts) ;;
  *) echo "default worker map does not name the expected source basename" >&2; exit 1 ;;
esac
case "$(/usr/bin/sed -n 's/.*"sources":\\["\\([^"]*\\)"\\].*/\\1/p' "$4")" in
  ../../stock_sources/default_worker.ts) ;;
  *) echo "CLI map does not name its expected source path" >&2; exit 1 ;;
esac
worker_map=$(/usr/bin/sed -E 's/"sources":\\[[^]]*\\]/"sources":["NORMALIZED"]/' "$3")
reference_map=$(/usr/bin/sed -E 's/"sources":\\[[^]]*\\]/"sources":["NORMALIZED"]/' "$4")
test "$worker_map" = "$reference_map"
printf 'ok\\n' > "$5"
''',
    )
    return [DefaultInfo(files = depset([stamp]))]

addon_default_parity = rule(
    implementation = _addon_default_parity_impl,
    attrs = {
        "worker_js": attr.label(mandatory = True, allow_single_file = True),
        "reference_js": attr.label(mandatory = True, allow_single_file = True),
        "worker_map": attr.label(mandatory = True, allow_single_file = True),
        "reference_map": attr.label(mandatory = True, allow_single_file = True),
    },
)
