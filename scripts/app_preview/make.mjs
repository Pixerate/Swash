#!/usr/bin/env node
// Makes Swash's App Store app preview with Pixerate's shared tools:
//   1. record: circus's recordMacApp records each scenario (scenarios/<name>.json) that has no
//      footage yet (or all of them with --record),
//   2. render: `flair demo render` compiles the storyboard (previews/<preview>.json) with the Swash
//      theme (swash-theme.json) through demoVideoScene and renders it in headless Chromium,
//   3. finalize: media-core's transcodeToSpec encodes it to circus's mac-app-store-preview preset,
//      checks it against that spec and writes the poster frame,
//   4. upload (only with --upload): circus's uploadAppPreview sends it to each locale of an App
//      Store version and sets the poster.
//
// Usage:
//   node scripts/app_preview/make.mjs [preview, default swash] [options]
//     --record               record every scenario again, not only the missing ones
//     --app <Swash.app>      the build to record (default: a Debug build in build/DerivedData-app-preview)
//     --stills 2,8,14        write PNGs of those moments (seconds) and a contact sheet instead of the video
//     --upload --version <appStoreVersions id> [--locales en-GB,en-US] [--replace]
//                            upload the finished file; needs APP_STORE_CONNECT_KEY_ID,
//                            APP_STORE_CONNECT_ISSUER_ID and APP_STORE_CONNECT_API_KEY (the .p8,
//                            Base64) or APP_STORE_CONNECT_API_KEY_PATH
// Output: build/app-preview/<preview>-preview.mp4, -poster.png and -preview.json (the poster's
// timecode), or build/app-preview/<preview>/stills/still-<t>s.png. The plan flair renders is
// build/app-preview/<preview>/plan.json.
import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '../..');
const WORK = join(ROOT, 'build/app-preview');
// The shared tools, installed here rather than in the repository's packages.
const TOOLS = join(WORK, 'tools');
const PACKAGES = {
  '@pixerate/circus': 'github:Pixerate/circus-library#v0.16.0',
  '@pixerate/flair': '^0.169.0',
  '@pixerate/media-core': 'github:Pixerate/media-core#v2.1.0',
  'playwright-core': '^1.66.0',
};
const DESTINATION = 'mac-app-store-preview';
// ffmpeg and ffprobe from PATH: the installer packages aren't installed for the preview.
const FFMPEG = { ffmpegPath: 'ffmpeg', ffprobePath: 'ffprobe' };
// Launch arguments for every recording: this launch only, with nothing restored or prompted, the
// introductions already seen, the default toolbar, no update check, and Pro features on (Debug).
const SWASH_ARGS = [
  '-ApplePersistenceIgnoreState', 'YES', '-NSQuitAlwaysKeepsWindows', 'NO', '-SUEnableAutomaticChecks', 'NO',
  '-suppressDefaultAppPrompt', 'YES', '-writingPartnerIntroducedModes', 'copyedit,ghostwrite',
  '-writingPartnerIntroShown', 'YES', '-writingPartnerUndoReminderShown', 'YES',
  '-NSToolbar Configuration mainToolbar', '<dict/>',
];

// ---- Arguments
const argv = process.argv.slice(2);
const flag = (name) => {
  const i = argv.indexOf(name);
  if (i < 0) return undefined;
  const value = argv[i + 1] && !argv[i + 1].startsWith('--') ? argv.splice(i + 1, 1)[0] : true;
  argv.splice(i, 1);
  return value;
};
const opts = {
  record: flag('--record'),
  app: flag('--app'),
  stills: flag('--stills'),
  upload: flag('--upload'),
  version: flag('--version'),
  locales: flag('--locales'),
  replace: flag('--replace'),
};
const previewName = argv[0] ?? 'swash';

// ---- Tools
function ensureTools() {
  const pkgPath = join(TOOLS, 'package.json');
  const have = existsSync(pkgPath) ? JSON.parse(readFileSync(pkgPath, 'utf8')).dependencies ?? {} : {};
  const stale = Object.entries(PACKAGES).some(([name, spec]) => have[name] !== spec || !existsSync(join(TOOLS, 'node_modules', name)));
  if (stale) {
    mkdirSync(TOOLS, { recursive: true });
    writeFileSync(pkgPath, JSON.stringify({ name: 'swash-app-preview-tools', private: true, type: 'module', dependencies: PACKAGES }, null, 2) + '\n');
    console.log('Installing circus, flair, media-core and playwright-core into build/app-preview/tools…');
    execFileSync('npm', ['install', '--no-audit', '--no-fund'], { cwd: TOOLS, stdio: 'inherit' });
  }
}
/** A package's ES module entry (`sub` is an exports key such as './capture'), loaded from TOOLS. */
async function load(name, sub = '.') {
  const dir = join(TOOLS, 'node_modules', name);
  const pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'));
  const entry = pkg.exports?.[sub];
  const file = typeof entry === 'string' ? entry : entry?.import ?? entry?.default ?? (sub === '.' ? pkg.module ?? pkg.main : undefined);
  if (!file) throw new Error(`${name} has no export "${sub}".`);
  return import(pathToFileURL(join(dir, file)).href);
}

const readJson = (file) => JSON.parse(readFileSync(file, 'utf8'));
const capitalised = (s) => s[0].toUpperCase() + s.slice(1);

// ---- 1. Record
async function record(name) {
  const { recordMacApp, validateScenario } = await load('@pixerate/circus', './capture');
  const appPath = opts.app ? resolve(opts.app) : join(ROOT, 'build/DerivedData-app-preview/Build/Products/Debug/Swash.app');
  if (!existsSync(appPath)) {
    if (opts.app) throw new Error(`No app at ${appPath}.`);
    console.log('Building Swash, Debug, signed ad hoc…');
    execFileSync('xcodebuild', ['-scheme', 'Swash', '-configuration', 'Debug', '-destination', 'platform=macOS',
      '-derivedDataPath', join(ROOT, 'build/DerivedData-app-preview'), 'CODE_SIGN_IDENTITY=-', 'build'], { cwd: ROOT, stdio: ['ignore', 'ignore', 'inherit'] });
  }
  const { summary: _summary, partner, ...scenario } = readJson(join(HERE, 'scenarios', `${name}.json`));
  const out = join(WORK, name);
  mkdirSync(out, { recursive: true });
  // The app edits the document as it is recorded, so it gets a copy, named for the window title.
  const document = join(out, `${capitalised(name)}.md`);
  copyFileSync(join(ROOT, scenario.launch.document), document);
  const args = [...SWASH_ARGS, ...(scenario.launch.args ?? [])];
  // Swash/DemoScriptedBandleader.swift answers the partner's pauses from these steps (Debug only).
  if (partner) args.push('-demoPartnerScript', Buffer.from(JSON.stringify(partner)).toString('base64'));
  args.push('--demo-pro');
  const full = { ...scenario, app: { kind: 'macos', path: appPath }, launch: { ...scenario.launch, document, args } };
  const problems = validateScenario(full);
  if (problems?.length) throw new Error(`scenarios/${name}.json: ${problems.join('; ')}`);
  console.log(`Recording ${name}: hands off the keyboard and mouse until it says it's done.`);
  const capture = await recordMacApp(full, out, { logger: (m) => console.log(`  ${m}`) });
  writeFileSync(join(out, 'capture.json'), JSON.stringify(capture, null, 2) + '\n');
  console.log(`Done: ${capture.footage}`);
}

// ---- 2. Render
/** The Swash theme: swash-theme.json over the flair theme it extends. */
async function swashTheme() {
  const { DEMO_THEMES } = await load('@pixerate/flair');
  const { extends: base, ...own } = readJson(join(HERE, 'swash-theme.json'));
  const parent = DEMO_THEMES[base];
  if (!parent) throw new Error(`swash-theme.json extends "${base}", which isn't one of flair's themes (${Object.keys(DEMO_THEMES).join(', ')}).`);
  const merged = { ...parent, ...own };
  for (const key of ['colors', 'fonts', 'window', 'caption', 'effects']) merged[key] = { ...parent[key], ...own[key] };
  return merged;
}

/**
 * Writes the storyboard as a plan `flair demo render` takes, beside the recordings: the theme
 * merged in, and each recording's footage, marks and window size from its capture.
 */
async function writePlan(preview) {
  const recordings = {};
  for (const [name, rec] of Object.entries(preview.recordings)) {
    const dir = join(WORK, name);
    const footage = join(dir, 'footage.mov');
    if (!existsSync(footage) || !existsSync(join(dir, 'marks.json'))) throw new Error(`No footage for ${name}: run make.mjs with --record.`);
    const w = readJson(join(HERE, 'scenarios', `${name}.json`)).window ?? { width: 1280, height: 800 };
    recordings[name] = { video: footage, marks: readJson(join(dir, 'marks.json')), pointSize: [w.width, w.height], ...rec };
  }
  const theme = preview.theme === 'swash' ? await swashTheme() : preview.theme;
  // Paths in the storyboard (the end card's icon) are from the repository's root.
  const timeline = preview.timeline.map((shot) => shot.icon && !/^[a-z]+:/.test(shot.icon) ? { ...shot, icon: join(ROOT, shot.icon) } : shot);
  const plan = { name: preview.name, stage: preview.stage, theme, recordings, timeline, poster: preview.poster };
  const file = join(WORK, preview.name, 'plan.json');
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, JSON.stringify(plan, null, 2) + '\n');
  return file;
}

/** Runs `flair demo render` with these arguments and returns the poster's timecode it prints. */
function flairDemoRender(args) {
  const cli = join(TOOLS, 'node_modules/@pixerate/flair/dist/cli.js');
  console.log(`flair demo render ${args.map((a) => a.replace(ROOT + '/', '')).join(' ')}`);
  const output = execFileSync(process.execPath, [cli, 'demo', 'render', ...args], { cwd: ROOT, encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'], maxBuffer: 64 << 20 });
  // Progress lines rewrite themselves with \r: keep the last state of each.
  process.stdout.write(output.split('\n').map((l) => l.split('\r').pop()).join('\n'));
  const poster = /^Poster: (\d\d:\d\d:\d\d:\d\d)/m.exec(output)?.[1];
  if (!poster) throw new Error("flair demo render didn't print the poster's timecode.");
  return poster;
}

async function render(preview) {
  const { findChrome } = await load('@pixerate/flair', './node');
  if (!findChrome()) {
    console.log("Installing Playwright's Chromium for flair…");
    execFileSync('npx', ['playwright-core', 'install', 'chromium'], { cwd: TOOLS, stdio: 'inherit' });
  }
  const plan = await writePlan(preview);
  const dir = join(WORK, preview.name);
  if (opts.stills) {
    // stills/still-2s.png… and a contact sheet, stills/still-stills.png
    mkdirSync(join(dir, 'stills'), { recursive: true });
    flairDemoRender([plan, '-o', join(dir, 'stills/still.mp4'), '--no-video', '--stills', String(opts.stills)]);
    return;
  }
  const rendered = join(dir, 'rendered.mp4');
  const timecode = flairDemoRender([plan, '-o', rendered]);
  return { rendered, poster: { timecode } };
}

// ---- 3. Finalize
async function finalize(name, rendered, poster) {
  const { transcodeToSpec, extractFrame } = await load('@pixerate/media-core');
  const { DESTINATIONS } = await load('@pixerate/circus', './destinations');
  const spec = DESTINATIONS[DESTINATION];
  const output = join(WORK, `${name}-preview.mp4`);
  const check = await transcodeToSpec(rendered, output, spec, { ...FFMPEG, crf: 17, preset: 'slow', posterTimecode: poster.timecode });
  const posterPath = join(WORK, `${name}-preview-poster.png`);
  const frame = check.ok ? await extractFrame(output, poster.timecode, posterPath, FFMPEG) : undefined;
  const { probe } = check;
  const summary = {
    output,
    destination: `${spec.label} (${spec.source}, checked ${spec.checkedOn})`,
    duration: probe.durationSeconds,
    size: `${probe.width}×${probe.height}`,
    fps: probe.fps,
    video: `${probe.videoCodec} ${probe.videoProfile} ${probe.pixelFormat}`,
    audio: `${probe.audioCodec} ${probe.audioChannels}ch ${probe.sampleRate} Hz`,
    megabytes: Number((probe.sizeBytes / 1e6).toFixed(1)),
    megabitsPerSecond: Number((probe.bitrate / 1e6).toFixed(1)),
    poster: frame ? { previewFrameTimeCode: frame.timecode, file: posterPath } : undefined,
    problems: check.problems,
  };
  console.log(JSON.stringify(summary, null, 2));
  if (!check.ok) throw new Error(`${output} misses the ${spec.id} spec.`);
  writeFileSync(join(WORK, `${name}-preview.json`), JSON.stringify({ file: output, destination: spec.id, posterTimeCode: frame.timecode }, null, 2) + '\n');
}

// ---- 4. Upload
async function upload(name) {
  const { uploadAppPreview, PREVIEW_TYPE_FOR_DESTINATION } = await load('@pixerate/circus', './appstore');
  const made = readJson(join(WORK, `${name}-preview.json`));
  if (typeof opts.version !== 'string') throw new Error('--upload needs --version <appStoreVersions id>.');
  const env = process.env;
  const privateKey = env.APP_STORE_CONNECT_API_KEY_PATH ? readFileSync(env.APP_STORE_CONNECT_API_KEY_PATH, 'utf8')
    : env.APP_STORE_CONNECT_API_KEY ? Buffer.from(env.APP_STORE_CONNECT_API_KEY, 'base64').toString('utf8') : undefined;
  if (!env.APP_STORE_CONNECT_KEY_ID || !env.APP_STORE_CONNECT_ISSUER_ID || !privateKey)
    throw new Error('--upload needs APP_STORE_CONNECT_KEY_ID, APP_STORE_CONNECT_ISSUER_ID and APP_STORE_CONNECT_API_KEY (Base64 of the .p8) or APP_STORE_CONNECT_API_KEY_PATH.');
  // Swash's localizations: en-GB is the primary language.
  const locales = typeof opts.locales === 'string' ? opts.locales.split(',') : ['en-GB', 'en-US'];
  console.log(`Uploading ${basename(made.file)} to ${locales.join(' and ')}, poster ${made.posterTimeCode}…`);
  const results = await uploadAppPreview({
    versionId: opts.version,
    file: made.file,
    previewType: PREVIEW_TYPE_FOR_DESTINATION[made.destination],
    posterTimeCode: made.posterTimeCode,
    locales,
    replaceExisting: Boolean(opts.replace),
  }, { credentials: { keyId: env.APP_STORE_CONNECT_KEY_ID, issuerId: env.APP_STORE_CONNECT_ISSUER_ID, privateKey } });
  console.log(JSON.stringify(results, null, 2));
}

// ---- Run
try {
  ensureTools();
  const preview = readJson(join(HERE, 'previews', `${previewName}.json`));
  if (opts.upload) {
    await upload(previewName);
  } else {
    for (const name of Object.keys(preview.recordings))
      if (opts.record || !existsSync(join(WORK, name, 'footage.mov'))) await record(name);
    const made = await render(preview);
    if (made) await finalize(previewName, made.rendered, made.poster);
  }
} catch (e) {
  console.error(e.message ?? e);
  process.exit(1);
}
