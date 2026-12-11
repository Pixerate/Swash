// Drives one copy of Swash through a preview's actions while it is being recorded
// (scripts/app_preview/record.sh). JavaScript for Automation, run with
//   osascript -l JavaScript drive.js <pid> <preview.json> <x> <y> <width> <height> <click tool>
// Keys are only sent while that copy is confirmed frontmost, so they can never land in another
// app. Prints one line of JSON: each mark's time in epoch milliseconds.
ObjC.import('Foundation');

function run([pid, previewPath, x, y, width, height, clickTool]) {
  const se = Application('System Events');
  const p = se.processes.whose({ unixId: Number(pid) })[0];
  const front = (what) => { if (!p.frontmost()) throw new Error(`Swash isn't in front; not ${what}.`); };
  const preview = JSON.parse($.NSString.stringWithContentsOfFileEncodingError(previewPath, $.NSUTF8StringEncoding, null).js);

  p.frontmost = true;
  for (let i = 0; i < 20 && !p.frontmost(); i++) delay(0.25);
  front('driving it');
  const w = p.windows[0];
  w.position = [Number(x), Number(y)];
  w.size = [Number(width), Number(height)];
  delay(1);
  // Give the text view the keyboard with a click in the empty page below the text (System
  // Events can't reach the text view itself), then park the pointer outside the recorded area.
  front('clicking in it');
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  // Where to click, as fractions of the window (`click` in the preview; the empty page by default).
  const [fx, fy] = preview.click || [0.5, 0.8];
  const cx = Number(x) + Number(width) * fx, cy = Number(y) + Number(height) * fy;
  app.doShellScript(`'${clickTool}' ${cx} ${cy} ${Number(x) + Number(width) + 60} ${Number(y) + Number(height) + 60}`);
  delay(0.4);
  front('sending keys');
  // Caret to the end of the document for typing, or the top for reading.
  se.keyCode(preview.docFile ? 126 : 125, { using: 'command down' });
  delay(0.6);

  const codes = { return: 36, down: 125, up: 126, left: 123, right: 124, tab: 48, escape: 53 };
  const press = (spec) => {
    const parts = spec.split('+');
    const key = parts.pop();
    const names = { cmd: 'command', shift: 'shift', opt: 'option', alt: 'option', ctrl: 'control' };
    const using = parts.map((m) => `${names[m] || m} down`);
    front('sending keys');
    if (codes[key] !== undefined) se.keyCode(codes[key], using.length ? { using } : {});
    else se.keystroke(key, using.length ? { using } : {});
  };

  const marks = {};
  for (const action of preview.actions) {
    if (action.mark) marks[action.mark] = Date.now();
    else if (action.wait) delay(action.wait);
    else if (action.type) {
      // A steady hand with a little unevenness, so it reads as someone typing. A keystroke call
      // costs about 80 ms, so faster than about 12 characters a second it types a word (and the
      // space or punctuation after it) per call, and waits that word's share of the time.
      const cps = action.cps || 14;
      const pieces = cps > 12 ? action.type.match(/[^\s.,]*[\s.,]*/g).filter(Boolean) : [...action.type];
      for (const piece of pieces) {
        front('typing');
        const start = Date.now();
        se.keystroke(piece);
        const want = piece.length / cps * (0.8 + 0.4 * Math.random()) * (/[.,]/.test(piece) ? 1.6 : 1);
        delay(Math.max(0, want - (Date.now() - start) / 1000));
      }
    } else if (action.key) {
      for (let i = 0; i < (action.repeat || 1); i++) { press(action.key); delay(action.interval || 0.15); }
    } else if (action.menu) {
      front('using its menus');
      p.menuBars[0].menus.byName(action.menu[0]).menuItems.byName(action.menu[1]).click();
    }
  }
  return JSON.stringify(marks);
}
