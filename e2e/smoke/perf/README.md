# Public SWC addon worker replay fixture

This manual macOS fixture has 103 checked-in, synthetic, package-local
TypeScript sources. The `cli` and `worker` rules use the same `.swcrc` and
released `@swc/core@1.11.16` from the smoke workspace's pinned npm lockfile,
with JS-only outputs under separate directories. The worker uses the same
`addon_runtime` tool as the existing smoke tests. The two targets are not part
of the default CI suite.
The replay forces Bzlmod and disables WORKSPACE mode so the SWC CLI also uses
the lockfile-derived 1.11.16 toolchain instead of the WORKSPACE default.
It explicitly disables cloned inputs for the CLI baseline, so that arm uses
the symlink-based Darwin sandbox even if an inherited option changes.
An analysis-only `aquery` with those settings finds 103 `SWCCompile` actions
and 103 `SWCWorkerCompile` actions; both targets analyze without running actions.

Run `bash perf/replay.sh /abs/bazel /abs/new-results` from the `e2e/smoke`
workspace, or call the script with `bash` from any directory. It refuses an
existing results directory or less than 50% free memory or 512 MiB free swap.
macOS can retain swap allocation after pressure subsides. It primes both targets,
alternates four warm CLI/worker orders on one Bazel server, moves prior outputs into the results directory
to force all 103 compiler actions per arm, and uses execution-info `no-cache`
to prevent cached restoration. The execution-info modifiers are identical
for both arms and every round; source files are unchanged.
Every run records a Bazel profile and log; the script requires exactly 103
compiler processes (allowing one Bazel-internal action), zero warm target
configuration, the same worker profile labels, and all 103
JS output bytes against the other arm, the previous output, and the prime.
Only after these checks does it report the four-round median for each arm; the
replay fails unless the warm worker median beats the symlinked CLI by at least
10%, leaving margin for small timing fluctuations.
It preserves rather than discards moved output bytes. An initial preflight
refused with 943 MiB of free swap; an intermediate preflight also refused at
58% free memory under an earlier, unnecessarily strict 60% cutoff. Keep these
incomplete attempts separate from any four-pair result.

On 2026-12-03, a fresh replay with the explicit symlink CLI baseline completed
four balanced warm pairs using the Bazel binary with SHA-256
`50b96ad0bcaeee1a60a75c2c9ce01a426c314684b9d9c3d884793a3a61987af4`.
The CLI rounds took 2.489, 2.472, 2.469, and 2.446 s; the worker rounds took
1.205, 1.171, 1.185, and 1.145 s. Their medians were 2.4705 and 1.1780 s,
respectively: a 52.32% reduction for the clone-private worker. All 103 JS
output bytes matched every round. Each warm run had zero loaded packages and
configured targets, 103 compiler actions plus one Bazel-internal action, and
the worker traces showed 103 requests across worker IDs #1 and #2. The saved
logs/profiles are in `/private/tmp/swc-public-warm-pairs-20261203-d` on the
measurement host, not in this source tree. The fixture is separately checked
out and must be published before external reviewers can reproduce the result.
Review the profiles before making a timing claim. A shared output base is a
different experimental design from
the previously reported private-workspace replay's separate output bases;
results must be reported independently, not substituted for that replay.

These synthetic sources are tiny, so this measures per-action overhead more
than representative transpilation throughput. This tests an opt-in SWC
transpiler route, not TypeScript type checking,
esbuild, OXC, default Sass, or generic worker confinement. Existing
`swc_worker_tool` smoke tests cover output layout and the isolated native
integration tests cover host-secret denial and declared inline publication.
