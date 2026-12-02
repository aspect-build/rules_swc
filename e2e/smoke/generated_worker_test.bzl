"""Compare generated-source worker JS and maps with per-file CLI output."""

def _check_generated_worker_impl(ctx):
    worker_js = ctx.files.worker_js
    worker_maps = ctx.files.worker_maps
    reference_js = ctx.files.reference_js
    reference_maps = ctx.files.reference_maps
    if len(worker_js) != 2 or len(worker_maps) != 2 or len(reference_js) != 2 or len(reference_maps) != 2:
        fail("generated worker smoke test expects two JS/map pairs")
    stamp = ctx.actions.declare_file(ctx.label.name + ".txt")
    args = ctx.actions.args()
    for files in [worker_js, worker_maps, reference_js, reference_maps]:
        args.add_all(files)
    args.add(stamp)
    ctx.actions.run_shell(
        inputs = worker_js + worker_maps + reference_js + reference_maps,
        outputs = [stamp],
        arguments = [args],
        mnemonic = "CheckGeneratedWorker",
        command = """set -eu
diff -u "$1" "$5"
diff -u "$2" "$6"
/usr/bin/jq -e '.sources == ["../generated_worker/one.ts"]' "$3" >/dev/null
/usr/bin/jq -e '.sources == ["../generated_worker/two.tsx"]' "$4" >/dev/null
diff -u "$3" "$7"
diff -u "$4" "$8"
printf 'verified generated worker JS and source maps\\n' > "$9"
""",
    )
    return [DefaultInfo(files = depset([stamp]))]

check_generated_worker = rule(
    implementation = _check_generated_worker_impl,
    attrs = {
        "worker_js": attr.label_list(allow_files = True, mandatory = True),
        "worker_maps": attr.label_list(allow_files = True, mandatory = True),
        "reference_js": attr.label_list(allow_files = True, mandatory = True),
        "reference_maps": attr.label_list(allow_files = True, mandatory = True),
    },
)
