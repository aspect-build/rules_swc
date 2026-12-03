"use strict";

const fs = require("node:fs");
const path = require("node:path");

const startup = process.argv.slice(2);
// Ordinary Bazel workers append the protocol flag; the private bootstrap pins it first.
if (startup[0] === "--imports" && startup.at(-1) === "--persistent_worker") {
  startup.pop();
  startup.unshift("--persistent_worker");
}
if (!process.execArgv.includes("--preserve-symlinks-main") ||
    startup.length !== 6 || startup[0] !== "--persistent_worker" ||
    startup[1] !== "--imports" || !startup[2].startsWith("--cohort=") ||
    !startup[3].startsWith("--manifest=") || startup[4] !== "--inline-output" ||
    !startup[5].startsWith("--private-input-root=")) {
  throw new Error("clone-private worker startup contract required");
}
const cohort = startup[2].slice(9);
const pinnedManifest = startup[3].slice(11);
const inputRoot = startup[5].slice("--private-input-root=".length);
if (!path.isAbsolute(inputRoot) || path.basename(inputRoot) !== "inputs" ||
    fs.realpathSync(inputRoot) !== inputRoot) throw new Error("private input root must be physical");
const privateMode = true;
let swc;

function inputPath(relative) {
  if (!relative || path.isAbsolute(relative) || path.normalize(relative) !== relative ||
      relative.split(path.sep).some((part) => part === "." || part === "..")) {
    throw new Error("invalid private input path");
  }
  return privateMode ? path.join(inputRoot, relative) : relative;
}

function mapInputPath(relative) {
  if (!relative || relative.length > 2039 || relative.startsWith("-") ||
      relative.includes("..") || /[@\\\r\n\0]/.test(relative)) {
    throw new Error("unsafe SWC addon map input");
  }
  const physical = inputPath(relative);
  if (fs.realpathSync(physical) !== physical || !fs.statSync(physical).isFile()) {
    throw new Error("SWC addon map input must be a physical file");
  }
  return physical;
}

function readVarint(bytes, start) {
  let value = 0;
  let factor = 1;
  for (let i = start; i < bytes.length && i < start + 10; ++i) {
    const byte = bytes[i];
    value += (byte & 127) * factor;
    if (!Number.isSafeInteger(value)) throw new Error("invalid varint");
    if (!(byte & 128)) return [value, i + 1];
    factor *= 128;
  }
  return null;
}

function request(bytes) {
  const result = { args: [], id: 0, cancel: false };
  for (let i = 0; i < bytes.length;) {
    const tag = readVarint(bytes, i);
    if (!tag) throw new Error("truncated request tag");
    const [key, next] = tag;
    const field = Math.floor(key / 8);
    const wire = key % 8;
    i = next;
    if (!field) throw new Error("invalid request field");
    if (wire === 0) {
      const value = readVarint(bytes, i);
      if (!value) throw new Error("truncated request integer");
      if (field === 3) result.id = value[0];
      if (field === 4) result.cancel = !!value[0];
      i = value[1];
    } else if (wire === 2) {
      const length = readVarint(bytes, i);
      if (!length || length[0] > bytes.length - length[1]) throw new Error("truncated request field");
      i = length[1] + length[0];
      if (field === 1) result.args.push(bytes.toString("utf8", length[1], i));
    } else if (wire === 1 || wire === 5) {
      i += wire === 1 ? 8 : 4;
      if (i > bytes.length) throw new Error("truncated fixed field");
    } else {
      throw new Error("unsupported request wire type");
    }
  }
  return result;
}

function varint(value) {
  const bytes = [];
  do {
    bytes.push((value & 127) | (value > 127 ? 128 : 0));
    value = Math.floor(value / 128);
  } while (value);
  return Buffer.from(bytes);
}

function respond(id, code, output, cancelled = false, inline = null, inlineMap = null) {
  const text = Buffer.from(output);
  const body = Buffer.concat([
    Buffer.from([8]), varint(code), Buffer.from([18]), varint(text.length), text,
    Buffer.from([24]), varint(id), ...(cancelled ? [Buffer.from([32, 1])] : []),
    ...(inline === null ? [] : [Buffer.from([42]), varint(inline.length), inline]),
    ...(inlineMap === null ? [] : [Buffer.from([58]), varint(inlineMap.length), inlineMap]),
  ]);
  process.stdout.write(Buffer.concat([varint(body.length), body]));
}

function compile(message) {
  if (message.cancel) return respond(message.id, 0, "", true);
  const mapMode = message.args.length >= 4 && message.args[1].startsWith("--out-file=");
  if (!message.args.length || !message.args[0].startsWith("--src=") ||
      (mapMode && (message.args[2] !== "--source-maps=true" ||
        !message.args[3].startsWith("--source-file-name="))) ||
      !message.args.slice(mapMode ? 4 : 1).every((arg) => arg.startsWith("--import="))) {
    throw new Error("expected one declared source and optional imports");
  }
  const src = message.args[0].slice(6);
  const manifest = JSON.parse(fs.readFileSync(mapInputPath(pinnedManifest), "utf8"));
  if (manifest.cohort !== cohort) throw new Error("invalid worker header");
  const rootDir = manifest.root_dir === undefined ? "" : manifest.root_dir;
  if (typeof rootDir !== "string" || rootDir.length > 1024 ||
      (rootDir && (rootDir.startsWith("-") || rootDir.includes("..") ||
        /[@\\\r\n\0]/.test(rootDir) || rootDir.split("/").some((part) => !part || part === ".")))) {
    throw new Error("invalid worker root directory");
  }
  const label = /^\/\/([^:]*):([^:]+)$/.exec(cohort);
  const pkg = label?.[1] ? label[1] + "/" : "";
  const relative = src.slice(pkg.length);
  const rootPrefix = rootDir ? rootDir + "/" : "";
  if (!label || !src.startsWith(pkg) || !relative ||
      (rootPrefix && !relative.startsWith(rootPrefix)) ||
      relative.split("/").some((part) => !part || part === "." || part === "..")) {
    throw new Error("source is outside the worker root directory");
  }
  let outFile;
  let sourceFileName;
  let addonSourceFileName;
  if (mapMode) {
    outFile = message.args[1].slice("--out-file=".length);
    sourceFileName = message.args[3].slice("--source-file-name=".length);
    const unsafe = (value) => !value || /[@\\\r\n\0]/.test(value);
    if (unsafe(src) || unsafe(outFile) || src.startsWith("-") || src.includes("..") || outFile.includes("..") ||
        src.length > 2048 - "--src=".length || outFile.length > 2048 - "--out-file=".length ||
        !outFile.startsWith("bazel-out/") || !outFile.endsWith(".js") ||
        path.normalize(outFile) !== outFile || outFile.split("/").some((part) => !part || part === ".." || part === ".")) {
      throw new Error("unsafe SWC addon map request path");
    }
    const outputParts = outFile.split("/");
    const outputPrefix = outputParts.slice(0, 3).join("/") + "/" + pkg;
    const outputName = relative.slice(rootPrefix.length).replace(/\.[^.]+$/, ".js");
    const outputRelative = outFile.slice(outputPrefix.length);
    const outputSuffix = "/" + outputName;
    const outputDir = outputRelative === outputName ? "" :
      outputRelative.endsWith(outputSuffix) ? outputRelative.slice(0, -outputSuffix.length) : null;
    if (outputParts[2] !== "bin" || !outFile.startsWith(outputPrefix) ||
        outputDir === null || (outputDir && outputDir.split("/").some((part) => !part || part === "." || part === "..")) ||
        unsafe(sourceFileName) || sourceFileName.length > 2048 - "--source-file-name=".length ||
        sourceFileName !== (outputDir || rootDir ?
          "../".repeat(relative.split("/").length - 1 - (rootDir ? rootDir.split("/").length : 0) +
            (outputDir ? outputDir.split("/").length : 0)) + relative : path.basename(relative))) {
      throw new Error("invalid SWC source file name");
    }
    // Match the released swcx map spelling, including its one-level .././ quirk.
    addonSourceFileName = !rootDir && sourceFileName === "../" + relative ?
      "../.././" + relative : sourceFileName;
  }
  const tree = manifest.npm_tree;
  if (typeof tree !== "string" || !tree.startsWith("bazel-out/") ||
      path.normalize(tree) !== tree || tree.split("/").some((part) => part === "." || part === "..")) {
    throw new Error("invalid declared npm tree path");
  }
  const toolRoot = privateMode ? path.resolve(inputRoot, "../tools") : process.cwd();
  const npmTree = path.resolve(toolRoot, tree);
  if (!npmTree.startsWith(toolRoot + path.sep) ||
      (privateMode && fs.realpathSync(npmTree) !== npmTree)) {
    throw new Error("npm tree is not a physical private tool");
  }
  if (!swc) swc = require(path.join(npmTree, "node_modules/@swc/core"));
  // SWC transformSync preserves import specifiers; these inputs are validated
  // as dependencies, not resolved, bundled, or executed.
  const imports = message.args.slice(mapMode ? 4 : 1).map((arg) => arg.slice(9));
  if (mapMode && new Set(imports).size !== imports.length) throw new Error("duplicate SWC addon map import");
  for (const imported of imports) fs.readFileSync(mapInputPath(imported));
  const config = JSON.parse(fs.readFileSync(mapInputPath(manifest.config), "utf8"));
  if (!config || typeof config !== "object" || Array.isArray(config) ||
      Object.keys(config).some((key) => !["jsc", "module", "minify", "isModule", "comments", "sourceMaps"].includes(key)) ||
      ("sourceMaps" in config && typeof config.sourceMaps !== "boolean") ||
      config.jsc?.experimental) {
    throw new Error("unsupported SWC addon config");
  }
  if (config.jsc?.baseUrl || config.jsc?.paths) {
    throw new Error("SWC worker does not support path resolution");
  }
  const result = swc.transformSync(fs.readFileSync(mapInputPath(src), "utf8"), {
    ...config,
    filename: src,
    swcrc: false,
    configFile: false,
    sourceMaps: mapMode,
    ...(mapMode ? { sourceFileName: addonSourceFileName } : {}),
  });
  if (mapMode) {
    if (typeof result.map !== "string" || typeof result.code !== "string" ||
        /(?:^|\n)[ \t]*\/\/# sourceMappingURL=[^\n]*\s*$/.test(result.code)) {
      throw new Error("invalid SWC addon map result");
    }
    const map = JSON.parse(result.map);
    if (!Array.isArray(map.sources) || map.sources.length !== 1 || map.sources[0] !== addonSourceFileName) {
      throw new Error("SWC addon map has unexpected source");
    }
    const inlineMap = Buffer.from(result.map);
    const inline = Buffer.from(result.code + "\n//# sourceMappingURL=" + path.basename(outFile) + ".map");
    if (inline.length + inlineMap.length > 1024 * 1024) throw new Error("SWC addon pair exceeds 1 MiB inline limit");
    return respond(message.id, 0, "", false, inline, inlineMap);
  }
  const inline = Buffer.from(result.code);
  if (inline.length > 1024 * 1024) throw new Error("JS output exceeds 1 MiB inline limit");
  respond(message.id, 0, "", false, inline);
}

let pending = Buffer.alloc(0);
process.stdin.on("data", (chunk) => {
  pending = Buffer.concat([pending, chunk]);
  while (pending.length) {
    const frame = readVarint(pending, 0);
    if (!frame) return;
    if (frame[0] > 8 * 1024 * 1024) throw new Error("oversized worker request");
    if (pending.length - frame[1] < frame[0]) return;
    const bytes = pending.subarray(frame[1], frame[1] + frame[0]);
    pending = pending.subarray(frame[1] + frame[0]);
    const message = request(bytes);
    try {
      compile(message);
    } catch (error) {
      respond(message.id, 1, String(error.stack || error));
    }
  }
});
