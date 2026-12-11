// Swash's look for Mermaid diagrams, shared by the editor's renderer (swash-render.html) and
// export (swash-export.js), so diagrams match everywhere. It replaces Mermaid's stock theme
// (lavender boxes, purple borders, grey label boxes) with quiet system-like colours: a light
// grouped-background fill, hairline separator strokes, rounded corners, SF text, smooth edges,
// and Swash's accent used sparingly (start and end states, critical tasks, the first pie slice).

// Mermaid draws pies at a fixed 450px; Swash shows them at this scale, with their text enlarged
// to match, so a pie sits at the size of the diagrams around it.
const SWASH_MERMAID_PIE_SCALE = 0.6;

const SWASH_MERMAID_FONT = '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif';

// iOS and macOS system colours, as opaque sRGB so the snapshot doesn't depend on what is behind it
const SWASH_MERMAID_PALETTES = {
  light: {
    text: "#1D1D1F",            // label
    secondaryText: "#6E6E73",   // secondaryLabel
    fill: "#F2F2F7",            // secondarySystemBackground
    groupFill: "#FAFAFC",
    stroke: "#D1D1D6",          // systemGray4: a hairline next to the fill
    groupStroke: "#E5E5EA",     // systemGray5
    line: "#8E8E93",            // systemGray
    labelFill: "#FFFFFF",
    noteFill: "#FFF9E0",
    noteStroke: "#F0DD8C",
    accent: "#C800DE",          // Swash accent on light backgrounds (docs/BRAND.md)
    accentFill: "#FBE5FD",
    accentText: "#FFFFFF",
    series: ["#C800DE", "#5856D6", "#30B0C7", "#FF9500", "#34C759", "#FF2D55",
             "#007AFF", "#AF52DE", "#FFCC00", "#00C7BE", "#A2845E", "#8E8E93"],
  },
  dark: {
    text: "#F2F2F7",
    secondaryText: "#AEAEB2",
    fill: "#2C2C2E",            // tertiarySystemBackground (dark)
    groupFill: "#232325",
    stroke: "#48484A",          // systemGray3 (dark)
    groupStroke: "#3A3A3C",
    line: "#98989D",            // systemGray (dark)
    labelFill: "#1C1C1E",
    noteFill: "#3A3424",
    noteStroke: "#5E5330",
    accent: "#EE6BFF",          // Swash accent on dark backgrounds
    accentFill: "#3D2142",
    accentText: "#1C1C1E",
    series: ["#EE6BFF", "#5E5CE6", "#40C8E0", "#FF9F0A", "#30D158", "#FF375F",
             "#0A84FF", "#BF5AF2", "#FFD60A", "#63E6E2", "#AC8E68", "#98989D"],
  },
};

function swashMermaidThemeVariables(dark, fontSize) {
  const c = dark ? SWASH_MERMAID_PALETTES.dark : SWASH_MERMAID_PALETTES.light;
  const v = {
    darkMode: dark,
    background: "transparent",
    fontFamily: SWASH_MERMAID_FONT,
    fontSize: fontSize + "px",

    // Nodes and general
    primaryColor: c.fill,
    primaryTextColor: c.text,
    primaryBorderColor: c.stroke,
    secondaryColor: c.groupFill,
    secondaryTextColor: c.text,
    secondaryBorderColor: c.groupStroke,
    tertiaryColor: c.groupFill,
    tertiaryTextColor: c.text,
    tertiaryBorderColor: c.groupStroke,
    mainBkg: c.fill,
    nodeBorder: c.stroke,
    nodeTextColor: c.text,
    textColor: c.text,
    titleColor: c.text,
    lineColor: c.line,
    defaultLinkColor: c.line,
    edgeLabelBackground: c.labelFill,
    clusterBkg: c.groupFill,
    clusterBorder: c.groupStroke,
    errorBkgColor: c.accentFill,
    errorTextColor: c.text,
    useGradient: false,
    dropShadow: "none",

    // Notes
    noteBkgColor: c.noteFill,
    noteBorderColor: c.noteStroke,
    noteTextColor: c.text,

    // Sequence
    actorBkg: c.fill,
    actorBorder: c.stroke,
    actorTextColor: c.text,
    actorLineColor: c.stroke,
    signalColor: c.line,
    signalTextColor: c.text,
    labelBoxBkgColor: c.fill,
    labelBoxBorderColor: c.stroke,
    labelTextColor: c.text,
    loopTextColor: c.secondaryText,
    activationBkgColor: c.accentFill,
    activationBorderColor: c.accent,
    sequenceNumberColor: c.accentText,

    // State
    labelColor: c.text,
    stateBkg: c.fill,
    stateLabelColor: c.text,
    altBackground: c.groupFill,
    compositeBackground: c.groupFill,
    compositeTitleBackground: c.groupFill,
    compositeBorder: c.groupStroke,
    specialStateColor: c.accent,
    innerEndBackground: c.accent,
    transitionColor: c.line,
    transitionLabelColor: c.secondaryText,

    // Class
    classText: c.text,

    // Gantt
    sectionBkgColor: c.groupFill,
    altSectionBkgColor: "transparent",
    sectionBkgColor2: c.groupFill,
    taskBkgColor: c.fill,
    taskBorderColor: c.stroke,
    taskTextColor: c.text,
    taskTextLightColor: c.text,
    taskTextDarkColor: c.text,
    taskTextOutsideColor: c.text,
    taskTextClickableColor: c.accent,
    activeTaskBkgColor: c.accentFill,
    activeTaskBorderColor: c.accent,
    doneTaskBkgColor: c.groupFill,
    doneTaskBorderColor: c.groupStroke,
    critBkgColor: c.accent,
    critBorderColor: c.accent,
    gridColor: c.groupStroke,
    todayLineColor: c.accent,
    excludeBkgColor: c.groupFill,

    // Pie
    pieTitleTextColor: c.text,
    pieSectionTextColor: dark ? "#1C1C1E" : "#FFFFFF",
    pieLegendTextColor: c.text,
    pieStrokeColor: dark ? "#1C1C1E" : "#FFFFFF",
    pieStrokeWidth: (1.5 / SWASH_MERMAID_PIE_SCALE).toFixed(1) + "px",
    pieOuterStrokeColor: "transparent",
    pieOuterStrokeWidth: "0px",
    pieOpacity: "1",
    pieTitleTextSize: Math.round(fontSize * 1.15 / SWASH_MERMAID_PIE_SCALE) + "px",
    pieSectionTextSize: Math.round(fontSize / SWASH_MERMAID_PIE_SCALE) + "px",
    pieLegendTextSize: Math.round(fontSize / SWASH_MERMAID_PIE_SCALE) + "px",
  };
  // Pie slices, git branches and the colour scale (mindmap, timeline, kanban…): system colours
  // led by the accent. The scale's fills are quiet tints, so labels stay in the text colour.
  c.series.forEach((colour, i) => {
    v["pie" + (i + 1)] = colour;
    if (i < 8) v["git" + i] = colour;
  });
  for (let i = 0; i < 12; i++) {
    v["cScale" + i] = i === 0 ? c.accent : swashMermaidTint(c.series[i % c.series.length], dark);
    v["cScaleLabel" + i] = i === 0 ? c.accentText : c.text;
    v["cScalePeer" + i] = c.series[i % c.series.length];
  }
  return v;
}

// Mixes a colour into the background: a quiet tint for fills that carry text
function swashMermaidTint(hex, dark) {
  const base = dark ? [0x2C, 0x2C, 0x2E] : [0xFF, 0xFF, 0xFF];
  const amount = dark ? 0.32 : 0.18;
  const rgb = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16));
  return "#" + rgb.map((value, i) => Math.round(base[i] + (value - base[i]) * amount).toString(16).padStart(2, "0")).join("");
}

// Shapes Mermaid's theme variables can't reach: rounded corners, hairline strokes, label pills
function swashMermaidCSS(dark, fontSize) {
  const c = dark ? SWASH_MERMAID_PALETTES.dark : SWASH_MERMAID_PALETTES.light;
  return `
    svg { font-family: ${SWASH_MERMAID_FONT}; }
    .node rect, .node polygon, .node circle, .node ellipse, .node path { stroke-width: 1px; }
    .node rect.basic, .node rect.label-container, .cluster rect { rx: 8px; ry: 8px; }
    .flowchart-link, .edgePath .path, .transition, .relation, .messageLine0, .messageLine1 { stroke-width: 1.25px; }
    .edgeLabel, .edgeLabel p, .edgeLabel span, .labelBkg { background-color: ${c.labelFill}; border-radius: 4px; }
    .edgeLabel rect { fill: ${c.labelFill}; opacity: 1; rx: 4px; ry: 4px; }
    .edgeLabel { color: ${c.secondaryText}; padding: 0 2px; }
    .edgeLabel p, .edgeLabel span { color: ${c.secondaryText}; }
    .cluster-label, .cluster-label span, .cluster-label p { color: ${c.secondaryText}; font-weight: 600; }
    rect.actor, .actor-box, rect.note, .labelBox, .loopLine { stroke-width: 1px; }
    rect.actor, rect.note { rx: 8px; ry: 8px; }
    .labelBox { rx: 4px; ry: 4px; }
    .loopLine { stroke: ${c.stroke}; stroke-dasharray: 3 3; }
    .actor-line { stroke: ${c.stroke}; stroke-width: 1px; }
    .stateGroup rect, g.stateGroup rect, .statediagram-state rect.basic, .statediagram-cluster rect { rx: 8px; ry: 8px; }
    .classGroup rect, g.classGroup rect { rx: 8px; ry: 8px; }
    .task, .task0, .task1, .task2, .task3, .active0, .active1, .active2, .active3, .done0, .done1, .done2, .done3, .crit0, .crit1, .crit2, .crit3, .activeCrit0, .activeCrit1, .activeCrit2, .activeCrit3, .doneCrit0, .doneCrit1, .doneCrit2, .doneCrit3 { rx: 4px; ry: 4px; stroke-width: 1px; }
    .crit0, .crit1, .crit2, .crit3 { fill: ${c.accent}; }
    .critText0, .critText1, .critText2, .critText3, .activeCritText0, .activeCritText1, .activeCritText2, .activeCritText3 { fill: ${c.accentText} !important; }
    .grid .tick line { stroke: ${c.groupStroke}; }
    .grid .tick text, .sectionTitle, .taskTextOutsideRight, .taskTextOutsideLeft { fill: ${c.secondaryText}; font-family: ${SWASH_MERMAID_FONT}; }
    .grid path { stroke-width: 0; }
    .grid .tick text { font-size: ${Math.round(fontSize * 0.85)}px !important; }
    .titleText { font-size: ${Math.round(fontSize * 1.15)}px !important; font-weight: 600; fill: ${c.text}; }
    .pieTitleText { font-weight: 600; }
    .mindmap-node:not(.section-root) .node-bkg, .mindmap-node:not(.section-root) rect, .mindmap-node:not(.section-root) circle,
    .mindmap-node:not(.section-root) polygon { fill: ${c.fill} !important; stroke: ${c.stroke} !important; stroke-width: 1px !important; }
    .mindmap-node:not(.section-root) .nodeLabel, .mindmap-node:not(.section-root) text { color: ${c.text} !important; fill: ${c.text} !important; }
    .mindmap-node.section-root circle, .mindmap-node.section-root rect, .mindmap-node.section-root path { fill: ${c.accent} !important; stroke-width: 0 !important; }
    .mindmap-node.section-root .nodeLabel { color: ${c.accentText} !important; font-weight: 600; }
    .mindmap-node line[class^="node-line"] { display: none; }
    .mindmap-node .node-bkg { rx: 8px; ry: 8px; }
    path.edge[class*="edge-depth"] { stroke: ${c.stroke} !important; stroke-width: 1.5px !important; }
  `;
}

// The whole Mermaid configuration. dark: draw for a dark background; fontSize: in CSS px.
// Diagrams draw at their natural size (the editor snapshots them); export may set fit to true.
// The editor shows diagrams at most 550pt wide and scales wider ones down, so spacing is kept
// tight enough that a typical three-actor sequence and a Gantt chart fit at full size.
function swashMermaidConfig(dark, fontSize, fit) {
  const size = fontSize || 14;
  const config = {
    startOnLoad: false,
    securityLevel: "strict",
    theme: "base",
    look: "classic",
    fontFamily: SWASH_MERMAID_FONT,
    fontSize: size,   // sequence diagrams copy this over their own actor, message and note sizes
    themeVariables: swashMermaidThemeVariables(!!dark, size),
    themeCSS: swashMermaidCSS(!!dark, size),
    flowchart: { curve: "basis", padding: 10, nodeSpacing: 28, rankSpacing: 32, htmlLabels: true,
                 minNodeWidth: 48, wrappingWidth: 180 },
    sequence: { width: 100, height: 36, actorMargin: 40, diagramMarginX: 16, diagramMarginY: 8, boxMargin: 8, noteMargin: 8, messageMargin: 32, mirrorActors: false,
                actorFontSize: size, messageFontSize: size, noteFontSize: size,
                actorFontFamily: SWASH_MERMAID_FONT, noteFontFamily: SWASH_MERMAID_FONT, messageFontFamily: SWASH_MERMAID_FONT },
    gantt: { barHeight: Math.round(size * 1.6), barGap: 6, topPadding: 44, fontSize: size, sectionFontSize: size, gridLineStartPadding: 32, leftPadding: 88,
             useWidth: Math.round(size * 41) },
    state: { padding: 8 },
    class: {},
    er: {},
    pie: { textPosition: 0.72 },
    journey: {},
    mindmap: { padding: 12 },
    gitGraph: {},
  };
  for (const key of ["flowchart", "sequence", "gantt", "class", "state", "er", "pie", "journey", "mindmap", "gitGraph"]) {
    config[key].useMaxWidth = !!fit;
  }
  return config;
}

// Finishing touches Mermaid's configuration can't make, applied to the rendered <svg>.
function swashMermaidFinish(svg) {
  if (!svg) return;
  // Labels Mermaid centres with dominant-baseline middle/central (actors, notes, loop labels,
  // sequence numbers) centre the font's whole em box, descender space included, so they sit high
  // in their boxes, and WebKit ignores their dy="1em" and misreads the font size under Swash's
  // pageZoom. Each is moved onto an ordinary baseline instead, with capitals centred on the line
  // Mermaid meant, which draws the same in every engine.
  const CAP_CENTRE = 0.35;   // half the cap height of SF Pro, in em
  svg.querySelectorAll("text").forEach(text => {
    const baseline = text.getAttribute("dominant-baseline") || text.style.dominantBaseline;
    if (baseline !== "middle" && baseline !== "central") return;
    // Mermaid writes the size on the element; the computed size is wrong under pageZoom
    const size = parseFloat(text.style.fontSize) || parseFloat(getComputedStyle(text).fontSize) || 0;
    const dy = /^(-?[\d.]+)em$/.exec(text.getAttribute("dy") || "");
    const shift = size * ((dy ? parseFloat(dy[1]) : 0) + CAP_CENTRE);
    const y = parseFloat(text.getAttribute("y"));
    if (!isNaN(y)) text.setAttribute("y", y + shift);
    text.querySelectorAll("tspan[y]").forEach(t => t.setAttribute("y", parseFloat(t.getAttribute("y")) + shift));
    if (isNaN(y) && !text.querySelector("tspan[y]")) return;
    ["dy", "dominant-baseline", "alignment-baseline"].forEach(a => text.removeAttribute(a));
    text.style.dominantBaseline = "alphabetic";
    text.querySelectorAll("tspan").forEach(t => { t.removeAttribute("dominant-baseline"); t.removeAttribute("alignment-baseline"); });
  });
  // Pies are drawn at a fixed 450px, so they're shown smaller (their text was enlarged to match)
  if (svg.getAttribute("aria-roledescription") !== "pie") return;
  const box = (svg.getAttribute("viewBox") || "").split(/\s+/).map(Number);
  if (box.length !== 4 || !(box[2] > 0)) return;
  const width = Math.ceil(box[2] * SWASH_MERMAID_PIE_SCALE);
  const height = Math.ceil(box[3] * SWASH_MERMAID_PIE_SCALE);
  if (svg.style.maxWidth) {
    svg.style.maxWidth = width + "px";   // fitted to the page (export)
  } else {
    svg.setAttribute("width", width);
    svg.setAttribute("height", height);
  }
}
