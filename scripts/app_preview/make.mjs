#!/usr/bin/env node
// Makes Swash's App Store app preview with Pixerate's shared tools:
//   1. record: circus's recordMacApp records each scenario (scenarios/<name>.json) that has no
//      footage yet (or all of them with --record),
//   2. render: flair's demoVideoScene compiles the storyboard (previews/<preview>.json) with the
//      Swash theme (swash-theme.json), and recordScene renders it in headless Chromium,
//   3. finalize: media-core's transcodeToSpec encodes it to circus's mac-app-store-preview preset,
//      checks it against that spec and writes the poster frame,
//   4. upload (only with --upload): circus's uploadAppPreview sends it to each locale of an App
//      Store version and sets the poster.
//
// Usage:
//   node scripts/app_preview/make.mjs [preview, default swash] [options]
//     --record               record every scenario again, not only the missing ones
//     --app <Swash.app>      the build to record (default: a Debug build in build/DerivedData-app-preview)
//     --stills 2,8,14        write PNGs of those moments (seconds) instead of the video
//     --upload --version <appStoreVersions id> [--locales en-GB,en-US] [--replace]
//                            upload the finished file; needs APP_STORE_CONNECT_KEY_ID,
//                            APP_STORE_CONNECT_ISSUER_ID and APP_STORE_CONNECT_API_KEY (the .p8,
//                            Base64) or APP_STORE_CONNECT_API_KEY_PATH
// Output: build/app-preview/<preview>-preview.mp4, -poster.png and -preview.json (the poster's
// timecode), or build/app-preview/<preview>/stills/still-<t>.png.
import { execFileSync } from 'node:child_process';
import { copyFileSync, createReadStream, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { basename, dirname, extname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '../..');
const WORK = join(ROOT, 'build/app-preview');
// The shared tools, installed here rather than in the repository's packages.
const TOOLS = join(WORK, 'tools');
const PACKAGES = {
  '@pixerate/circus': 'github:Pixerate/circus#v0.16.0',
  '@pixerate/flair': '^0.167.0',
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
function swashTheme(DEMO_THEMES) {
  const { extends: base, ...own } = readJson(join(HERE, 'swash-theme.json'));
  const parent = DEMO_THEMES[base];
  if (!parent) throw new Error(`swash-theme.json extends "${base}", which isn't one of flair's themes (${Object.keys(DEMO_THEMES).join(', ')}).`);
  const merged = { ...parent, ...own };
  for (const key of ['colors', 'fonts', 'window', 'caption', 'effects']) merged[key] = { ...parent[key], ...own[key] };
  return merged;
}

/** Serves flair's browser modules, the footage and an empty page; takes the files the page posts back. */
function startServer(media) {
  const flairDir = join(TOOLS, 'node_modules/@pixerate/flair');
  const types = { '.js': 'text/javascript', '.json': 'application/json', '.mp4': 'video/mp4', '.html': 'text/html' };
  const posted = new Map();
  // An empty page whose import map lets flair's modules import each other by package name.
  const exportsMap = readJson(join(flairDir, 'package.json')).exports;
  const imports = Object.fromEntries(Object.entries(exportsMap).flatMap(([key, entry]) => {
    const file = typeof entry === 'string' ? entry : entry.import;
    return file?.endsWith('.js') ? [[`@pixerate/flair${key.slice(1)}`, `/flair/${file.slice(2)}`]] : [];
  }));
  const page = `<!doctype html><meta charset="utf-8"><script type="importmap">${JSON.stringify({ imports })}</script><body style="margin:0">`;
  const server = createServer((req, res) => {
    const url = new URL(req.url, 'http://127.0.0.1');
    if (req.method === 'POST' && url.pathname.startsWith('/out/')) {
      const chunks = [];
      req.on('data', (c) => chunks.push(c));
      req.on('end', () => {
        posted.get(url.pathname)?.(Buffer.concat(chunks));
        res.writeHead(204).end();
      });
      return;
    }
    let file;
    if (url.pathname === '/') return res.writeHead(200, { 'Content-Type': 'text/html' }).end(page);
    if (url.pathname.startsWith('/flair/')) file = join(flairDir, decodeURIComponent(url.pathname.slice('/flair/'.length)));
    else if (url.pathname.startsWith('/media/')) file = media[decodeURIComponent(url.pathname.slice('/media/'.length))];
    if (!file || !file.startsWith(flairDir) && !Object.values(media).includes(file) || !existsSync(file)) return res.writeHead(404).end();
    const size = statSync(file).size;
    const type = types[extname(file)] ?? 'application/octet-stream';
    // Video elements seek with byte ranges.
    const range = /bytes=(\d*)-(\d*)/.exec(req.headers.range ?? '');
    if (range) {
      const start = range[1] ? Number(range[1]) : 0;
      const end = range[2] ? Math.min(Number(range[2]), size - 1) : size - 1;
      res.writeHead(206, { 'Content-Type': type, 'Content-Range': `bytes ${start}-${end}/${size}`, 'Content-Length': end - start + 1, 'Accept-Ranges': 'bytes' });
      return createReadStream(file, { start, end }).pipe(res);
    }
    res.writeHead(200, { 'Content-Type': type, 'Content-Length': size, 'Accept-Ranges': 'bytes' });
    createReadStream(file).pipe(res);
  });
  return new Promise((ok) => server.listen(0, '127.0.0.1', () => ok({
    server,
    origin: `http://127.0.0.1:${server.address().port}`,
    /** Resolves with the body the page posts to `path`. */
    receive: (path) => new Promise((done) => posted.set(path, done)),
  })));
}

async function render(preview) {
  const { demoVideoScene, DEMO_THEMES } = await load('@pixerate/flair');
  const recordings = {};
  const media = {};
  for (const [name, rec] of Object.entries(preview.recordings)) {
    const dir = join(WORK, name);
    const mov = join(dir, 'footage.mov');
    if (!existsSync(mov) || !existsSync(join(dir, 'marks.json'))) throw new Error(`No footage for ${name}: run make.mjs with --record.`);
    // An MP4 with its index up front, which Chromium seeks in.
    const mp4 = join(dir, 'footage.mp4');
    if (!existsSync(mp4) || statSync(mp4).mtimeMs < statSync(mov).mtimeMs)
      execFileSync('ffmpeg', ['-v', 'error', '-y', '-i', mov, '-c', 'copy', '-movflags', '+faststart', mp4]);
    const scenario = readJson(join(HERE, 'scenarios', `${name}.json`));
    const w = scenario.window ?? { width: 1280, height: 800 };
    media[`${name}.mp4`] = mp4;
    recordings[name] = { video: `/media/${name}.mp4`, marks: readJson(join(dir, 'marks.json')), pointSize: [w.width, w.height], ...rec };
  }
  const theme = preview.theme === 'swash' ? swashTheme(DEMO_THEMES) : preview.theme;
  // Pictures named by a path in the repository go in as data: URLs.
  const timeline = preview.timeline.map((shot) => shot.icon && !/^[a-z]+:/.test(shot.icon)
    ? { ...shot, icon: `data:image/png;base64,${readFileSync(join(ROOT, shot.icon)).toString('base64')}` } : shot);
  const plan = { name: preview.name, stage: preview.stage, theme, recordings, timeline, poster: preview.poster };
  const { scene, issues, poster, shots, fps } = await demoVideoScene(plan);
  for (const i of issues) console[i.severity === 'error' ? 'error' : 'warn'](`${i.severity}: ${i.shot ? `shot ${i.shot}` : 'video'}: ${i.message}`);
  if (issues.some((i) => i.severity === 'error')) throw new Error('The storyboard has errors (above).');
  console.log(`${shots.length} shots, ${(shots.at(-1).startMs + shots.at(-1).ms) / 1000} s; poster ${poster.timecode}`);

  const { chromium } = await load('playwright-core');
  if (!existsSync(chromium.executablePath())) {
    console.log('Installing Playwright\'s Chromium…');
    execFileSync('npx', ['playwright-core', 'install', 'chromium'], { cwd: TOOLS, stdio: 'inherit' });
  }
  const { server, origin, receive } = await startServer(media);
  const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=metal', '--enable-webgl', '--ignore-gpu-blocklist', '--force-color-profile=srgb', '--autoplay-policy=no-user-gesture-required'] });
  try {
    const page = await browser.newPage({ viewport: { width: 1280, height: 720 } });
    page.on('console', (m) => console.log(`  page: ${m.text()}`));
    page.on('pageerror', (e) => console.error(`  page error: ${e.message}`));
    await page.goto(origin);
    // Chromium has neither New York nor the ui-serif family: headlines fall back to Georgia.
    const fallback = await page.evaluate((font) => {
      const c = document.createElement('canvas').getContext('2d');
      const width = (f) => { c.font = `700 100px ${f}`; return c.measureText('Just write. Swash').width; };
      return width(font) === width('Georgia, serif');
    }, theme.fonts.headline);
    if (fallback) console.warn(`  Chromium has no ${theme.fonts.headline.split(',')[0]}: headlines are drawn in Georgia (waiting on flair's theme font files, Pixerate/flair#290).`);

    if (opts.stills) {
      const times = String(opts.stills).split(',').map(Number);
      const dir = join(WORK, preview.name, 'stills');
      mkdirSync(dir, { recursive: true });
      for (const t of times) {
        const path = `/out/still-${t}.png`;
        const got = receive(path);
        await page.evaluate(async ({ scene, ms, path }) => {
          const { scenePlan } = await import('/flair/dist/index.js');
          const { SceneCompositor } = await import('/flair/dist/embed/index.js');
          const plan = await scenePlan(scene);
          const compositor = new SceneCompositor(plan, { width: plan.stage.width, height: plan.stage.height, exact: true });
          await compositor.ready();
          await compositor.draw(ms);
          const canvas = compositor.canvas;
          const blob = canvas.convertToBlob ? await canvas.convertToBlob({ type: 'image/png' }) : await new Promise((ok) => canvas.toBlob(ok, 'image/png'));
          compositor.dispose();
          await fetch(path, { method: 'POST', body: blob });
        }, { scene, ms: t * 1000, path });
        const file = join(dir, `still-${t}.png`);
        writeFileSync(file, await got);
        console.log(`Wrote ${file}`);
      }
      return;
    }

    const got = receive('/out/rendered');
    const format = await page.evaluate(async ({ scene, fps }) => {
      const { recordScene } = await import('/flair/dist/embed/index.js');
      let last = -1;
      const onProgress = (p) => {
        const pct = Math.floor((typeof p === 'number' ? p : p.progress ?? p.frame / p.frames) * 10);
        if (pct > last) { last = pct; console.log(`rendering ${pct * 10}%`); }
      };
      // A high-quality master: the transcode to the store's spec comes after.
      let blob;
      try {
        blob = await recordScene(scene, { format: 'mp4', fps, bitrate: 40_000_000, onProgress });
      } catch (e) {
        console.log(`MP4 recording failed (${e.message}); recording WebM.`);
        blob = await recordScene(scene, { format: 'webm', fps, bitrate: 40_000_000, onProgress });
      }
      await fetch('/out/rendered', { method: 'POST', body: blob });
      return blob.type.includes('webm') ? 'webm' : 'mp4';
    }, { scene, fps });
    const rendered = join(WORK, preview.name, `rendered.${format}`);
    mkdirSync(dirname(rendered), { recursive: true });
    writeFileSync(rendered, await got);
    console.log(`Rendered ${rendered}`);
    return { rendered, poster };
  } finally {
    await browser.close();
    server.close();
  }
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
