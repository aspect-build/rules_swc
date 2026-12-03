# Bazel rules for swc

> [!NOTE]
> This repository uses the [Aspect CLI](https://github.com/aspect-build/aspect-cli) for CI and local development.
> See the [docs](https://docs.aspect.build/cli/overview) and [install instructions](https://docs.aspect.build/cli/install) to get started.

SWC (<https://swc.rs/>) is a fast JavaScript compiler, written in Rust.
It performs the same work as Babel among other things, but is 20x faster.

Many companies are successfully building with rules_swc. If you're getting value from the project, please let us know! Just comment on our [Adoption Discussion](https://github.com/aspect-build/rules_js/discussions/1000).

SWC is a natural fit with Bazel.
Bazel does best when it orchestrates the work of many short-lived compiler processes.
NodeJS is not a good runtime for such tools, because it is an interpreter, and is only fast after the code has been running for a while and is Just-In-Time optimized.
SWC is fast from the beginning since it is compiled to optimized machine code.
This makes it a better choice for most developer workflows than tools like `tsc` or `babel`.

At the same, Bazel is a good fit for SWC too. Instead of waiting for swc plugins,
can already use whatever tools you like, for example you could choose any bundler, such as esbuild.
Bazel's agnostic unix-pipeline-style composition of tools allows you to mix-and-match the best parts of
the JS ecosystem, regardless what language they run on.
With Bazel, you won't need to figure out SWC's plugin infrastructure.
You can have SWC do what it's good at, and not even have it involved with the rest.

_Need help?_ This ruleset has support provided by https://aspect.build/services.

## Features

These rules provide a hermetic toolchain that runs the SWC cli, so it doesn't matter what is
already installed on a developer's machine, they're guaranteed to get the same result.
It caches all the tools using Bazel's downloader.
This means that even when Bazel determines that a repository is invalidated and re-runs the setup
(due to running `bazel sync --configure` for example, or after a `bazel clean --expunge`)
nothing is fetched from the network. Also the downloader can be configured to use corporate policy
like fetching exclusively through Artifactory.

We use a [Bazel toolchain](https://docs.bazel.build/versions/main/toolchains.html) to expose
the SWC compiler to the Bazel actions that run it.
This allows a user to register their own toolchain, for example to build SWC Rust code from source.
By default, we download pre-built binaries from https://github.com/swc-project/swc/releases.
This means we do not run `npm install` or `yarn`.

## Installation

Follow instructions from the release you wish to use:
<https://github.com/aspect-build/rules_swc/releases>.

## Usage

### From a BUILD file

The simplest usage is with the [swc rule](/docs/swc.md), used to compile TypeScript code to JavaScript in a tight developer loop. Each `.ts` or `.tsx` file is compiled to `bazel-bin/[.../file].js` and available to downstream
tools such as bundlers, which are in their own Bazel rules.

See the example in /examples/simple.

### Experimental macOS addon worker

On a Bazel build with clone-private worker support, `swc` can opt into a
worker backed by a released `@swc/core` npm package. A shared
`swc_worker_tool` target stages a declared, physical Node/SWC tool closure and
returns each JS file inline, with its adjacent source map when requested.
No mount, daemon, or host configuration is required. Existing `swc` targets
are unchanged.

```starlark
load("@aspect_rules_swc//swc:defs.bzl", "swc")
load("@aspect_rules_swc//swc:worker.bzl", "swc_worker_tool")

swc_worker_tool(name = "swc_runtime", swc_core = ":node_modules/@swc/core")
swc(
    name = "compile",
    srcs = ["src/file.ts"],
    swcrc = ":config.swcrc",
    source_maps = "true",
    root_dir = "src",
    out_dir = "dist",
    experimental_worker_tool = ":swc_runtime",
)
```

Enable Bazel's `--experimental_darwin_sandbox_clone_private_workers` flag and
use the worker strategy for `SWCWorkerCompile`. The tool target can be shared
across opted-in targets, but worker processes are target-specific. This mode
currently accepts package-local `.ts`/`.tsx` source files, per-file JS/map
or JS-only outputs (the default), a regular `.swcrc`, and optional safe
`out_dir` and `root_dir` (including `root_dir = "."`). Rooted sources must
reside under that directory. Request flags are declared outside the JS output
tree. Unsupported configurations fail closed; plugins, declaration
emission, arbitrary output trees, and automatic import resolution are not
supported. A marker does not make unrelated Node actions safe.

The manual smoke workspace pins released `@swc/core@1.11.16`; its two-source
named-layout targets check byte parity for both JS-only and JS/map outputs.
The JS-only smoke checks that exactly two JS outputs are declared; a local
profile observed one worker ID for its two actions. This is not a throughput
benchmark. A separate local
103-source, 103-map replay used released `@swc/core@1.15.47`, this draft
ruleset, and Bazel PR #32909 at `adea137fafd`. With two jobs, the median
warm whole-Bazel elapsed time was 1.131 s for the worker versus 2.555 s for
the symlink-sandboxed CLI, with byte-identical JS/map outputs across three
alternating, equal-work rounds. This opt-in is not yet in a released ruleset;
two fresh-output-base cold pairs took 16.103/13.960 s for the CLI and
14.063/14.239 s for the worker in opposite orders, with no reliable cold
winner. Neither replay establishes a speedup for TypeScript checking,
esbuild, OXC, or generic sandbox reuse.

### In a macro

Often the repetition of hand-writing BUILD files needs to be overcome with a Bazel macro.
This composes a few rules together into a common pattern which is shared in your repo.

See the example in [`examples/macro`](examples/macro).

### In a custom rule

The most advanced usage is to write your own rule that uses the swc toolchain.

This is a good choice if you need to integrate with other Bazel rules via
[Providers](https://docs.bazel.build/versions/main/skylark/rules.html#providers)

You'll basically follow the example of /swc/private/swc.bzl in this repo, by using
the `ctx.actions.run` Starlark API.

- Use `ctx.toolchains["@aspect_rules_swc//swc:toolchain_type"].swcinfo.swc_binary` to locate the binary tool to execute
- To pass the relevant files to the action, `inputs` should include
  `ctx.toolchains["@aspect_rules_swc//swc:toolchain_type"].swcinfo.tool_files`

You can load helper functions from the private API like our implementation does,
but note that this may have breaking changes between major releases.

Alternatively you can write a rule from scratch, using the toolchains and
SWC cli provided in aspect_rules_swc.

### Synchronizing settings with tsconfig.json

See [`tsconfig.md`](docs/tsconfig.md)
